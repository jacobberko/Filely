#!/usr/bin/env python3
"""Install a persistent private search runtime from Filely's pinned ML project."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile


def sha256(path):
    digest = hashlib.sha256()
    with path.open('rb') as stream:
        for block in iter(lambda:stream.read(1048576), b''):
            digest.update(block)
    return digest.hexdigest()


def copy_asset(source, dest, expected=None):
    dest.parent.mkdir(parents=True, exist_ok=True)
    if dest.exists() and sha256(dest) == (expected or sha256(source)):
        return
    with tempfile.NamedTemporaryFile(dir=dest.parent, delete=False) as stream:
        tmp = Path(stream.name)
        try:
            with source.open('rb') as asset:
                shutil.copyfileobj(asset, stream)
            stream.flush()
            if expected and sha256(tmp) != expected:
                raise ValueError('Pretrained artifact digest mismatch')
            tmp.replace(dest)
        finally:
            tmp.unlink(missing_ok=True)


def setup(lab, runtime):
    os.umask(0o077)
    runtime.mkdir(parents=True, exist_ok=True)
    python = runtime / '.venv/bin/python'
    subprocess.run(['uv', 'sync', '--project', str(lab), '--frozen', '--no-install-project', '--no-dev',
                    '--no-cache', '--python', '3.12'], check=True,
                   env=dict(os.environ, UV_PROJECT_ENVIRONMENT=str(runtime/'.venv')))
    model_manifest = json.loads((lab / '.cache/models/model_manifest.json').read_text())
    settings = {'python':str(python), 'retrieval_source':str(runtime/'retrieval.py')}
    copy_asset(lab / 'src/filer_eval/retrieval.py', runtime / 'retrieval.py',
               '02407ac48ce808191c9f4567f5ff1f234f608b069a022506cbca3f4dc91ba735')
    for role in ('embedding', 'reranker'):
        spec = model_manifest['models'][role]
        source = Path(spec['path'])
        local = runtime / 'models' / spec['revision']
        for asset in sorted(source.rglob('*')):
            if asset.is_file():
                checksum = spec['safetensors_artifacts'].get(asset.name, {}).get('sha256')
                copy_asset(asset, local/asset.relative_to(source), checksum)
        if not (local/'model.safetensors').is_file():
            raise FileNotFoundError('Local checkpoint is missing')
        settings[role] = str(local)
    # Exercise both models before activating settings. Synthetic data goes to a temporary cache.
    smoke = [{'id':1, 'op':'index', 'docs':[{'id':'example','name':'example.pdf','folder':'Demo','extension':'pdf','text':'Example document'}]},
             {'id':2, 'op':'rank', 'query':'example document', 'app_ids':['example']}]
    with tempfile.TemporaryDirectory() as staging:
        cfg = Path(staging) / 'config.json'
        cfg.write_text(json.dumps(settings, indent=2))
        check = subprocess.run([python, '-B', '-u', Path(__file__).with_name('pretrained_search.py'), '--config', cfg,
                                '--cache', Path(staging)/'vectors'], input=''.join(json.dumps(r)+'\n' for r in smoke),
                               stdout=subprocess.PIPE, text=True, check=True)
        replies = [json.loads(r) for r in check.stdout.splitlines()]
        if len(replies) != 2 or not all(r['ok'] for r in replies) or replies[1]['results'][0]['id'] != 'example':
            raise RuntimeError('Local search verification failed')
        copy_asset(cfg, runtime/'config.json')
    print('Verified pretrained search runtime:', runtime)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--lab', type=Path, required=True)
    parser.add_argument('--runtime', type=Path, default=Path.home()/'Library/Application Support/Filely/PretrainedSearch')
    args = parser.parse_args()
    setup(args.lab.resolve(), args.runtime.resolve())

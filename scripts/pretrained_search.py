#!/usr/bin/env python3
"""Filely's offline JSON-lines search worker. Run with the matching local ML environment."""

import argparse
from collections import defaultdict
from contextlib import redirect_stdout
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import sqlite3
import sys
import time

os.environ.update(HF_HUB_OFFLINE='1', TRANSFORMERS_OFFLINE='1', HF_HUB_DISABLE_TELEMETRY='1',
                  HF_HUB_DISABLE_PROGRESS_BARS='1', TOKENIZERS_PARALLELISM='false', DO_NOT_TRACK='1')
os.umask(0o077)

from attachment_intent import AttachmentIndex

import numpy as np
import torch
from sentence_transformers import SentenceTransformer, CrossEncoder

# Public pretrained artifacts pinned in the baseline study. Fine-tuned checkpoints use other hashes.
PINNED = {
    'embedding': ('5c38ec7c405ec4b44b94cc5a9bb96e735b38267a', '3c9f31665447c8911517620762200d2245a2518d6e7208acc78cd9db317e21ad'),
    'reranker': ('233902d25c440f23af6f7d6e94d2946bac0bee0a', '821d1aa69520101d6e0737f78a042ae25b19e5cb9160701909d10434f4aeb0ae'),
}


def file_sha(path):
    with Path(path).open('rb') as stream:
        return hashlib.file_digest(stream, 'sha256').hexdigest()


def load_retrieval(path):
    spec = importlib.util.spec_from_file_location('filely_pinned_retrieval', path)
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


class LiveSearch:
    def __init__(self, config, cache):
        self.retrieval = load_retrieval(config['retrieval_source'])
        for role, (_, expected) in PINNED.items():
            if file_sha(Path(config[role]) / 'model.safetensors') != expected:
                raise ValueError('Unexpected pretrained model')
        torch.set_num_threads(4)
        self.encoder = SentenceTransformer(config['embedding'], device='cpu', local_files_only=True, trust_remote_code=False)
        self.encoder.max_seq_length = 512
        self.encoder.eval()
        self.reranker = CrossEncoder(config['reranker'], device='cpu', max_length=512, activation_fn=torch.nn.Identity(),
                                     local_files_only=True, trust_remote_code=False)
        self.reranker.eval()
        self.dimension = self.encoder.get_embedding_dimension()
        cache.mkdir(parents=True, exist_ok=True)
        self.db = sqlite3.connect(cache / ('bge-' + PINNED['embedding'][0] + '-v1.sqlite3'))
        self.db.execute('CREATE TABLE IF NOT EXISTS vectors(key BLOB PRIMARY KEY, value BLOB NOT NULL) WITHOUT ROWID')
        self.ready = False

    def index(self, docs):
        # On a failed update, no query may see the previous set of selected folders.
        self.ready = False
        chunks = self.retrieval.chunk_documents(docs)
        keys = [hashlib.sha256(c.text.encode()).digest() for c in chunks]
        text_by_key = {key:chunk.text for key, chunk in zip(keys,chunks,strict=True)}
        vectors = {}
        stale = []
        for key, blob in self.db.execute('SELECT key, value FROM vectors'):
            if key not in text_by_key:
                stale.append((key,))
            elif len(blob) == self.dimension * 4:
                vector = np.frombuffer(blob, dtype='<f4')
                if np.isfinite(vector).all():
                    vectors[key] = vector
        missing = [key for key in text_by_key if key not in vectors]
        for offset in range(0, len(missing), 128):
            batch = missing[offset:offset + 128]
            encoded = self.encoder.encode([text_by_key[key] for key in batch], batch_size=16, normalize_embeddings=True,
                                          show_progress_bar=False, convert_to_numpy=True).astype('<f4', copy=False)
            if encoded.shape != (len(batch), self.dimension) or not np.isfinite(encoded).all():
                raise ValueError('Invalid document embeddings')
            with self.db:
                self.db.executemany('INSERT OR REPLACE INTO vectors VALUES (?, ?)',
                                    [(key, row.tobytes()) for key, row in zip(batch, encoded, strict=True)])
            vectors.update(zip(batch, encoded, strict=True))
        with self.db:
            self.db.executemany('DELETE FROM vectors WHERE key = ?', stale)
        self.chunks = chunks
        self.matrix = np.stack([vectors[key] for key in keys]) if keys else np.empty((0,self.dimension), dtype=np.float32)
        self.indices = defaultdict(list)
        for index, chunk in enumerate(chunks):
            self.indices[chunk.file_id].append(index)
        self.lexical = self.retrieval.BM25(docs)
        self.formats = {d['id']:d['extension'].casefold().lstrip('.') for d in docs}
        self.intent = AttachmentIndex(docs)
        self.ready = True
        return {'count': len(docs), 'chunks': len(chunks), 'encoded': len(missing)}

    def rank(self, request):
        if not self.ready:
            raise ValueError('Index unavailable')
        query = request['query'].strip()[:14000]
        formats = {ext.casefold().lstrip('.') for ext in request.get('extensions', [])}
        excluded = {ext.casefold().lstrip('.') for ext in request.get('excluded_extensions', [])}
        eligible = {fid for fid, ext in self.formats.items()
                    if (not formats or ext in formats) and ext not in excluded}
        if not query or not eligible:
            return []
        plan = self.intent.plan(query, eligible, request.get('now'))
        query = plan.query
        lexical = [row for row in self.lexical.rank(query) if row['id'] in eligible][:30]
        vector = self.encoder.encode(self.retrieval.EMBEDDING_QUERY_PREFIX + query, normalize_embeddings=True,
                                     show_progress_bar=False, convert_to_numpy=True)
        similarities = self.matrix @ vector
        selected, dense = {}, []
        for fid in eligible:
            indices = sorted(self.indices[fid], key=lambda i:(-float(similarities[i]), self.chunks[i].id))[:2]
            selected[fid] = indices
            dense.append({'id':fid, 'score':float(similarities[indices[0]])})
        dense.sort(key=lambda r:(-r['score'],r['id']))
        hybrid = self.retrieval.reciprocal_rank_fusion([lexical,dense[:30]], k=30)
        reserved = [fid for fid in request.get('app_ids',[]) if fid in eligible][:10]
        pool = list(dict.fromkeys(plan.reserves + reserved + [r['id'] for r in hybrid]))[:30]
        indices = [i for fid in pool for i in selected[fid]]
        pairs = [(query, self.chunks[i].text) for i in indices]
        logits = self.reranker.predict(pairs, batch_size=16, convert_to_numpy=True, show_progress_bar=False)
        scores = {}
        for i, logit in zip(indices, np.asarray(logits).reshape(-1), strict=True):
            if not np.isfinite(logit):
                raise ValueError('Invalid reranking score')
            fid = self.chunks[i].file_id
            scores[fid] = max(float(logit), scores.get(fid, -np.inf))
        order = plan.order(sorted(scores, key=lambda fid: (-scores[fid], fid)))
        # Scores reflect the final ordering, even after promotions.
        return [{'id': fid, 'score': float(len(order) - position)} for position, fid in enumerate(order)]


def serve(config, cache):
    engine = None
    for line in sys.stdin:
        reply = {'id': None, 'op': None}
        try:
            message = json.loads(line)
            reply.update(id=message['id'], op=message['op'])
            start = time.monotonic()
            with redirect_stdout(sys.stderr):
                if engine is None:
                    engine = LiveSearch(config, cache)
                if message['op'] == 'index':
                    reply.update(engine.index(message['docs']))
                elif message['op'] == 'rank':
                    reply['results'] = engine.rank(message)
                else:
                    raise ValueError('Unknown operation')
            reply.update(ok=True, elapsed_ms=round((time.monotonic()-start)*1000))
        except Exception as error:
            # Keep paths, user-authored queries and document excerpts out of logs.
            reply.update(ok=False, error=f'{type(error).__name__} during local search')
        print(json.dumps(reply, allow_nan=False), flush=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--config', type=Path, required=True)
    parser.add_argument('--cache', type=Path, required=True)
    options = parser.parse_args()
    serve(json.loads(options.config.read_text()), options.cache)

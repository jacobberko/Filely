#!/usr/bin/env python3
"""Download two official pretrained models; never reads the document corpus.

Run once with network access, then evaluation uses these snapshots offline.
Resolved commit hashes and local paths are saved for reproducibility.
Later invocations verify and reuse the saved revisions without network access.
Use --refresh to fetch the same pinned releases again.
"""

from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import json
import os
from pathlib import Path

# Set before importing Hugging Face libraries. Downloads are anonymous.
os.environ["HF_HUB_DISABLE_TELEMETRY"] = "1"
os.environ["DO_NOT_TRACK"] = "1"

MODEL_SPECS = {
    "embedding": {
        "repo_id": "BAAI/bge-small-en-v1.5", "license": "MIT",
        "revision": "5c38ec7c405ec4b44b94cc5a9bb96e735b38267a",
        "sha256": "3c9f31665447c8911517620762200d2245a2518d6e7208acc78cd9db317e21ad",
    },
    "reranker": {
        "repo_id": "cross-encoder/ms-marco-MiniLM-L6-v2", "license": "Apache-2.0",
        "revision": "233902d25c440f23af6f7d6e94d2946bac0bee0a",
        "sha256": "821d1aa69520101d6e0737f78a042ae25b19e5cb9160701909d10434f4aeb0ae",
    },
}


def artifact_hashes(local: Path) -> dict[str, dict[str, str | int]]:
    """Hash weight bytes, following HF's local snapshot-to-blob symlinks."""
    root_weights = list(local.glob("*.safetensors"))
    if not root_weights:
        raise RuntimeError(f"Snapshot has no safetensors weights: {local}")
    artifacts = {}
    for path in sorted(local.rglob("*.safetensors")):
        if not path.is_file() or path.stat().st_size == 0:
            raise RuntimeError(f"Missing or empty weight artifact: {path}")
        digest = hashlib.sha256()
        with path.open("rb") as handle:
            for block in iter(lambda: handle.read(1024 * 1024), b""):
                digest.update(block)
        artifacts[path.relative_to(local).as_posix()] = {
            "sha256":digest.hexdigest(), "size_bytes":path.stat().st_size,
        }
    return artifacts


def verify_record(key: str, record: dict) -> dict[str, dict[str, str | int]]:
    spec = MODEL_SPECS[key]
    if record.get("repo_id") != spec["repo_id"]:
        raise RuntimeError(f"Unexpected repository for {key}; expected {spec['repo_id']}")
    revision = record.get("revision", "")
    if revision != spec["revision"]:
        raise RuntimeError(f"Invalid pinned revision for {key}")
    local = Path(record.get("path", ""))
    repo_directory = "models--" + spec["repo_id"].replace("/", "--")
    if not local.is_dir() or local.name != revision or local.parent.name != "snapshots" or local.parent.parent.name != repo_directory:
        raise RuntimeError(f"Missing or mismatched pinned snapshot for {key}: {local}")
    if not (local / "config.json").is_file() or not any((local / name).is_file() for name in ("tokenizer.json", "vocab.txt", "tokenizer.model")):
        raise RuntimeError(f"Snapshot lacks model configuration or tokenizer for {key}")
    actual = artifact_hashes(local)
    if actual.get("model.safetensors", {}).get("sha256") != spec["sha256"]:
        raise RuntimeError(f"Unexpected pretrained weights for {key}")
    previous = record.get("safetensors_artifacts")
    if previous is not None and previous != actual:
        raise RuntimeError(f"Weight integrity check failed for {key}; existing pinned files changed")
    return actual


def write_manifest(path: Path, data: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_suffix(".tmp.json")
    temporary.write_text(json.dumps(data, indent=2) + "\n")
    temporary.replace(path)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    default_cache = Path(__file__).resolve().parents[1] / ".cache" / "models"
    parser.add_argument("--cache-dir", type=Path, default=default_cache)
    parser.add_argument("--manifest", type=Path)
    parser.add_argument("--refresh", action="store_true", help="Rebuild the manifest for the pinned model releases")
    args = parser.parse_args()
    manifest = args.manifest or args.cache_dir / "model_manifest.json"
    if manifest.exists() and not args.refresh:
        data = json.loads(manifest.read_text())
        if data.get("schema_version") != 1 or set(data.get("models", {})) != set(MODEL_SPECS):
            raise RuntimeError("Unexpected model manifest schema or model keys")
        changed = False
        for key, record in data["models"].items():
            hashes = verify_record(key, record)
            if "safetensors_artifacts" not in record:
                record["safetensors_artifacts"] = hashes
                changed = True
            print(f"Verified pinned {key}: {record['repo_id']} @ {record['revision'][:12]}", flush=True)
        # Old manifests gain hashes locally. Already-hashed manifests are left
        # byte-for-byte unchanged after a successful integrity check.
        if changed:
            write_manifest(manifest, data)
        print(f"Reused model manifest offline: {manifest}")
        return

    args.cache_dir.mkdir(parents=True, exist_ok=True)
    from huggingface_hub import snapshot_download

    records = {}
    for key, spec in MODEL_SPECS.items():
        revision = spec["revision"]
        # No .bin/.pt pickle files, custom Python code, ONNX duplicates, or docs.
        allow_patterns = ["*.json", "*.safetensors", "vocab.txt", "tokenizer.model", "*.model", "merges.txt"]
        snapshot = snapshot_download(
            repo_id=spec["repo_id"], revision=revision, token=False,
            cache_dir=str(args.cache_dir.resolve()), allow_patterns=allow_patterns,
            ignore_patterns=["onnx/*", "openvino/*", "*.bin", "*.pt", "*.py", "*.h5", "*.msgpack"],
        )
        local = Path(snapshot).resolve()
        records[key] = {**spec, "revision":revision,"path":str(local),"source_url":f"https://huggingface.co/{spec['repo_id']}/tree/{revision}"}
        records[key]["safetensors_artifacts"] = verify_record(key, records[key])
        print(f"Ready: {key} {spec['repo_id']} @ {revision[:12]}", flush=True)
    data = {"schema_version":1,"downloaded_at":dt.datetime.now(dt.timezone.utc).isoformat(),"models":records,"remote_custom_code":False,"weight_format":"safetensors","document_data_transmitted":False}
    write_manifest(manifest, data)
    print(f"Model manifest: {manifest}")


if __name__ == "__main__":
    main()

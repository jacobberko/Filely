"""Catch version drift between the app, installer and evaluation lab without loading models."""
import ast
from pathlib import Path
import runpy

import pytest

LAB = Path(__file__).resolve().parents[1]


def test_app_worker_and_lab_require_identical_releases():
    downloader = runpy.run_path(str(LAB / "scripts/download_models.py"))
    source = (LAB.parent / "scripts/pretrained_search.py").read_text()
    pins = next(ast.literal_eval(node.value) for node in ast.parse(source).body
                if isinstance(node, ast.Assign) and isinstance(node.targets[0], ast.Name)
                and node.targets[0].id == "PINNED")
    assert pins == {key: (spec["revision"], spec["sha256"])
                    for key, spec in downloader["MODEL_SPECS"].items()}


def test_reject_changed_checkpoint_even_without_existing_manifest(tmp_path):
    downloader = runpy.run_path(str(LAB / "scripts/download_models.py"))
    spec = downloader["MODEL_SPECS"]["embedding"]
    path = tmp_path / ("models--" + spec["repo_id"].replace("/", "--")) / "snapshots" / spec["revision"]
    path.mkdir(parents=True)
    for name in ("config.json", "tokenizer.json", "model.safetensors"):
        (path / name).write_bytes(b"untrusted")
    with pytest.raises(RuntimeError, match="Unexpected pretrained weights"):
        downloader["verify_record"]("embedding", {**spec, "path": str(path)})

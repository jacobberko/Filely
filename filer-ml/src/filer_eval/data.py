"""Load explicit snapshots only: never discover arbitrary files from the runner."""

import hashlib
import json
from pathlib import Path


def file_hash(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def load_inputs(corpus_path: Path, cases_path: Path) -> tuple[dict, dict]:
    corpus = json.loads(corpus_path.read_text())
    cases = json.loads(cases_path.read_text())
    if corpus.get("schema_version") != 1 or cases.get("schema_version") != 1:
        raise ValueError("Expected schema_version=1 in corpus and cases")
    expected_hash = cases.get("metadata", {}).get("corpus_sha256")
    if expected_hash and expected_hash != file_hash(corpus_path):
        raise ValueError("Cases are bound to a different frozen corpus")
    docs = corpus["docs"]
    queries = cases["cases"]
    if not docs or not queries:
        raise ValueError("Corpus and cases must be nonempty")
    for records, label in [(docs, "document"), (queries, "case")]:
        ids = [item["id"] for item in records]
        if len(ids) != len(set(ids)):
            raise ValueError(f"Duplicate {label} IDs")
    for doc in docs:
        if not isinstance(doc.get("name"), str) or not isinstance(doc.get("text"), str):
            raise ValueError("Every document needs name and text strings")
        # Labels and queries must never enter model representations.
        if set(doc) & {"query", "relevant_ids", "expected_outcome", "label_confirmed"}:
            raise ValueError("Evaluation labels/query fields found in corpus record")
    split_by_group = {}
    for case in queries:
        if not isinstance(case.get("query"), str) or not case["query"].strip():
            raise ValueError("Every case needs a nonempty query")
        if case["expected_outcome"] not in {"single-file", "clarify", "no-match", "unsupported-visual"}:
            raise ValueError("Unknown expected outcome")
        relevant = case.get("relevant_ids", [])
        if not isinstance(relevant, list) or len(relevant) != len(set(relevant)):
            raise ValueError("relevant_ids must be a list of distinct IDs")
        if case.get("label_confirmed") and case["expected_outcome"] == "single-file" and not relevant:
            raise ValueError("Confirmed single-file case needs an accepted target")
        split = case.get("split", cases.get("split", "dev"))
        group = case.get("group_id")
        if not group:
            raise ValueError("Every case needs a group_id before comparing splits")
        if group in split_by_group and split_by_group[group] != split:
            raise ValueError(f"Group {group} leaks across splits")
        split_by_group[group] = split
    if any(split != "dev" for split in split_by_group.values()):
        raise ValueError("This first runner supports development cases only; add explicit split selection before held-out evaluation")
    return corpus, cases

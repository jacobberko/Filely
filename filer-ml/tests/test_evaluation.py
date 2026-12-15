import json

import pytest

from filer_eval.data import load_inputs
from filer_eval.metrics import aggregate, score_case


def case(**overrides):
    return {"id": "q1", "query": "assignment", "expected_outcome": "single-file", "relevant_ids": ["a"],
            "label_confirmed": True, "group_id": "assignment-family", "split": "dev", **overrides}


def test_candidate_failure_remains_in_denominator():
    absent = score_case(case(), [{"id": "b"}], {"b"}, ["b"])
    present = score_case(case(), [{"id": "a"}], {"a", "b"}, ["a", "b"])
    metrics = aggregate([absent, present])
    assert metrics["exact_file_cases"] == 2
    assert metrics["top1_accuracy"] == .5
    assert metrics["target_in_corpus_count"] == 1
    assert absent["candidate_hit"] is False


def test_retrieval_hit_reranking_miss_separate():
    row = score_case(case(), [{"id": "b"}], {"a", "b"}, ["a", "b"])
    assert row["candidate_hit"] is True
    assert row["top1_hit"] is False


def test_equivalent_target_and_reciprocal_rank():
    row = score_case(case(relevant_ids=["a", "a-copy"]), [{"id": "b"}, {"id": "a-copy"}], {"a", "a-copy", "b"})
    assert row["top1_hit"] is False
    assert row["top3_hit"] is True
    assert row["reciprocal_rank_at_10"] == .5


@pytest.mark.parametrize("outcome", ["clarify", "no-match", "unsupported-visual"])
def test_uncertainty_not_scored_as_exact_file(outcome):
    row = score_case(case(expected_outcome=outcome, relevant_ids=[]), [{"id": "b"}], {"b"})
    assert row["top1_hit"] is None
    assert aggregate([row])["exact_file_cases"] == 0
    assert row["uncertainty_status"] == "not-implemented-or-calibrated"


def test_duplicate_ranked_files_rejected():
    with pytest.raises(ValueError, match="Duplicate files"):
        score_case(case(), [{"id": "a"}, {"id": "a"}], {"a"})


def test_snapshot_rejects_label_leakage_and_group_split_leakage(tmp_path):
    c = tmp_path / "corpus.json"
    q = tmp_path / "cases.json"
    c.write_text(json.dumps({"schema_version": 1, "docs": [{"id": "a", "name": "A", "text": "body", "query": "answer leak"}]}))
    q.write_text(json.dumps({"schema_version": 1, "cases": [case()]}))
    with pytest.raises(ValueError, match="labels/query"):
        load_inputs(c, q)
    c.write_text(json.dumps({"schema_version": 1, "docs": [{"id": "a", "name": "A", "text": "body"}]}))
    q.write_text(json.dumps({"schema_version": 1, "cases": [case(), case(id="q2", split="test")]}))
    with pytest.raises(ValueError, match="leaks across splits"):
        load_inputs(c, q)


def test_snapshot_rejects_mismatched_corpus_hash(tmp_path):
    c, q = tmp_path / "corpus.json", tmp_path / "cases.json"
    c.write_text(json.dumps({"schema_version": 1, "docs": [{"id": "a", "name": "A", "text": "body"}]}))
    q.write_text(json.dumps({"schema_version": 1, "cases": [case()], "metadata": {"corpus_sha256": "wrong"}}))
    with pytest.raises(ValueError, match="different frozen corpus"):
        load_inputs(c, q)


def test_runner_rejects_test_split_until_supported(tmp_path):
    c, q = tmp_path / "corpus.json", tmp_path / "cases.json"
    c.write_text(json.dumps({"schema_version": 1, "docs": [{"id": "a", "name": "A", "text": "body"}]}))
    q.write_text(json.dumps({"schema_version": 1, "cases": [case(split="test")]}))
    with pytest.raises(ValueError, match="development cases only"):
        load_inputs(c, q)


def test_production_shortlist_comparison_limit_is_enforced(tmp_path):
    from argparse import Namespace
    from filer_eval.cli import evaluate
    from filer_eval.data import file_hash
    c, q, p = tmp_path / "corpus.json", tmp_path / "cases.json", tmp_path / "production.json"
    c.write_text(json.dumps({"schema_version": 1, "docs": [{"id": "a", "name": "A", "text": "body"}]}))
    q.write_text(json.dumps({"schema_version": 1, "cases": [case()]}))
    p.write_text(json.dumps({"metadata": {"corpus_sha256": file_hash(c), "cases_sha256": file_hash(q), "rank_limit": 30}, "rankings": {}}))
    with pytest.raises(ValueError, match="exceeds the saved"):
        evaluate(Namespace(corpus=c, cases=q, case=None, production=p, candidates=31))

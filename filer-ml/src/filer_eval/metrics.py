"""Metrics operate on file IDs, not chunks or scores from different models."""


def score_case(case: dict, ranked: list[dict], corpus_ids: set[str], candidate_ids=None) -> dict:
    ids = [row["id"] for row in ranked]
    if len(ids) != len(set(ids)):
        raise ValueError("Duplicate files in ranking would inflate top-k results")
    if set(ids) - corpus_ids:
        raise ValueError("Ranking contains documents outside the frozen corpus")
    eligible = case.get("label_confirmed", False) and case["expected_outcome"] == "single-file"
    targets = set(case.get("relevant_ids", []))
    rank = next((i + 1 for i, file_id in enumerate(ids) if file_id in targets), None)
    available = bool(targets & corpus_ids) if eligible else None
    candidates = set(ids if candidate_ids is None else candidate_ids)
    return {
        "eligible_for_exact_file_metrics": eligible,
        "target_in_corpus": available,
        "first_relevant_rank": rank if eligible else None,
        "top1_hit": rank == 1 if eligible else None,
        "top3_hit": (rank is not None and rank <= 3) if eligible else None,
        "reciprocal_rank_at_10": (1 / rank if rank is not None and rank <= 10 else 0.0) if eligible else None,
        "candidate_hit": bool(targets & candidates) if eligible else None,
        "suggestion_count": min(3, len(ids)),
        "uncertainty_status": "not-implemented-or-calibrated" if not eligible else None,
    }


def aggregate(rows: list[dict]) -> dict:
    eligible = [row for row in rows if row["eligible_for_exact_file_metrics"]]
    n = len(eligible)
    return {
        "evaluated_cases": len(rows), "exact_file_cases": n,
        "target_in_corpus_count": sum(row["target_in_corpus"] for row in eligible),
        "top1_hits": sum(row["top1_hit"] for row in eligible),
        "top3_hits": sum(row["top3_hit"] for row in eligible),
        "top1_accuracy": sum(row["top1_hit"] for row in eligible) / n if n else None,
        "top3_accuracy": sum(row["top3_hit"] for row in eligible) / n if n else None,
        "mrr_at_10": sum(row["reciprocal_rank_at_10"] for row in eligible) / n if n else None,
        "candidate_hits": sum(row["candidate_hit"] for row in eligible),
        "candidate_hit_rate": sum(row["candidate_hit"] for row in eligible) / n if n else None,
        "uncertainty_cases_excluded": len(rows) - n,
    }

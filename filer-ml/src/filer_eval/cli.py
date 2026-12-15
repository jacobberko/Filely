"""Run the same frozen questions through every baseline, then score file IDs."""

import argparse
from datetime import datetime, timezone
import importlib.metadata
import json
import os
from pathlib import Path
import platform
import statistics
import time

from .data import file_hash, load_inputs
from .metrics import aggregate, score_case


def save_json(path, data):
    path.write_text(json.dumps(data, ensure_ascii=False, indent=2, allow_nan=False) + "\n")


def source_fingerprints(root):
    paths = sorted((root / "src").rglob("*.py")) + sorted((root / "scripts").glob("*.py")) + sorted((root / "scripts").glob("*.swift"))
    return {str(p.relative_to(root)): file_hash(p) for p in paths}


def report(run):
    lines = ["# Filely retrieval evaluation", "", f"Run: {run['run_id']}. Offline replay of a frozen **development** snapshot.", "",
             "No weights were trained. No Gmail capture, picker action, or upload was tested.", "",
             f"Corpus: {run['corpus']['documents']} files. Queries: {len(run['cases'])}.", "",
             "| Method | Correct first | Correct in first 3 | Candidate hits | MRR@10 |",
             "| --- | ---: | ---: | ---: | ---: |"]
    for name, metric in run["summary"].items():
        n = metric["exact_file_cases"]
        mrr = f"{metric['mrr_at_10']:.3f}" if n else "n/a"
        lines.append(f"| {name} | {metric['top1_hits']}/{n} | {metric['top3_hits']}/{n} | {metric['candidate_hits']}/{n} | {mrr} |")
    lines += ["", f"Candidate lists contain at most {run['configuration']['candidate_k']} files. Rerank candidate hits refer to the hybrid shortlist BEFORE reranking.",
              "MRR@10 averages 1/rank of the first accepted answer (zero if outside the first ten). Missing targets remain failures in the denominator.", "",
              "## Per-case ranks", "", "A dash means absent from the returned list; uncertainty cases are deliberately not scored as exact-file requests.", ""]
    methods = list(run["summary"])
    lines += ["| Case | Expected outcome | " + " | ".join(methods) + " |", "| --- | --- | " + " | ".join("---:" for _ in methods) + " |"]
    for case in run["cases"]:
        vals = [str(case["methods"][m]["metrics"]["first_relevant_rank"] or "—") for m in methods]
        lines.append(f"| {case['id']} | {case['expected_outcome']} | " + " | ".join(vals) + " |")
    lines += ["", "## Limits", ""] + [f"- {x}" for x in run["limitations"]]
    lines += ["", "## Timing", "", f"Index/model preparation: {run['timing']['build_seconds']:.2f}s. Query times below include local inference but exclude model loading/index construction.", ""]
    for name, values in run["timing"]["stages_ms"].items():
        lines.append(f"- {name}: median {statistics.median(values):.1f}ms, max {max(values):.1f}ms over {len(values)} queries.")
    return "\n".join(lines) + "\n"


def evaluate(args):
    os.umask(0o077)
    root = Path(__file__).resolve().parents[2]
    sources = source_fingerprints(root)
    lock_hash = file_hash(root / "uv.lock") if (root / "uv.lock").exists() else None
    # Downloading weights is a separate explicit step. Evaluation has no remote API.
    os.environ["HF_HUB_OFFLINE"] = "1"
    os.environ["TRANSFORMERS_OFFLINE"] = "1"
    os.environ["HF_HUB_DISABLE_TELEMETRY"] = "1"
    os.environ["DO_NOT_TRACK"] = "1"
    os.environ["TOKENIZERS_PARALLELISM"] = "false"
    corpus, case_file = load_inputs(args.corpus, args.cases)
    corpus_ids = {d["id"] for d in corpus["docs"]}
    names = {d["id"]: d["name"] for d in corpus["docs"]}
    selected = [c for c in case_file["cases"] if not args.case or c["id"] == args.case]
    if not selected:
        raise ValueError("No matching cases")
    corpus_sha, cases_sha = file_hash(args.corpus), file_hash(args.cases)
    production = None
    if args.production:
        production = json.loads(args.production.read_text())
        if production["metadata"].get("corpus_sha256") != corpus_sha or production["metadata"].get("cases_sha256") != cases_sha:
            raise ValueError("Production scores were computed on different inputs; re-export the snapshot")
        if args.candidates > production["metadata"].get("rank_limit", 0):
            raise ValueError("Candidate count exceeds the saved production ranking limit; re-export that baseline first")
    started = time.perf_counter()
    models = None
    if args.lexical_only:
        from .retrieval import BM25Index
        engine = BM25Index(corpus["docs"])
        build = {"mode": "lexical-only"}
    else:
        import torch
        from .retrieval import RetrievalBaseline
        if args.device == "mps" and not torch.backends.mps.is_available():
            raise ValueError("Apple GPU is unavailable in this runtime; use --device cpu")
        torch.set_num_threads(args.threads)
        torch.manual_seed(0)
        models = json.loads(args.models.read_text())
        engine = RetrievalBaseline(corpus["docs"], args.cache, model_paths=models["models"],
                                   device=args.device, batch_size=args.batch_size)
        print("Building local document representations and embeddings…", flush=True)
        build = engine.build()
    build_seconds = time.perf_counter() - started
    outcomes, stage_times = [], {}
    for case in selected:
        if args.lexical_only:
            t = time.perf_counter()
            predictions = {"bm25": engine.rank(case["query"], k=args.candidates),
                           "timing_ms": {"bm25": (time.perf_counter() - t) * 1000}}
        else:
            predictions = engine.rank(case["query"], k=args.candidates)
        timing = predictions.pop("timing_ms")
        input_limits = predictions.pop("input_limits", {})
        for stage, elapsed in timing.items():
            stage_times.setdefault(stage, []).append(elapsed)
        if production is not None:
            predictions = {"app_baseline": production["rankings"][case["id"]][:args.candidates], **predictions}
        methods = {}
        for method, ranking in predictions.items():
            candidate_ids = [r["id"] for r in predictions["hybrid"]] if method == "rerank" else None
            metrics = score_case(case, ranking, corpus_ids, candidate_ids)
            methods[method] = {"metrics": metrics, "ranking": [{**r, "name": names[r["id"]]} for r in ranking]}
        outcomes.append({"id": case["id"], "query": case["query"], "expected_outcome": case["expected_outcome"],
                         "label_confirmed": case["label_confirmed"], "relevant_ids": case["relevant_ids"],
                         "group_id": case["group_id"], "split": case.get("split", "dev"),
                         "input_limits": input_limits, "methods": methods})
        progress = {method: result["metrics"]["first_relevant_rank"] for method, result in methods.items()}
        print(f"{case['id']}: target ranks {progress}", flush=True)
    summary = {method: aggregate([c["methods"][method]["metrics"] for c in outcomes]) for method in outcomes[0]["methods"]}
    now = datetime.now(timezone.utc)
    run_id = now.strftime("%Y%m%dT%H%M%S.%fZ")
    destination = args.output or Path(".runs") / run_id
    if source_fingerprints(root) != sources:
        raise ValueError("Experiment code changed during the run; freeze the code and rerun using the cached embeddings")
    if file_hash(args.corpus) != corpus_sha or file_hash(args.cases) != cases_sha:
        raise ValueError("Frozen inputs changed during the run; results were not saved")
    if lock_hash is not None and file_hash(root / "uv.lock") != lock_hash:
        raise ValueError("Dependency lockfile changed during the run; results were not saved")
    destination.mkdir(parents=True, exist_ok=False, mode=0o700)
    versions = {}
    for package in ["sentence-transformers", "torch", "transformers", "numpy", "huggingface-hub"]:
        try:
            versions[package] = importlib.metadata.version(package)
        except importlib.metadata.PackageNotFoundError:
            pass
    run = {
        "schema_version": 1, "run_id": run_id, "created_at": now.isoformat(),
        "mode": "lexical-only" if args.lexical_only else "offline-development-pretrained-baseline", "training_performed": False,
        "corpus": {"documents":len(corpus_ids), "sha256":corpus_sha, "metadata":corpus.get("metadata", {})},
        "cases_sha256": cases_sha, "model_manifest": models,
        "production_baseline_metadata": production["metadata"] if production else None,
        "configuration": {"candidate_k":args.candidates, "device":args.device, "batch_size":args.batch_size, "threads":args.threads, "seed":0, "offline":True},
        "environment": {"python":platform.python_version(), "system":platform.platform(), "packages":versions},
        "source_sha256": sources, "source_unchanged_during_run": True, "lockfile_sha256": lock_hash,
        "build":build, "timing":{"build_seconds":build_seconds,"stages_ms":stage_times},
        "summary":summary, "cases":outcomes,
        "limitations": [
            "Development cases already inspected by the builders; no held-out generalization claim.",
            "The lab reads supplied text and metadata. It does not operate the macOS picker or evaluate document extraction.",
            "Filename, type, folder and bounded text are used by new models; modification dates are retained in the snapshot but not used by the new retrieval methods.",
            "All pretrained retrieval stages may return irrelevant matches. No calibrated abstention or ambiguity policy is implemented; those cases are observed but excluded from exact-file metrics.",
            "Model scores are ranking scores, not probabilities. Do not compare numeric scores across methods.",
            "Timing is a small offline sample, not a measured live app latency guarantee.",
        ],
    }
    save_json(destination / "results.json", run)
    (destination / "report.md").write_text(report(run))
    print(f"Saved {destination / 'report.md'}", flush=True)


def explain(args):
    run = json.loads(args.run.read_text())
    case = next((c for c in run["cases"] if c["id"] == args.case), None)
    if case is None:
        raise ValueError("Case not in run")
    print(f"{case['id']}: {case['query']}\n")
    for method, result in case["methods"].items():
        m = result["metrics"]
        print(f"{method}: target rank={m['first_relevant_rank']}; candidate hit={m['candidate_hit']}")
        for i, row in enumerate(result["ranking"][:3], 1):
            target = " [accepted answer]" if row["id"] in case["relevant_ids"] else ""
            print(f"  {i}. {row['name']} ({row['score']:.4f}){target}")
        print()
    print("Scores are method-specific ranking scores, not confidence probabilities.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    run = commands.add_parser("run", help="Evaluate frozen inputs locally")
    run.add_argument("--corpus", type=Path, required=True)
    run.add_argument("--cases", type=Path, required=True)
    run.add_argument("--production", type=Path)
    run.add_argument("--models", type=Path, default=Path(".cache/models/model_manifest.json"))
    run.add_argument("--cache", type=Path, default=Path(".cache/embeddings"))
    run.add_argument("--output", type=Path)
    run.add_argument("--case")
    run.add_argument("--candidates", type=int, default=30)
    run.add_argument("--device", choices=["cpu", "mps"], default="cpu")
    run.add_argument("--batch-size", type=int, default=16)
    run.add_argument("--threads", type=int, default=4)
    run.add_argument("--lexical-only", action="store_true")
    run.set_defaults(func=evaluate)
    inspect = commands.add_parser("explain", help="Walk through one saved result")
    inspect.add_argument("--run", type=Path, required=True)
    inspect.add_argument("--case", required=True)
    inspect.set_defaults(func=explain)
    args = parser.parse_args()
    if args.command == "run" and min(args.candidates, args.batch_size, args.threads) < 1:
        parser.error("candidates, batch-size and threads must be positive")
    try:
        args.func(args)
    except (ValueError, FileNotFoundError, KeyError) as error:
        parser.exit(2, f"Error: {error}\n")

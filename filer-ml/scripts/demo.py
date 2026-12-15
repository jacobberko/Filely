"""Exercise the app's CPU worker on fictional documents without opening mail."""
import argparse
import json
from pathlib import Path
import subprocess
import sys
import tempfile

LAB = Path(__file__).resolve().parents[1]
WORKER = LAB.parent / "scripts/pretrained_search.py"
EXAMPLES = LAB / "examples"
QUERIES = [
    "Please attach the editable Word version of my software engineering resume.",
    "Please attach the PDF version of my software engineering resume.",
    "Can you send the plan for predicting when buses will arrive?",
    "Could you send the full study on contrastive learning with the methods and appendix?",
    "Please attach the CS400 homework 3 questions, not the solutions.",
]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--query", help="Try a new query against the same fictional files")
    args = parser.parse_args()
    manifest = LAB / ".cache/models/model_manifest.json"
    if not manifest.is_file():
        parser.error("Run scripts/download_models.py in the lab environment first.")
    models = json.loads(manifest.read_text())["models"]
    config = {role: models[role]["path"] for role in ("embedding", "reranker")}
    config["retrieval_source"] = str(LAB / "src/filer_eval/retrieval.py")
    docs = json.loads((EXAMPLES / "corpus.json").read_text())["docs"]
    names = {doc["id"]: doc["name"] for doc in docs}
    queries = [args.query] if args.query is not None else QUERIES
    # Omit Swift format filters, native candidates, and all ground truth.
    requests = [{"op": "index", "id": 0, "docs": docs}]
    requests += [{"op": "rank", "id": i, "query": q} for i, q in enumerate(queries, 1)]
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "config.json"
        path.write_text(json.dumps(config))
        run = subprocess.run(
            [sys.executable, "-B", WORKER, "--config", path, "--cache", tmp],
            input="".join(json.dumps(r) + "\n" for r in requests), text=True,
            stdout=subprocess.PIPE, check=True, timeout=300,
        )
    replies = [json.loads(line) for line in run.stdout.splitlines()]
    for request, reply in zip(requests, replies, strict=True):
        if not reply["ok"] or (reply["id"], reply["op"]) != (request["id"], request["op"]):
            raise SystemExit(reply.get("error", "Unexpected worker reply"))
        if reply["op"] == "index":
            print(f"Indexed {reply['count']} fictional files. Local ML worker only.")
            continue
        print(f"\n{request['query']}")
        for i, row in enumerate(reply["results"], 1):
            print(f"  {i}. {names[row['id']]}")


if __name__ == "__main__":
    main()

"""Build and run the attachment benchmark on the bundled fictional corpus."""
from pathlib import Path
import argparse
import sys
import json
from tempfile import TemporaryDirectory
import subprocess
import hashlib

from score import score

ROOT = Path(__file__).resolve().parent
LAB = ROOT.parents[1]
FIXTURE = ROOT / 'challenge'


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--config", type=Path, help="Use an existing local Filely model configuration")
    parser.add_argument("--lexical-shortlist", action="store_true",
                        help="Omit native semantic reranking on the prepared path only")
    parser.add_argument("--baseline", action="store_true",
                        help="Disable the attachment cues on both paths for a controlled comparison")
    args = parser.parse_args()
    if args.config:
        config = json.loads(args.config.read_text())
    else:
        manifest = LAB / ".cache/models/model_manifest.json"
        if not manifest.is_file():
            parser.error("Install the lab models or pass --config")
        models = json.loads(manifest.read_text())["models"]
        config = {key: models[key]["path"] for key in ("embedding", "reranker")}
        config["python"] = sys.executable
    config["retrieval_source"] = str(LAB / "src/filer_eval/retrieval.py")
    config["disable_intent"] = args.baseline
    corpus = FIXTURE / "corpus.json"
    cases = FIXTURE / "cases.json"
    docs = json.loads(corpus.read_text())
    queries = json.loads(cases.read_text())
    positions = {doc['id']: index for index, doc in enumerate(docs)}
    if len(positions) != len(docs) or len(set(q['id'] for q in queries)) != len(queries):
        raise ValueError("Duplicate document or query ID")
    targets = [positions[q['target']] for q in queries]
    with TemporaryDirectory() as directory:
        tmp = Path(directory)
        cfg = tmp / "config.json"
        cfg.write_text(json.dumps(config))
        inputs = tmp / "inputs.json"
        inputs.write_text(json.dumps([{"query": q["query"]} for q in queries]))
        subprocess.run([ROOT / 'build.sh', tmp], check=True, stdout=sys.stderr)
        out = tmp / "results.json"
        subprocess.run([tmp / "replay", corpus, inputs, cfg, ROOT / "observe.py", tmp, out]
                       + (["--lexical-shortlist"] if args.lexical_shortlist else []), check=True)
        data = json.loads(out.read_text())
        summary = score(data["pairs"], targets)
        summary["attachment_cues"] = not args.baseline
        pools = [json.loads(line) for line in (tmp / "pools.jsonl").read_text().splitlines()][2:]
        if len(pools) != len(queries) * 2:
            raise ValueError("Missing candidate observations")
        summary["identical_candidate_pools"] = sum(a == b for a, b in zip(pools[::2], pools[1::2], strict=True))
        for j, version in enumerate(("original", "prepared")):
            selected = [pools[2*i + ((i+j) % 2)] for i in range(len(queries))]
            for pair, pool in zip(data["pairs"], selected, strict=True):
                if len(pool) > 30 or not set(pair[j]["mlIDs"]).issubset(pool):
                    raise ValueError("Unexpected candidates")
            summary[version]["in_pool"] = sum(t in row for t, row in zip(targets, selected, strict=True))
        summary.update(lexical_shortlist=data["lexicalShortlist"], files=data["count"], apple_embedding=data["appleEmbedding"],
                       preparation_ms=round(data["preparationMs"], 2),
                       hashes={p.name: hashlib.sha256(p.read_bytes()).hexdigest() for p in [corpus, cases]})
        print(json.dumps(summary, indent=2))


if __name__ == '__main__':
    main()

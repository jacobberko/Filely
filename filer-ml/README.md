# Filely retrieval lab

Which stage put the wrong attachment first? Run the same requests through keyword search, dense retrieval, rank fusion and a cross-encoder, then compare file IDs at each step. The lab reads [fictional documents](examples/corpus.json) and a separate [answer key](examples/cases.json). It trains no models and needs no Gmail access.

For the product, [try the browser demo](https://jacobberko.com/Filely/) or [install Filely from source](../README.md#install-from-source-and-try-the-demo). The [research report (PDF)](../docs/Filely-Research.pdf) explains the experiments and their limits.

## Start with keywords

From this directory, use Python 3.12. This command requires only the standard library.

```sh
PYTHONPATH=src python3 -m filer_eval run --lexical-only \
  --corpus examples/corpus.json --cases examples/cases.json
```

For the model comparison, install [uv](https://docs.astral.sh/uv/) and run the following commands from `filer-ml`. The first setup downloads Python dependencies and the pretrained models.

```sh
uv sync --locked --python 3.12
.venv/bin/python scripts/download_models.py
.venv/bin/python scripts/demo.py
.venv/bin/python scripts/demo.py --query "Can you send the plan for predicting when buses will arrive?"
.venv/bin/python -m filer_eval run --corpus examples/corpus.json \
  --cases examples/cases.json --output .runs/walkthrough
.venv/bin/python -m filer_eval explain --run .runs/walkthrough/results.json --case SMOKE-02
```

The named output directory must be new. For subsequent runs omit `--output` to create a timestamped directory. Each comparison run saves `report.md` and `results.json` with rankings, input hashes, configuration and timings. Private inputs, paths, excerpts, model caches and result files belong outside source control.

The lab keeps its models separate from the menu bar app. To enable pretrained search in Filely after downloading the models, run `filer-ml/.venv/bin/python scripts/setup-pretrained-search.py --lab ./filer-ml` from the repository root and restart the app. Standard search works without this setup.

## One failure you can reproduce

The second labeled request asks for the homework questions and explicitly excludes the solutions. In the stage comparison on the 14-document fixture, the intended handout ranked second in BM25, first after rank fusion, and second again after reranking. The handout reached the candidate pool. The cross-encoder preferred the solutions.

| Stage | First choice correct | Correct within three |
| --- | ---: | ---: |
| BM25 | 3/4 | 4/4 |
| BGE | 4/4 | 4/4 |
| Reciprocal rank fusion | 4/4 | 4/4 |
| MiniLM reranking | 3/4 | 4/4 |

These are CPU smoke checks on developer-authored examples. Four requests have an exact target. One ambiguous request and one absent file have no single correct result and are excluded from the table. The system has no calibrated threshold for withholding poor matches. Since the default pool holds up to 30 files, this tiny corpus does little to stress candidate recall. It cannot establish performance on a real library.

## Test the app's search pipeline

The [attachment benchmark](benchmarks/attachments/README.md) runs the Swift ranker, format rules and Python worker on 40 synthetic requests over 160 files. It measures how often the target reaches the reranker and how often it appears among the suggestions. It compares per-request native scoring with a reusable index. Use `--lexical-shortlist` to skip Apple sentence embeddings for the prepared shortlist, as Filely does when the ML worker is ready. The benchmark runs on macOS and needs no Gmail access.

## How the components fit together

- [The comparison runner](src/filer_eval/cli.py) isolates the retrieval stages. [Retrieval](src/filer_eval/retrieval.py) combines BM25 and BGE file ranks. MiniLM evaluates up to two passages per candidate. [Metrics](src/filer_eval/metrics.py) count files once, keep missing targets in the denominator and distinguish candidate misses from ordering errors. This baseline omits the app’s attachment rules.
- [The demo](scripts/demo.py) invokes [Filely’s worker](../scripts/pretrained_search.py) in a temporary directory. [Attachment rules](../scripts/attachment_intent.py) focus the query on relevant sentences and can reserve and promote files matching a requested document type. The demo omits Swift candidates, format filters and a reference time for recent edits.
- The app builds a [prepared shortlist index](../Sources/FilelyCore/PreparedFileRanker.swift) in the background for the same file snapshot as the worker. It supplies format constraints, native candidates and the current time. Recent edits with matching terms can influence the result. The app keeps modification timestamps in memory and caches document vectors locally. If the worker fails, Filely recomputes [standard search](../Sources/FilelyCore/FileRanker.swift) with Apple sentence embeddings when available.

These offline checks do not measure Gmail draft capture, upload completion or picker latency. The top suggestion can be the wrong file. Preview it before attaching.

## Models

The downloader pins revisions of [BAAI/bge-small-en-v1.5](https://huggingface.co/BAAI/bge-small-en-v1.5) and [cross-encoder/ms-marco-MiniLM-L6-v2](https://huggingface.co/cross-encoder/ms-marco-MiniLM-L6-v2). It verifies the SHA-256 digest of each root safetensors file and stores a local manifest in `.cache/models`. A repeat invocation checks that manifest offline. Weights stay outside the repository. Consult the linked model cards for their licenses.

## Tests

Run `.venv/bin/python -m pytest -q`. Tests cover split leakage, duplicate rankings, missing targets, metrics, tokenization and consistency between the worker and downloader pins. Use the demo above to exercise the real models.

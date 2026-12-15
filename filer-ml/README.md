# Filely retrieval lab

Which stage put the wrong attachment first? Run the same requests through keyword search, dense retrieval, rank fusion and a cross-encoder, then compare file IDs at each step. The lab reads [fictional documents](examples/corpus.json) and a separate [answer key](examples/cases.json). It trains no models and needs no Gmail access.

## Start with keywords

From this directory, use Python 3.12. This command requires only the standard library.

```sh
PYTHONPATH=src python3 -m filer_eval run --lexical-only \
  --corpus examples/corpus.json --cases examples/cases.json
```

For the model comparison, install [uv](https://docs.astral.sh/uv/) and run the following commands.

```sh
uv sync --locked --python 3.12
.venv/bin/python scripts/download_models.py
.venv/bin/python scripts/demo.py
.venv/bin/python scripts/demo.py --query "Can you send the plan for predicting when buses will arrive?"
.venv/bin/python -m filer_eval run --corpus examples/corpus.json \
  --cases examples/cases.json --output .runs/walkthrough
.venv/bin/python -m filer_eval explain --run .runs/walkthrough/results.json --case SMOKE-02
```

The named output directory must be new. For subsequent runs omit `--output` to create a timestamped directory. Each run saves `report.md` and `results.json` with rankings, input hashes, configuration and timings. Private inputs, paths, excerpts, model caches and result files belong outside source control.

## One failure you can reproduce

The second request asks for the homework questions and explicitly excludes the solutions. On the 14-document fixture, the intended handout ranked second in BM25, first after rank fusion, and second again after reranking. The handout reached the candidate pool. The cross-encoder preferred the solutions.

| Stage | First choice correct | Correct within three |
| --- | ---: | ---: |
| BM25 | 3/4 | 4/4 |
| BGE | 4/4 | 4/4 |
| Reciprocal rank fusion | 4/4 | 4/4 |
| MiniLM reranking | 3/4 | 4/4 |

These are CPU smoke checks on developer-authored examples. Four requests have an exact target. One ambiguous request and one absent file have no single correct result and are excluded from the table. The system has no calibrated threshold for withholding poor matches. Since the default pool holds up to 30 files, this tiny corpus does little to stress candidate recall. It cannot establish performance on a real library.

## How the components fit together

- [The comparison runner](src/filer_eval/cli.py) measures each stage separately. [Retrieval](src/filer_eval/retrieval.py) ranks bounded overlapping passages and combines file ranks. The reranker considers up to two passages per candidate. [Metrics](src/filer_eval/metrics.py) count files once, keep missing targets in the denominator and distinguish candidate misses from ordering errors.
- [The demo](scripts/demo.py) invokes [Filely’s actual worker](../scripts/pretrained_search.py) in a temporary directory with no Swift candidate list or extension constraints. It prints the top three files for each prompt.
- In a live picker, Swift also supplies permitted and excluded formats and up to ten native matches. The app may therefore produce a different order. The lab does not test draft detection, indexing, upload completion or picker latency.

## Models

The downloader pins revisions of [BAAI/bge-small-en-v1.5](https://huggingface.co/BAAI/bge-small-en-v1.5) and [cross-encoder/ms-marco-MiniLM-L6-v2](https://huggingface.co/cross-encoder/ms-marco-MiniLM-L6-v2). It verifies the SHA-256 digest of each root safetensors file and stores a local manifest in `.cache/models`. A repeat invocation checks that manifest offline. Weights stay outside the repository. Consult the linked model cards for their licenses.

## Tests

Run `.venv/bin/python -m pytest -q`. Tests cover split leakage, duplicate rankings, missing targets, metrics, tokenization and consistency between the worker and downloader pins. Use the demo above to exercise the real models.

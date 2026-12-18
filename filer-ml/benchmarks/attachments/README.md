# How much work does Filely repeat for every draft?

This offline benchmark runs the Swift shortlist, format rules, worker communication, and local BGE and MiniLM models together. It checks ranking quality and time separately. The app and the benchmark use the same Python worker. No app installation, mail access, or personal files are required.

## Run on macOS

Use the [retrieval lab setup](../../README.md) first, including the model download. From `filer-ml`, run

```sh
.venv/bin/python benchmarks/attachments/benchmark.py --lexical-shortlist --baseline
.venv/bin/python benchmarks/attachments/benchmark.py --lexical-shortlist
(cd benchmarks/attachments && python3 -m unittest test_score.py)
```

Alternatively, invoke the benchmark with Python 3.12 and pass `--config` with the path to a trusted local Filely worker configuration. Each run compiles optimized Swift, runs 60 ranker parity checks plus an empty-index check, builds a temporary vector cache, and prints a JSON summary. The supplied corpus and case files are sufficient to run the test. The [generator](challenge/build_challenge.py) recreates them. Only the scorer gets target IDs.

## What changes

* **Original** uses FileRanker on each query. It reprocesses every eligible document, then optionally uses Apple's English sentence embeddings on up to 18 matches. The ML worker receives up to ten of those results, along with the draft and format constraints.
* **Prepared** builds a term-to-document index, term counts, version families, and per-format corpus statistics once. It visits matching documents at query time. Format filtering still determines the population for scoring. This snapshot uses extra memory and must be replaced whenever the file index changes.
* **Prepared with `--lexical-shortlist`** also skips Apple's optional embedding pass before calling the ML worker. BGE retrieval and MiniLM reranking still run. The shortlist can change, so compare the final ordered suggestions and target hits. The app uses this variant when the ML worker is ready. The app's standard search remains unchanged.

Each case runs twice with alternating order. The clock starts before native ranking and stops after the worker replies. It includes the round trip to Python. It excludes index construction, model startup, a warm-up query for each path, draft capture, and UI display. `native_ms` measures only the first stage. `full_ms` covers both stages. `preparation_ms` is a separate one-time cost. A single run gives descriptive timings on one Mac. Run again on the target hardware before making latency commitments.

## Reading the results

The [challenge](challenge/README.md) contains 40 synthetic requests over 160 files. A high-overlap distractor can be a guide to obtaining a receipt when the request is for the receipt itself. Several other cases require distinguishing versions, formats or roles. The supplied excerpts include synthetic descriptions for images. The benchmark assumes one correct attachment exists for every query.

Use the `prepared` column with `--lexical-shortlist` in both runs. The first command adds `--baseline` to bypass the attachment cues and send the complete draft to the original candidate and reranking stages. The second command enables the new policy. The `original` column in either invocation refers to the unprepared Swift implementation. It uses the same Python policy as the prepared column for that invocation.

| Method | Target reached MiniLM | First | First three |
| --- | ---: | ---: | ---: |
| Complete draft | 39/40 | 0/40 | 15/40 |
| Focused draft with document cues | 39/40 | 1/40 | 18/40 |

The 40 cases do not include timestamps. They test retrieval and ordering without the extra recency channel. In the revised pipeline, 21 intended files reached MiniLM but fell below the first three suggestions. These are difficult, fictional examples. They do not estimate performance on real mail. The separate private replay in the [paper](../../../docs/Filely-Research.pdf) used historical emails and cannot be reproduced with this fixture.

This benchmark does not install an app, read Gmail, measure acceptance or train models.

# Contributing to Filely

The easiest place to start is a ranking failure that another developer can reproduce without a mailbox. The [retrieval lab](filer-ml) includes a case where the handout and its answer key trade places.

## Reproduce a problem safely

Use invented filenames, draft text and document contents. Please keep real email, screenshots of personal folders, exported reports, cached vectors and local paths out of issues and pull requests.

- For a ranking issue, include a fictional query, the expected file and the observed top three. Say whether the picker showed standard or pretrained search, or which lab stage failed.
- For a picker issue, include the macOS and Chrome versions, compose versus reply, and the step where the behavior changed. Test with a recipient-free draft and disposable files. Use [the integration checklist](README_INTEGRATION.md#live-verification-checklist).
- For a new fixture, keep requests and acceptable IDs in `filer-ml/examples/cases.json`. Only document metadata and content belong in `corpus.json`. Group paraphrases together and mark ambiguous or absent targets explicitly.

## Check a change

Run the checks for the part you changed and report the result in your pull request.

| Area | Check |
| --- | --- |
| Swift library, picker, folder monitoring | Run `./scripts/test.sh` on macOS 26+ with Xcode and access to filesystem events. |
| App packaging | Run `./scripts/build.sh`, then use the built-in fictional demo. |
| Python lab | From `filer-ml`, run `uv sync --locked --python 3.12` and `.venv/bin/python -m pytest -q`. |
| Model or ranking changes | Run the [fictional comparison](filer-ml/README.md) and report regressions alongside gains. |

The app installer checks a digest of `filer-ml/src/filer_eval/retrieval.py`. If you change that module, review its diff, update the digest in `scripts/setup-pretrained-search.py` with `shasum -a 256 filer-ml/src/filer_eval/retrieval.py` and exercise the worker. Keep the model revisions and weight hashes synchronized between the downloader and worker.

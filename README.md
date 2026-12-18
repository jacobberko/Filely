# Filely

**Find an attachment from the email you just wrote.** Filely is a macOS menu bar app that suggests up to three local files beside Chrome’s Gmail attachment picker. Preview a match, choose a different file, or use the normal picker. Filely never presses Send.

[Explore the interactive demo](https://jacobberko.com/Filely/) · [Research paper (PDF)](docs/Filely-Research.pdf) · [LaTeX source](research/Filely-Research.tex) · [Run the attachment benchmark](filer-ml/benchmarks/attachments/README.md)

## Install from source and try the demo

On macOS 26 or later, install Xcode with Swift 6 and the macOS 26 SDK or newer. Open Xcode once to finish setup. From a local checkout of this repository, run

```sh
./scripts/install.sh
```

The [installer](scripts/install.sh) builds and signs the app locally, installs it in `~/Applications/Filely.app` and launches it. It leaves an existing installation untouched. Use `--no-open` to skip launch. To build separately, run `./scripts/build.sh release` and open `build/Filely.app`.

Click **See it in action** and then **Show file suggestions**. The demo generates five fictional PDFs, including two versions of a résumé. It uses standard search and needs no Gmail access, folder permission, Accessibility access, Python environment or API key.

### Try the ML worker

Pretrained search is optional. Install [uv](https://docs.astral.sh/uv/) and run the following commands from the repository root. They set up Python 3.12, download the pinned models and run the app’s Python worker against 14 fictional documents.

```sh
cd filer-ml
uv sync --locked --python 3.12
.venv/bin/python scripts/download_models.py
.venv/bin/python scripts/demo.py
```

Here are two examples from the CPU demo, with no native format filter applied.

| Draft excerpt | First result | Second result |
| --- | --- | --- |
| Please attach the editable Word version of my software engineering resume. | Maya Chen Resume.docx | Maya Chen Resume.pdf |
| Please attach the PDF version of my software engineering resume. | Maya Chen Resume.pdf | Maya Chen Resume.docx |

The demo also shows a failure. A request for homework questions put the answer key first. The [evaluation walkthrough](filer-ml/README.md) shows which stage reversed the order and how to reproduce it.

## Use it in Chrome

1. For standard search, skip ahead to adding a folder. To enable pretrained ranking, finish the [ML demo setup](#try-the-ml-worker) above. From the **repository root**, run `filer-ml/.venv/bin/python scripts/setup-pretrained-search.py --lab ./filer-ml`. This creates a separate local runtime, checks the model files and tries a fictional query. Restart Filely after setup.
2. Add a folder in Filely. Start with disposable sample documents. The app refreshes the index when files change.
3. Click **Enable** and allow Filely under **System Settings → Privacy & Security → Accessibility**. This lets Filely identify a supported draft and operate the native picker after you choose a suggestion.
4. Write a Gmail draft in Chrome describing an attachment. Click the paperclip. Check the panel footer to see whether **Pretrained search** or **Standard search** supplied the suggestions.
5. **Preview the file before attaching it.** Filely can suggest a wrong version or an unrelated file, even when the requested document is missing. Click **Attach selected file** only after reviewing it. Chrome and Gmail handle the upload. Check the draft before sending.

The native ranker remains available while the ML worker is starting or unavailable. English picker controls are expected. If Filely cannot identify the active draft, it withholds suggestions. See [integration behavior and manual checks](README_INTEGRATION.md) for context handling, picker validation and limitations.

## What happens on your Mac

- **Indexing.** Filely scans up to 3,000 files per selected folder. It reads bounded excerpts from text files, PDFs, Office Open XML documents and Jupyter notebooks, and uses local text recognition for supported images. Metadata can still help when text extraction fails. Add a `.filelyignore` file to a directory to exclude exact child names, one per line.
- **Standard search.** [FileRanker](Sources/FilelyCore/FileRanker.swift) uses wording, metadata, requested formats and optional Apple sentence embeddings. Filely uses this path for the demo and when the ML worker is starting, unavailable or fails.
- **Pretrained search.** Once the worker indexes a folder snapshot, Filely [precomputes word matches](Sources/FilelyCore/PreparedFileRanker.swift) in the background. It skips the Apple embedding step on this path. The [worker](scripts/pretrained_search.py) combines the resulting shortlist with BM25 keyword search and BGE embeddings. MiniLM compares the draft with candidate passages.
- **Attachment clues.** [Local rules](scripts/attachment_intent.py) focus search on sentences describing the attachment and use the subject when available. They can reserve candidates and promote likely matches based on the requested document type, such as an invoice, or a recent edit with matching words. Scores express relative order only.
- **Storage.** Filely processes drafts, extracted passages and file modification timestamps in memory. Folder bookmarks and preferences persist. The optional runtime lives under `~/Library/Application Support/Filely/PretrainedSearch` and caches document vectors in `~/Library/Caches/Filely/PretrainedSearch`. Treat those vectors as private. Pausing suggestions leaves folder monitoring active.
- **Local trial.** The app counts up to 20 observed attachments in supported drafts. It records an event ID, selection source, timings and whether pretrained results appeared in `~/Library/Application Support/Filely/attachment-trial-v1.json`. The entries omit names, file paths, recipients and draft text. A canceled picker does not count.

## Build on Filely

[FilelyCore](Sources/FilelyCore) is a Swift Package Manager library product. A macOS caller can index a user-selected directory and rank the resulting files without running Chrome or granting Accessibility access.

```swift
import Foundation
import FilelyCore

func suggestions(in folder: URL, for draft: String) async -> [FileSuggestion] {
    let index = await FolderIndexer().index(folder: folder)
    let context = CapturedContext(text: draft, source: "Sample")
    return FileRanker().rank(files: index.files, context: context, limit: 3)
}
```

Run `./scripts/test.sh` for Swift and picker policy checks. The [contributor guide](CONTRIBUTING.md) covers Python tests, reproducing a ranking problem, and reporting issues with fictional data.

[MIT license](LICENSE). Model weights are downloaded separately under their [upstream terms](filer-ml/README.md#models).

# Filely

**Find an attachment from the email you just wrote.** Filely is a macOS menu bar app that suggests up to three local files beside Chrome’s Gmail attachment picker. Preview a match, choose a different file, or use the normal picker. Filely never presses Send.

The current prototype supports Gmail in Chrome. The reusable [FilelyCore](Sources/FilelyCore) Swift library and [retrieval lab](filer-ml) also work independently of the Gmail integration.

## Try it without opening Gmail

With macOS 26 or later and Xcode with Swift 6, run these commands from the repository root.

```sh
./scripts/build.sh
open build/Filely.app
```

Click **See it in action** and then **Show file suggestions**. The demo generates five fictional PDFs, including two versions of a résumé. It uses the native ranker and needs no folder access, Accessibility permission, Python environment, or API key. The build script signs a development app locally.

### Try the ML worker

You can run the same Python search worker the app uses against 14 fictional documents. For this demo you only need [uv](https://docs.astral.sh/uv/), Python 3.12 and an initial dependency and model download.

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

1. For optional pretrained ranking, finish the ML setup above, then run `python3 scripts/setup-pretrained-search.py --lab ./filer-ml` from the **repository root**. This creates a separate local runtime, checks the model files and tries a fictional query. Restart Filely after setup.
2. Add a folder in Filely. Start with disposable sample documents. The app refreshes the index when files change.
3. Click **Enable** and allow Filely under **System Settings → Privacy & Security → Accessibility**. This lets Filely identify a supported draft and operate the native picker after you choose a suggestion.
4. Write a Gmail draft in Chrome describing an attachment. Click the paperclip. Check the panel footer to see whether **Pretrained search** or **Standard search** supplied the suggestions.
5. Preview the file before clicking **Attach selected file**. Chrome and Gmail handle the upload. Check the draft for the attachment before sending.

The native ranker remains available while the ML worker is starting or unavailable. English picker controls are expected. If Filely cannot identify the active draft, it withholds suggestions. See [integration behavior and manual checks](README_INTEGRATION.md) for context handling, picker validation and limitations.

## What happens on your Mac

- **Indexing.** Filely scans up to 3,000 files per selected folder. It reads bounded excerpts from text files, PDFs, Office Open XML documents and Jupyter notebooks, and uses local text recognition for supported images. Metadata can still help when text extraction fails. Add a `.filelyignore` file to a directory to exclude exact child names, one per line.
- **Ranking.** [FilelyCore](Sources/FilelyCore/FileRanker.swift) uses words, document metadata and format intent. The [optional worker](scripts/pretrained_search.py) combines BM25 keyword search and BGE embeddings. It includes up to ten native matches in a pool of at most 30 files, then uses MiniLM to compare the draft with up to two passages per file. A score only orders the results. Even an unrelated file can appear.
- **Storage.** Matching runs locally. Draft text and extracted passages are processed in memory. Folder bookmarks and preferences persist. The optional runtime lives under `~/Library/Application Support/Filely/PretrainedSearch` and caches document vectors in `~/Library/Caches/Filely/PretrainedSearch`. Treat those vectors as private. Pausing suggestions leaves folder monitoring active.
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

# Filely attachment challenge

Run `python3 build_challenge.py` with Python 3.10 or later to recreate both JSON files. The script uses the standard library and overwrites the two generated files alongside it.

The challenge contains **40 fictional email requests and 160 fictional files**. Each request has one intended attachment and three deliberately similar alternatives in the same folder. Examples include a paid hotel receipt versus a booking confirmation, a student quiz versus its answer key, and matching versions of a presentation in different formats. An AI assistant authored these cases before seeing any rankings. They contain no personal mail or files.

Index the **entire corpus** once for each method. Use only the `query` string as the request. Queries do not include exact filenames. Do not supply folder filters, timestamps or candidate lists from the labels. Filenames include extensions. The `text` field is a short synthetic excerpt or image description supplied directly to the ranker. Document IDs derive from filenames and the corpus is ordered by ID. Keep the case IDs and target IDs out of the search inputs.

Count each request once. Report the number out of 40 where the exact `target` ID ranks first and the number where it appears anywhere in the first three distinct file IDs. Missing results count as misses. If evaluating a shortlist, report its coverage separately.

This is an offline test of ranking with supplied text. All requests have an answer. It does not measure text extraction, image recognition, Gmail integration, abstention, user behavior or performance on a typical personal library. Keep results on these examples separate from tests with real data. If tuning on these cases, describe subsequent runs as development results.

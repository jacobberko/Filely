"""Four inspectable retrieval stages; model weights stay frozen.

The labels never enter this module. It receives only a corpus and a query.
BM25 finds words, the bi-encoder finds semantic neighbours, RRF combines their
rankings, and the cross-encoder reads each shortlisted query/document pair.
"""

from __future__ import annotations

from collections import Counter
from dataclasses import dataclass
import hashlib
import json
import math
from pathlib import Path
import re
import time
import unicodedata
from typing import Any


EMBEDDING_QUERY_PREFIX = "Represent this sentence for searching relevant passages: "
CHUNK_WORDS = 180
CHUNK_OVERLAP = 30
RRF_CONSTANT = 60
REPRESENTATION_VERSION = 1


def tokenize(text: str) -> list[str]:
    """Keep identifiers and negation: HW3 -> hw, 3; 'not' stays present.

    Preserving 'not' is not the same as understanding its scope. BM25 remains a
    bag-of-words baseline and is deliberately not given case-specific rules.
    """
    normalized = unicodedata.normalize("NFKD", text.casefold())
    normalized = "".join(c for c in normalized if not unicodedata.combining(c))
    return re.findall(r"[^\W\d_]+|\d+", normalized, flags=re.UNICODE)


@dataclass(frozen=True)
class Chunk:
    id: str
    file_id: str
    text: str


def chunk_documents(
    docs: list[dict[str, Any]],
    *,
    words: int = CHUNK_WORDS,
    overlap: int = CHUNK_OVERLAP,
    max_chunks_per_file: int = 8,
) -> list[Chunk]:
    """Bounded, deterministic file representations, including metadata-only files.

    Metadata is repeated in each chunk so a passage is not detached from its
    filename and format. We retain the first N overlapping word windows; this
    explicit cap is recorded in run metadata. Tokenizers may further truncate.
    """
    if words < 1 or not 0 <= overlap < words or max_chunks_per_file < 1:
        raise ValueError("Invalid chunk window, overlap, or per-file chunk limit")
    seen: set[str] = set()
    chunks: list[Chunk] = []
    for doc in docs:
        file_id = str(doc["id"])
        if file_id in seen:
            raise ValueError(f"Duplicate corpus id: {file_id}")
        seen.add(file_id)
        name = str(doc.get("name", ""))[:240]
        extension = str(doc.get("extension", "")).lstrip(".")[:32]
        folder = str(doc.get("folder", ""))[:160]
        metadata = f"Filename: {name}\nFormat: {extension}\nFolder: {folder}"
        content_words = str(doc.get("text", "")).split()
        # Even a ZIP or screenshot with no extracted text has a filename.
        starts = range(0, max(1, len(content_words)), words - overlap)
        for ordinal, start in enumerate(starts):
            if ordinal >= max_chunks_per_file:
                break
            body = " ".join(content_words[start : start + words])
            chunks.append(Chunk(f"{file_id}#chunk-{ordinal}", file_id, f"{metadata}\nText: {body}"))
            if start + words >= len(content_words):
                break
    return chunks


class BM25:
    """Small BM25 implementation with fixed k1=1.2 and b=0.75.

    Each file is a single lexical document. Its filename is repeated three
    times to make exact names useful, followed by format, folder, and extracted
    text. This is an explicit fixed baseline choice, not learned weighting.
    """

    def __init__(self, docs: list[dict[str, Any]], k1: float = 1.2, b: float = 0.75):
        self.ids = [str(doc["id"]) for doc in docs]
        self.k1, self.b = k1, b
        self.frequencies: list[Counter[str]] = []
        self.document_frequency: Counter[str] = Counter()
        self.lengths: list[int] = []
        for doc in docs:
            fields = [str(doc.get("name", ""))] * 3
            fields += [str(doc.get(key, "")) for key in ("extension", "folder", "text")]
            terms = tokenize(" ".join(fields))
            frequencies = Counter(terms)
            self.frequencies.append(frequencies)
            self.document_frequency.update(frequencies.keys())
            self.lengths.append(len(terms))
        self.average_length = sum(self.lengths) / max(1, len(self.lengths)) or 1.0

    def rank(self, query: str, k: int | None = None) -> list[dict[str, Any]]:
        if k is not None and k < 1:
            raise ValueError("k must be positive")
        query_terms = set(tokenize(query))
        n = len(self.ids)
        scores = []
        for file_id, frequencies, length in zip(self.ids, self.frequencies, self.lengths):
            score = 0.0
            for term in query_terms:
                frequency = frequencies.get(term, 0)
                if not frequency:
                    continue
                df = self.document_frequency[term]
                idf = math.log(1 + (n - df + 0.5) / (df + 0.5))
                normalization = frequency + self.k1 * (1 - self.b + self.b * length / self.average_length)
                score += idf * frequency * (self.k1 + 1) / normalization
            if score > 0:
                scores.append({"id": file_id, "score": score, "evidence_chunk_ids": []})
        scores.sort(key=lambda result: (-result["score"], result["id"]))
        return scores if k is None else scores[:k]


def reciprocal_rank_fusion(
    rankings: list[list[dict[str, Any]]], k: int = 30, constant: int = RRF_CONSTANT
) -> list[dict[str, Any]]:
    """Combine ranks rather than adding incompatible BM25 and cosine scores."""
    if k < 1 or constant < 1:
        raise ValueError("k and RRF constant must be positive")
    totals: dict[str, float] = {}
    evidence: dict[str, list[str]] = {}
    for ranking in rankings:
        seen: set[str] = set()
        for position, result in enumerate(ranking, start=1):
            file_id = str(result["id"])
            if file_id in seen:
                raise ValueError("RRF input contains a duplicate file")
            seen.add(file_id)
            totals[file_id] = totals.get(file_id, 0.0) + 1 / (constant + position)
            evidence.setdefault(file_id, [])
            for chunk_id in result.get("evidence_chunk_ids", []):
                if chunk_id not in evidence[file_id]:
                    evidence[file_id].append(chunk_id)
    ordered = sorted(totals, key=lambda file_id: (-totals[file_id], file_id))[:k]
    return [{"id": file_id, "score": totals[file_id], "evidence_chunk_ids": evidence[file_id]} for file_id in ordered]


def _digest(value: Any) -> str:
    encoded = json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode()
    return hashlib.sha256(encoded).hexdigest()


class RetrievalBaseline:
    """Frozen local models with cached corpus vectors and explicit stage timings.

    model_paths must come from scripts/download_models.py. Inference only opens
    those local model snapshots; it cannot fetch models or send document text.
    """

    def __init__(
        self,
        docs: list[dict[str, Any]],
        cache_dir: Path,
        model_paths: dict[str, dict[str, str]],
        device: str = "cpu",
        batch_size: int = 16,
        max_chunks_per_file: int = 8,
    ):
        if not docs or batch_size < 1:
            raise ValueError("Nonempty corpus and positive batch size required")
        self.docs = docs
        self.cache_dir = Path(cache_dir)
        self.model_paths = model_paths
        self.device = device
        self.batch_size = batch_size
        self.max_chunks_per_file = max_chunks_per_file
        self.chunks = chunk_documents(docs, max_chunks_per_file=max_chunks_per_file)
        self.indices_by_file: dict[str, list[int]] = {}
        for index, chunk in enumerate(self.chunks):
            self.indices_by_file.setdefault(chunk.file_id, []).append(index)
        self.lexical = BM25(docs)
        self.built = False

    def build(self) -> dict[str, Any]:
        import numpy as np
        import torch
        from sentence_transformers import CrossEncoder, SentenceTransformer

        start = time.perf_counter()
        torch.manual_seed(0)
        specs = self.model_paths
        for key in ("embedding", "reranker"):
            if not specs[key].get("revision") or not Path(specs[key]["path"]).is_dir():
                raise ValueError(f"Missing pinned local {key} model; run download_models.py first")
        self.encoder = SentenceTransformer(
            specs["embedding"]["path"], device=self.device,
            local_files_only=True, trust_remote_code=False,
        )
        self.cross_encoder = CrossEncoder(
            specs["reranker"]["path"], device=self.device, max_length=512,
            local_files_only=True, trust_remote_code=False,
            activation_fn=torch.nn.Identity(),
        )
        # Keep inputs bounded without changing the pretrained model weights.
        self.encoder.max_seq_length = 512
        self.encoder.eval()
        self.cross_encoder.model.eval()
        model_load_ms = (time.perf_counter() - start) * 1000
        token_lengths = self.encoder.tokenizer(
            [chunk.text for chunk in self.chunks], padding=False,
            truncation=False, return_length=True,
        )["length"]
        configuration = {
            "representation_version": REPRESENTATION_VERSION,
            "embedding_model": specs["embedding"].get("repo_id", "BAAI/bge-small-en-v1.5"),
            "embedding_revision": specs["embedding"]["revision"],
            "chunk_words": CHUNK_WORDS,
            "chunk_overlap": CHUNK_OVERLAP,
            "max_chunks_per_file": self.max_chunks_per_file,
            "maximum_embedding_tokens": self.encoder.max_seq_length,
            "normalize_embeddings": True,
            "chunk_texts_and_ids": [(chunk.id, chunk.file_id, chunk.text) for chunk in self.chunks],
        }
        cache_key = _digest(configuration)
        self.cache_dir.mkdir(parents=True, exist_ok=True)
        vector_path = self.cache_dir / f"{cache_key}.npy"
        started_embedding = time.perf_counter()
        cache_hit = vector_path.exists()
        if cache_hit:
            vectors = np.load(vector_path, allow_pickle=False)
            if vectors.ndim != 2 or vectors.shape != (len(self.chunks), self.encoder.get_sentence_embedding_dimension()) or not np.isfinite(vectors).all():
                raise ValueError("Invalid embedding cache; remove this cache file and rebuild")
            if not np.allclose(np.linalg.norm(vectors, axis=1), 1.0, atol=1e-4):
                raise ValueError("Embedding cache is not normalized; remove this cache file and rebuild")
        else:
            vectors = self.encoder.encode(
                [chunk.text for chunk in self.chunks], batch_size=self.batch_size,
                normalize_embeddings=True, convert_to_numpy=True, show_progress_bar=True,
            ).astype(np.float32)
            temporary = vector_path.with_suffix(".tmp.npy")
            np.save(temporary, vectors, allow_pickle=False)
            temporary.replace(vector_path)
        self.vectors = vectors
        self.metadata = {
            "device": self.device,
            "model_load_ms": model_load_ms,
            "embedding_build_or_load_ms": (time.perf_counter() - started_embedding) * 1000,
            "embedding_cache_hit": cache_hit,
            "embedding_cache_key": cache_key,
            "file_count": len(self.docs), "chunk_count": len(self.chunks),
            "files_clipped_by_chunk_cap": sum(
                len(str(doc.get("text", "")).split()) > CHUNK_WORDS + (self.max_chunks_per_file - 1) * (CHUNK_WORDS - CHUNK_OVERLAP)
                for doc in self.docs
            ),
            "chunks_truncated_by_embedding_token_limit": sum(length > 512 for length in token_lengths),
            "vector_dimensions": int(vectors.shape[1]),
            "chunk_policy": {"words":CHUNK_WORDS,"overlap":CHUNK_OVERLAP,"maximum_per_file":self.max_chunks_per_file,"selection":"first windows"},
            "embedding_maximum_tokens": 512,
            "reranker_maximum_pair_tokens": 512,
            "reranker_passages_per_file": 2,
            "reranker_score_type": "raw logit; not calibrated probability",
            "aggregation": "maximum chunk cosine for dense retrieval; maximum chunk logit for reranking",
            "lexical_policy": {"algorithm":"BM25","k1":1.2,"b":0.75,"filename_repetitions":3,"stopwords_removed":False},
            "rrf_constant": RRF_CONSTANT,
            "model_specs": specs,
            "trained_in_this_run": False,
        }
        self.built = True
        return self.metadata

    def rank(self, query: str, k: int = 30) -> dict[str, Any]:
        import numpy as np

        if not self.built:
            raise RuntimeError("Call build() before rank()")
        if k < 1 or not query.strip():
            raise ValueError("Positive k and nonempty query required")
        timings: dict[str, float] = {}
        start = time.perf_counter()
        lexical = self.lexical.rank(query, k=k)
        timings["bm25"] = (time.perf_counter() - start) * 1000

        start = time.perf_counter()
        query_vector = self.encoder.encode(
            EMBEDDING_QUERY_PREFIX + query, normalize_embeddings=True,
            convert_to_numpy=True, show_progress_bar=False,
        )
        chunk_scores = self.vectors @ query_vector
        file_scores = []
        selected_chunks: dict[str, list[int]] = {}
        for file_id, indices in self.indices_by_file.items():
            ordered = sorted(indices, key=lambda index: (-float(chunk_scores[index]), self.chunks[index].id))
            selected_chunks[file_id] = ordered[:2]
            best = ordered[0]
            file_scores.append({"id":file_id,"score":float(chunk_scores[best]),"evidence_chunk_ids":[self.chunks[best].id]})
        file_scores.sort(key=lambda result: (-result["score"], result["id"]))
        dense = file_scores[:k]
        timings["dense"] = (time.perf_counter() - start) * 1000

        start = time.perf_counter()
        hybrid = reciprocal_rank_fusion([lexical, dense], k=k)
        timings["fusion"] = (time.perf_counter() - start) * 1000

        start = time.perf_counter()
        pairs = []
        pair_chunks = []
        for candidate in hybrid:
            for index in selected_chunks[candidate["id"]]:
                pairs.append((query, self.chunks[index].text))
                pair_chunks.append(index)
        pair_lengths = self.cross_encoder.tokenizer(
            [pair[0] for pair in pairs], [pair[1] for pair in pairs],
            padding=False, truncation=False, return_length=True,
        )["length"]
        logits = np.asarray(self.cross_encoder.predict(
            pairs, batch_size=self.batch_size, show_progress_bar=False,
            convert_to_numpy=True,
        )).reshape(-1)
        if len(logits) != len(pair_chunks) or not np.isfinite(logits).all():
            raise ValueError("Reranker returned invalid scores")
        reranked: dict[str, dict[str, Any]] = {}
        for index, logit in zip(pair_chunks, logits):
            chunk = self.chunks[index]
            existing = reranked.get(chunk.file_id)
            if existing is None or float(logit) > existing["score"]:
                reranked[chunk.file_id] = {"id":chunk.file_id,"score":float(logit),"evidence_chunk_ids":[chunk.id]}
        rerank = sorted(reranked.values(), key=lambda result: (-result["score"], result["id"]))
        timings["rerank"] = (time.perf_counter() - start) * 1000
        timings["total"] = sum(timings.values())
        query_tokens = len(self.encoder.tokenizer(EMBEDDING_QUERY_PREFIX + query, truncation=False)["input_ids"])
        return {
            "bm25":lexical,"dense":dense,"hybrid":hybrid,"rerank":rerank,"timing_ms":timings,
            "input_limits": {
                "embedding_query_tokens_before_truncation":query_tokens,
                "embedding_query_truncated":query_tokens > 512,
                "reranker_pair_count":len(pairs),
                "reranker_pairs_truncated":sum(length > 512 for length in pair_lengths),
            },
        }


# Descriptive alias for callers that name their other indexes explicitly.
BM25Index = BM25

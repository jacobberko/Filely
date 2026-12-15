import pytest

from filer_eval.retrieval import BM25Index, chunk_documents, reciprocal_rank_fusion, tokenize


def test_assignment_numbers_and_negation_survive_preprocessing():
    assert "3" in tokenize("CS400HW3, not the solutions")
    assert "not" in tokenize("CS400HW3, not the solutions")
    docs = [{"id":"hw2", "name":"HW2.pdf", "text":"assignment questions"},
            {"id":"hw3", "name":"HW3.pdf", "text":"assignment questions"}]
    assert BM25Index(docs).rank("HW3 questions")[0]["id"] == "hw3"


def test_metadata_only_files_are_not_lost_and_chunks_keep_identity():
    docs = [{"id":"zip", "name":"updated.zip", "extension":"zip", "text":""},
            {"id":"pdf", "name":"long.pdf", "text":" ".join(str(i) for i in range(1000))}]
    chunks = chunk_documents(docs, words=10, overlap=2, max_chunks_per_file=3)
    assert len(chunks) == 4
    assert chunks[0].file_id == "zip"
    assert "updated.zip" in chunks[0].text
    assert len({c.id for c in chunks}) == len(chunks)


def test_fusion_does_not_add_incompatible_raw_scores():
    words = [{"id":"a","score":1e9}, {"id":"b","score":100}]
    meaning = [{"id":"b","score":.8}, {"id":"a","score":.1}]
    original = reciprocal_rank_fusion([words,meaning])
    scaled = reciprocal_rank_fusion([[{**r,"score":r["score"] / 1e15} for r in words],meaning])
    assert original == scaled
    assert len(original) == 2
    with pytest.raises(ValueError, match="duplicate"):
        reciprocal_rank_fusion([[words[0],words[0]]])

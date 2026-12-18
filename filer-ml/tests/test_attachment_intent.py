"""Offline checks for the same attachment intent policy the worker imports."""
from pathlib import Path
import runpy

import pytest


SCRIPT = Path(__file__).resolve().parents[2] / "scripts" / "attachment_intent.py"
AttachmentIndex = runpy.run_path(str(SCRIPT))["AttachmentIndex"]
NOW = 1_800_000_000


def document(fid, name, age=None):
    doc = {"id": fid, "name": name, "extension": name.rsplit(".", 1)[1],
           "folder": "Documents", "text": ""}
    if age is not None:
        doc["modified_at"] = NOW - age
    return doc


@pytest.mark.parametrize("role", [
    "resume", "transcript", "offer letter", "invoice", "receipt", "cover letter",
])
def test_attachment_sentence_keeps_subject_and_ignores_unrelated_body_text(role):
    other = "invoice" if role == "resume" else "resume"
    index = AttachmentIndex([document("a", f"Riley {other}.pdf"),
                             document("b", f"Riley {role}.pdf")])
    text = (f"Subject: Re: Fwd: Studio review\nThanks for reviewing my {other} last week. "
            f"I've attached my {role}. See you tomorrow!")
    plan = index.plan(text, {"a", "b"}, NOW)
    assert role in plan.query.lower()
    assert plan.query.startswith("Studio review")
    assert other not in plan.query.lower()
    assert plan.reserves == ["b"]
    assert plan.order(["a", "b"]) == ["b", "a"]


def test_negated_role_and_templates_are_not_promoted_as_requested_files():
    index = AttachmentIndex([document("invoice", "Invoice.pdf"),
                             document("guide", "Receipt template.docx"),
                             document("payment", "Receipt.pdf")])
    plan = index.plan("I'm attaching the receipt, not the invoice.",
                      {"invoice", "guide", "payment"}, NOW)
    assert plan.reserves == ["payment"]
    assert plan.order(["guide", "invoice", "payment"])[0] == "payment"


def test_accented_resume_and_cv_are_equivalent():
    index = AttachmentIndex([document("cv", "Studio_CV.pdf")])
    assert index.plan("Here’s my résumé.", {"cv"}, NOW).reserves == ["cv"]


def test_subject_supplies_a_missing_role_but_loses_to_an_explicit_attachment():
    index = AttachmentIndex([document("a", "Invoice.pdf"), document("b", "Resume.pdf")])
    subject = "Subject: Re: invoice review\n"
    fallback = index.plan(subject + "Here's the file.", {"a", "b"}, NOW)
    assert fallback.order(["b", "a"]) == ["a", "b"]
    explicit = index.plan(subject + "I've attached my resume.", {"a", "b"}, NOW)
    assert explicit.order(["a", "b"]) == ["b", "a"]


def test_eligibility_precedes_role_and_recency():
    index = AttachmentIndex([document("a", "Studio invoice.pdf", 10),
                             document("b", "Studio invoice.docx")])
    plan = index.plan("I've attached the invoice.", {"b"}, NOW)
    assert plan.reserves == ["b"]
    assert not index.plan("I've attached the invoice.", set(), NOW).reserves


def test_generic_attachment_only_uses_eligible_files_modified_in_the_last_hour():
    index = AttachmentIndex([document("unknown", "A.pdf"),
                             document("future", "B.pdf", -60),
                             document("old", "C.pdf", 3601),
                             document("recent", "D.pdf", 300),
                             document("excluded", "E.pdf", 1)])
    query = "I've attached the file."
    eligible = {"unknown", "future", "old", "recent"}
    assert index.plan(query, eligible, NOW).reserves == ["recent"]
    assert not index.plan(query, eligible, None).reserves
    assert not index.plan("", eligible, NOW).reserves


def test_recent_file_needs_matching_terms_to_change_the_ranking():
    index = AttachmentIndex([document("a", "Meadow notes.pdf", 60),
                             document("b", "Notes.pdf")])
    docs = {"a", "b"}
    plan = index.plan("I've attached the notes for Meadow.", docs, NOW)
    assert plan.order(["b", "a"]) == ["a", "b"]
    unrelated = index.plan("I've attached the diagram for Riverside.", docs, NOW)
    assert unrelated.order(["b", "a"]) == ["b", "a"]


def test_order_never_injects_a_reserved_file_missing_from_the_reranked_pool():
    index = AttachmentIndex([document("a", "Invoice.pdf")] +
                            [document(fid, f"{fid}.pdf") for fid in "bcde"])
    plan = index.plan("I've attached the invoice.", set("abcde"), NOW)
    assert plan.reserves == ["a"]
    assert plan.order([]) == []
    assert plan.order(["b", "c", "d", "e"]) == ["b", "c", "d"]
    assert plan.order(["b", "c", "d", "a"]) == ["a", "b", "c"]
    assert plan.order(["a", "b", "c", "d"]) == ["a", "b", "c"]
    assert plan.order(["b", "a", "a", "b", "c"]) == ["a", "b", "c"]


def test_cross_format_tie_keeps_learned_order_when_format_filter_is_absent():
    index = AttachmentIndex([document("a", "Alex Resume.pdf"),
                             document("b", "Alex Resume.docx")])
    plan = index.plan("Please attach the Word version of my resume.", {"a", "b"}, NOW)
    assert plan.order(["b", "a"]) == ["b", "a"]

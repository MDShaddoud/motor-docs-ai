"""Unit tests for the parsing step. Run on your machine: pip install pytest && pytest -q
They live outside the image on purpose (.dockerignore excludes tests/)."""
import json

from app.extract import _parse


def wrap(text):
    return {"candidates": [{"content": {"parts": [{"text": text}]}}]}


def test_valid_output():
    docs = _parse(wrap(json.dumps({"documents": [{"doc_type": "Mulkiya", "confidence": 0.9}]})))
    assert docs[0]["doc_type"] == "Mulkiya"


def test_broken_json_returns_empty_list():
    assert _parse(wrap("not json at all")) == []


def test_missing_candidates_returns_empty_list():
    assert _parse({}) == []

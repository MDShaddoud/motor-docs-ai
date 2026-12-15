"""API tests. Gemini is replaced by a fake, so tests are fast, free and always give the same result."""
from urllib import response

import pytest
from fastapi.testclient import TestClient

import app.main as main

KEY = "test-key"


@pytest.fixture
def client(monkeypatch):
    monkeypatch.setenv("API_KEY", KEY)                      # the server's key for this test

    async def fake_extract(data, mime):                     # pretend Gemini answered
        return {"model": "fake", "documents": [
            {"doc_type": "Mulkiya", "expiry_date": "2027-03-01", "confidence": 0.9, "readable": True},
            {"doc_type": "Emirates ID", "expiry_date": "31/12/2027", "confidence": 5},  # bad on purpose
        ]}

    monkeypatch.setattr(main, "extract_documents", fake_extract)
    return TestClient(main.app)


def sample_png():
    return {"file": ("sample.png", b"fake-image-bytes", "image/png")}


def test_health_is_public(client):
    assert client.get("/health").status_code == 200


def test_extract_without_key_is_401(client):
    assert client.post("/extract", files=sample_png()).status_code == 401


def test_extract_with_wrong_key_is_401(client):
    r = client.post("/extract", files=sample_png(), headers={"X-API-Key": "wrong123"})
    assert r.status_code == 401


def test_wrong_file_type_is_415(client):
    files = {"file": ("note.txt", b"hello", "text/plain")}
    assert client.post("/extract", files=files, headers={"X-API-Key": KEY}).status_code == 415


def test_empty_file_is_400(client):
    files = {"file": ("empty.png", b"", "image/png")}
    assert client.post("/extract", files=files, headers={"X-API-Key": KEY}).status_code == 400


def test_good_documents_kept_bad_ones_rejected(client):
    r = client.post("/extract", files=sample_png(), headers={"X-API-Key": KEY})
    assert r.status_code == 200
    body = r.json()
    assert len(body["documents"]) == 1                      # only the valid Mulkiya survives
    assert body["documents"][0]["doc_type"] == "Mulkiya"
    assert body["rejected"] == 1                            # the broken Emirates ID was counted


# --- File-type detection (Telegram sends everything as application/octet-stream) ---

JPEG = b"\xff\xd8\xff\xe0" + b"rest-of-a-jpeg"
PDF = b"%PDF-1.7\n" + b"rest-of-a-pdf"


def test_octet_stream_jpeg_is_detected(client):
    files = {"file": ("photo", JPEG, "application/octet-stream")}
    r = client.post("/extract", files=files, headers={"X-API-Key": KEY})
    assert r.status_code == 200
    assert r.json()["file_mime"] == "image/jpeg"


def test_octet_stream_pdf_is_detected(client):
    files = {"file": ("doc", PDF, "application/octet-stream")}
    r = client.post("/extract", files=files, headers={"X-API-Key": KEY})
    assert r.status_code == 200
    assert r.json()["file_mime"] == "application/pdf"


def test_octet_stream_unknown_content_is_415(client):
    files = {"file": ("mystery", b"not-an-image-or-pdf", "application/octet-stream")}
    assert client.post("/extract", files=files, headers={"X-API-Key": KEY}).status_code == 415


def test_wrong_label_real_content_wins(client):
    files = {"file": ("photo.png", JPEG, "image/png")}      # labelled PNG, actually JPEG
    r = client.post("/extract", files=files, headers={"X-API-Key": KEY})
    assert r.json()["file_mime"] == "image/jpeg"

import io

from PIL import Image, ImageDraw, ImageFilter

import app.main as main


def make_png(blurred: bool) -> bytes:
    img = Image.new("RGB", (1000, 630), "white")
    draw = ImageDraw.Draw(img)
    for x in range(40, 1000, 40):
        draw.line(([x, 0], [x, 630]), fill="black", width=3)
    if blurred:
        img = img.filter(ImageFilter.GaussianBlur(5))
    buf = io.BytesIO()
    img.save(buf, "PNG")
    return buf.getvalue()


def test_unclear_image_rejected_before_ai(monkeypatch):
    monkeypatch.setenv("API_KEY", "test-key")

    async def ai_must_not_return(data, mime):
        raise AssertionError("AI should  be called for a unclear image")

    monkeypatch.setattr(main, "extract_documents", ai_must_not_return)

    client = TestClient(main.app)
    response = client.post(
        "/extract",
        headers={"X-API-Key": "test-key"},
        files={"file": ("blurry.png", make_png(blurred=True), "image/png")},
    )

    assert response.status_code == 422


def test_clear_image_passes_gate(monkeypatch):
    monkeypatch.setenv("API_KEY", "test-key")


    async def fake_ai(data, mime):
        return {"documents": [], "model": "fake_model"}

    monkeypatch.setattr(main, "extract_documents", fake_ai)

    client = TestClient(main.app)
    response = client.post(
        "/extract",
        headers={"X-API-Key": "test-key"},
        files={"file": ("sharp.png", make_png(blurred=False), "image/png")},

    )
    assert response.status_code == 200



from app.main import to_iso_date


def test_dates_normalised_to_iso():
    assert to_iso_date("14/05/2024") == "2024-05-14"
    assert to_iso_date("14-05-2024") == "2024-05-14"
    assert to_iso_date("2024-05-14") == "2024-05-14"
    assert to_iso_date("next year") is None
    assert to_iso_date(None) is None
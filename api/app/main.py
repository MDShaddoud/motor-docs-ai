"""Motor Docs API — the Python service n8n will call instead of talking to Gemini directly.

Endpoints
  GET  /health   -> liveness check (used by Docker HEALTHCHECK)
  POST /extract  -> upload one photo or PDF, get back the documents the AI found
"""
import os
import secrets

from fastapi import Depends, FastAPI, Header, HTTPException, UploadFile
from pydantic import ValidationError
import io
from PIL import Image, ImageFilter, ImageOps, ImageStat
from datetime import datetime

from app.extract import ALLOWED_MIME, ExtractionError, extract_documents
from app.models import Document, ExtractResponse

MAX_BYTES = 10 * 1024 * 1024  # 10 MB

app = FastAPI(title="Motor Docs API", version="0.5.0")


def require_api_key(x_api_key: str | None = Header(default=None)):
    """Only callers that send the right X-API-Key header may use protected endpoints."""
    expected = os.getenv("API_KEY")
    if not expected:
        # Fail closed: if the server has no key configured, nobody gets in.
        raise HTTPException(status_code=500, detail="API_KEY is not configured on the server.")
    if not x_api_key or not secrets.compare_digest(x_api_key, expected):
        # 401 = Unauthorized: missing or wrong key
        raise HTTPException(status_code=401, detail="Invalid or missing API key.")


@app.get("/health")
def health():
    return {"status": "ok"}


def detect_mime(data: bytes) -> str | None:
    """Identify the file type from its first bytes ("magic bytes"), not from the label the caller sent.

    Telegram and some other clients label every download as application/octet-stream,
    so the label can't be trusted. The content can.
    """
    if data.startswith(b"\xff\xd8\xff"):
        return "image/jpeg"
    if data.startswith(b"\x89PNG\r\n\x1a\n"):
        return "image/png"
    if data.startswith(b"%PDF"):
        return "application/pdf"
    if data[:4] == b"RIFF" and data[8:12] == b"WEBP":
        return "image/webp"
    if data[4:8] == b"ftyp" and data[8:12] in (b"heic", b"heix", b"mif1", b"msf1"):
        return "image/heic"
    return None  # unknown signature


MIN_SHARPNESS = 600


def sharpness_score(data: bytes) -> float | None:
    try:
        img = Image.open(io.BytesIO(data)).convert("L")
    except Exception:
        return None

    width = 1000
    height = int(img.height * width / img.width)
    img = img.resize((width, height))
    img = ImageOps.autocontrast(img, cutoff=1)
    edges = img.filter(ImageFilter.FIND_EDGES)
    return ImageStat.Stat(edges).var[0]
DATE_FORMATS = ("%Y-%m-%d", "%d/%m/%Y", "%d-%m-%Y", "%d.%m.%Y")


def to_iso_date(value) -> str | None:
    if not value:
        return None
    text = str(value).strip()
    for fmt in DATE_FORMATS:
        try:
            return datetime.strptime(text, fmt).strftime("%Y-%m-%d")
        except ValueError:
            pass
    return None


@app.post("/extract", response_model=ExtractResponse, dependencies=[Depends(require_api_key)])
async def extract(file: UploadFile):
    data = await file.read()
    if not data:
        raise HTTPException(status_code=400, detail="Empty file.")
    if len(data) > MAX_BYTES:
        raise HTTPException(status_code=413, detail="File larger than 10 MB.")

    # Content wins over the label: use the sniffed type when we recognise it,
    # otherwise fall back to what the caller declared.
    declared = file.content_type or ""
    mime = detect_mime(data) or declared
    if mime not in ALLOWED_MIME:
        # 415 = Unsupported Media Type: the caller sent something we refuse to process
        raise HTTPException(status_code=415, detail=f"Unsupported file type '{declared}'. Send a photo or PDF.")

    if mime.startswith("image/"):
        score = sharpness_score(data)
        if score is not None and score < MIN_SHARPNESS:
            raise HTTPException(
                status_code=422,
                detail="Image too unclear to read safely. Please resend a clearer photo.",
            )
    try:
        result = await extract_documents(data, mime)

    except ExtractionError as e:
        # 502 = the upstream AI service failed, not our own code
        raise HTTPException(status_code=502, detail=f"Extraction failed: {e}")



    # Validate every document the AI returned. Bad ones are counted, not crashed on.
    docs, rejected = [], 0
    for raw in result["documents"]:
        raw["expiry_date"] = to_iso_date(raw.get("expiry_date"))
        try:
            docs.append(Document.model_validate(raw))
        except ValidationError:
            rejected += 1

    return ExtractResponse(file_mime=mime, model=result["model"], documents=docs, rejected=rejected)
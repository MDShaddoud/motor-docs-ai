"""Document extraction: send one file to Gemini, get back structured JSON.

This is the Python version of the n8n nodes
"HTTP Request (Gemini)" + "Parse AI output".
"""
import asyncio
import base64
import json
import os

import httpx

GEMINI_URL = "https://generativelanguage.googleapis.com/v1beta/models/{model}:generateContent"

# Tried in order. If the first is overloaded (503) or rate-limited (429), fall back.
MODELS = [m.strip() for m in os.getenv("GEMINI_MODELS", "gemini-flash-lite-latest,gemini-flash-latest").split(",") if m.strip()]

ALLOWED_MIME = ("image/jpeg", "image/png", "image/webp", "image/heic", "application/pdf")

PROMPT = (
    "You are a document reader for a UAE motor-insurance team. The file may contain one or more "
    "documents, possibly front and back sides. For EACH document found return one object. "
    'Return ONLY JSON in this shape: {"documents":[{"doc_type":"Mulkiya | Driving licence | Emirates ID | '
    'No-claims certificate | Showroom invoice | VCC | Sale agreement | Bank NOC | Vehicle photo | Unknown",'
    '"side":"front | back | single","name_on_doc":"string or null","expiry_date":"YYYY-MM-DD or null",'
    '"plate_number":"string or null","chassis_number":"string or null","confidence":0.0,"readable":true}]}. '
    "Rules: never guess a value you cannot read, use null and lower the confidence. If too blurry to read, "
    "set readable=false. Text may be Arabic, English or both. For name_on_doc: take the name from the printed "
    "Name field, in English letters, in normal order; ignore machine-readable lines with <<; if only Arabic is "
    "printed, transliterate it. If the image is not an insurance document and not a real photo of the "
    'customer\'s vehicle, return a single object with doc_type "Unknown", readable=false, confidence 0.'
)


class ExtractionError(Exception):
    """Raised when every model failed."""


def _parse(response_json: dict) -> list[dict]:
    """Pull the documents list out of Gemini's response. Bad output -> empty list, never a crash."""
    try:
        text = response_json["candidates"][0]["content"]["parts"][0]["text"]
        docs = json.loads(text).get("documents", [])
        return docs if isinstance(docs, list) else []
    except (KeyError, IndexError, TypeError, json.JSONDecodeError):
        return []


async def extract_documents(file_bytes: bytes, mime_type: str) -> dict:
    api_key = os.getenv("GEMINI_API_KEY")
    if not api_key:
        raise ExtractionError("GEMINI_API_KEY is not set")

    body = {
        "contents": [{"parts": [
            {"text": PROMPT},
            {"inline_data": {"mime_type": mime_type, "data": base64.b64encode(file_bytes).decode()}},
        ]}],
        "generationConfig": {"responseMimeType": "application/json", "temperature": 0},
    }
    headers = {"x-goog-api-key": api_key}

    last_error = None
    async with httpx.AsyncClient(timeout=60) as client:
        for model in MODELS:
            for attempt in range(3):                      # retry 0s, 3s, 6s on overload
                r = await client.post(GEMINI_URL.format(model=model), json=body, headers=headers)
                if r.status_code == 200:
                    return {"model": model, "documents": _parse(r.json())}
                last_error = f"{model}: HTTP {r.status_code}"
                if r.status_code not in (429, 503):
                    break                                 # real error: try next model, don't retry
                await asyncio.sleep(3 * (attempt + 1))
    raise ExtractionError(last_error or "no model available")

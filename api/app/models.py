"""Data shapes (Pydantic models) for the Motor Docs API.

Pydantic checks every field's type. We use it to validate what Gemini returns:
the AI is non-deterministic, so code (deterministic) checks its output before we trust it.
"""
from datetime import date

from pydantic import BaseModel, Field


class Document(BaseModel):
    doc_type: str = "Unknown"
    side: str | None = None
    name_on_doc: str | None = None
    expiry_date: date | None = None          # must be a real date like 2027-03-01, or null
    plate_number: str | None = None
    chassis_number: str | None = None
    confidence: float = Field(default=0.0, ge=0, le=1)   # must be between 0 and 1
    readable: bool = False


class ExtractResponse(BaseModel):
    file_mime: str
    model: str
    documents: list[Document]
    rejected: int = 0                        # how many AI results failed validation
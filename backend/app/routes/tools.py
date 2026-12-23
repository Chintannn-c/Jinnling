"""External tool endpoints: Tavily web search & Groq Whisper voice transcription."""

import logging
import os

import httpx
from fastapi import APIRouter, Depends, File, Form, HTTPException, Request, UploadFile
from pydantic import BaseModel, Field

from app.config import get_settings
from app.limiter import limiter
from app.routes.deps import get_current_user_id
from app.services.web_search_service import (
    WebSearchNotConfiguredError,
    search_web,
)

logger = logging.getLogger(__name__)
router = APIRouter(prefix="/api", tags=["tools"])

GROQ_TRANSCRIPTION_URL = "https://api.groq.com/openai/v1/audio/transcriptions"
MAX_AUDIO_BYTES = 10 * 1024 * 1024  # 10 MB
ALLOWED_AUDIO_EXTENSIONS = {".webm", ".wav", ".mp3", ".m4a", ".ogg", ".flac", ".mp4"}


class WebSearchRequest(BaseModel):
    query: str = Field(..., min_length=1, max_length=400)
    max_results: int = Field(5, ge=1, le=8)


@router.post("/web-search")
@limiter.limit("20/minute")
async def web_search_endpoint(
    request: Request,
    body: WebSearchRequest,
    current_user_id: str = Depends(get_current_user_id),
):
    """Search the web via Tavily and return normalized snippets + URLs for citations."""
    try:
        results = await search_web(body.query, max_results=body.max_results)
        return {"query": body.query.strip(), "results": results}
    except WebSearchNotConfiguredError as exc:
        raise HTTPException(status_code=503, detail=str(exc))
    except httpx.TimeoutException:
        raise HTTPException(status_code=504, detail="Web search timed out. Please try again.")
    except httpx.HTTPError as exc:
        logger.warning("Tavily web search error for user %s: %s", current_user_id, exc)
        raise HTTPException(status_code=502, detail="Web search provider returned an error.")


@router.post("/voice/transcribe")
@limiter.limit("15/minute")
async def transcribe_voice(
    request: Request,
    file: UploadFile = File(...),
    language: str | None = Form(None),
    current_user_id: str = Depends(get_current_user_id),
):
    """Transcribe uploaded audio using Groq Whisper (cross-platform web + Android STT)."""
    settings = get_settings()
    api_key = (settings.GROQ_API_KEY or "").strip()
    if not api_key:
        raise HTTPException(
            status_code=503,
            detail="Voice transcription is not configured on the server (missing GROQ_API_KEY).",
        )

    filename = os.path.basename(file.filename or "audio.webm")
    ext = os.path.splitext(filename)[1].lower()
    if ext not in ALLOWED_AUDIO_EXTENSIONS:
        raise HTTPException(
            status_code=400,
            detail=f"Unsupported audio format '{ext or 'unknown'}'. Use webm, wav, mp3, m4a, ogg, flac, or mp4.",
        )

    audio_bytes = await file.read(MAX_AUDIO_BYTES + 1)
    if not audio_bytes:
        raise HTTPException(status_code=400, detail="Audio file is empty.")
    if len(audio_bytes) > MAX_AUDIO_BYTES:
        raise HTTPException(status_code=413, detail="Audio file exceeds the 10 MB limit.")

    content_type = file.content_type or f"audio/{ext.lstrip('.')}"
    form_data = {
        "model": settings.GROQ_WHISPER_MODEL or "whisper-large-v3-turbo",
        "response_format": "verbose_json",
    }
    if language and language.strip():
        form_data["language"] = language.strip()[:10]

    try:
        async with httpx.AsyncClient(timeout=30.0) as client:
            response = await client.post(
                GROQ_TRANSCRIPTION_URL,
                headers={"Authorization": f"Bearer {api_key}"},
                data=form_data,
                files={"file": (filename, audio_bytes, content_type)},
            )
        if response.status_code >= 400:
            logger.warning(
                "Groq Whisper returned %s for user %s", response.status_code, current_user_id
            )
            raise HTTPException(
                status_code=502,
                detail="Voice transcription provider returned an error.",
            )
        payload = response.json()
        return {
            "text": str(payload.get("text") or "").strip(),
            "language": payload.get("language"),
            "duration": payload.get("duration"),
        }
    except HTTPException:
        raise
    except httpx.TimeoutException:
        raise HTTPException(status_code=504, detail="Voice transcription timed out.")
    except httpx.HTTPError as exc:
        logger.warning("Groq Whisper transport error for user %s: %s", current_user_id, exc)
        raise HTTPException(status_code=502, detail="Voice transcription failed.")

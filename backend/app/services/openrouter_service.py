from typing import AsyncGenerator

from app.config import get_settings
from app.services.openai_compat import (
    generate_openai_compat,
    sanitize_openai_messages as sanitize_messages,
    stream_openai_compat,
)

OPENROUTER_API_BASE = "https://openrouter.ai/api/v1/chat/completions"

__all__ = ["OPENROUTER_API_BASE", "sanitize_messages", "stream_generate", "generate"]


def _resolve_keys(settings, model: str | None, api_key: str | None) -> list[str]:
    override = (api_key or "").strip()
    if override:
        return [override]
    if model and model == getattr(settings, "OPENROUTER_MODEL_2", "") and settings.OPENROUTER_API_KEY_2.strip():
        return [settings.OPENROUTER_API_KEY_2.strip()]
    k1 = (
        getattr(settings, "openrouter_key_1", "")
        or getattr(settings, "OPENROUTER_API_KEY_1", "")
        or getattr(settings, "OPENROUTER_API_KEY", "")
        or ""
    ).strip()
    if model and model == settings.OPENROUTER_MODEL and k1:
        return [k1]
    return settings.openrouter_keys or [""]


async def stream_generate(
    messages: list[dict],
    model: str | None = None,
    temperature: float = None,
    max_tokens: int = None,
    api_key: str | None = None,
    meta_out: dict | None = None,
    raise_on_error: bool = False,
) -> AsyncGenerator[str, None]:
    settings = get_settings()
    keys = _resolve_keys(settings, model, api_key)
    last_exc: Exception | None = None
    for idx, key in enumerate(keys):
        emitted = False
        try:
            async for chunk in stream_openai_compat(
                provider="openrouter",
                display_name="OpenRouter",
                url=OPENROUTER_API_BASE,
                api_key=key,
                messages=messages,
                model=model or settings.OPENROUTER_MODEL or settings.OPENROUTER_MODEL_2,
                temperature=temperature,
                max_tokens=max_tokens,
                meta_out=meta_out,
                raise_on_error=raise_on_error or idx < len(keys) - 1,
            ):
                emitted = True
                yield chunk
            return
        except Exception as exc:
            last_exc = exc
            if emitted or idx == len(keys) - 1 or getattr(exc, "status_code", None) == 404:
                raise
    if last_exc is not None:
        raise last_exc


async def generate(
    messages: list[dict],
    model: str | None = None,
    api_key: str | None = None,
) -> str:
    settings = get_settings()
    keys = _resolve_keys(settings, model, api_key)
    last_res = ""
    for key in keys:
        last_res = await generate_openai_compat(
            provider="openrouter",
            display_name="OpenRouter",
            url=OPENROUTER_API_BASE,
            api_key=key,
            messages=messages,
            model=model or settings.OPENROUTER_MODEL or settings.OPENROUTER_MODEL_2,
        )
        if last_res and not last_res.lstrip().startswith("[Error:"):
            return last_res
    return last_res

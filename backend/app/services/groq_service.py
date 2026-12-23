from typing import AsyncGenerator

from app.config import get_settings
from app.services.openai_compat import (
    generate_openai_compat,
    sanitize_openai_messages as sanitize_messages,
    stream_openai_compat,
)

GROQ_API_BASE = "https://api.groq.com/openai/v1/chat/completions"

__all__ = ["GROQ_API_BASE", "sanitize_messages", "stream_generate", "generate"]


async def stream_generate(
    messages: list[dict],
    model: str = "qwen/qwen3.8-27b",
    temperature: float = None,
    max_tokens: int = None,
    api_key: str = None,
    meta_out: dict | None = None,
) -> AsyncGenerator[str, None]:
    settings = get_settings()
    async for chunk in stream_openai_compat(
        provider="groq",
        display_name="Groq",
        url=GROQ_API_BASE,
        api_key=api_key or settings.GROQ_API_KEY,
        messages=messages,
        model=model,
        temperature=temperature,
        max_tokens=max_tokens,
        meta_out=meta_out,
    ):
        yield chunk


async def generate(messages: list[dict], model: str = "qwen/qwen3.8-27b") -> str:
    settings = get_settings()
    return await generate_openai_compat(
        provider="groq",
        display_name="Groq",
        url=GROQ_API_BASE,
        api_key=settings.GROQ_API_KEY,
        messages=messages,
        model=model,
    )

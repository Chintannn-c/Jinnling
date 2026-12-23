from typing import AsyncGenerator

from app.config import get_settings
from app.services.openai_compat import (
    generate_openai_compat,
    sanitize_openai_messages as sanitize_messages,
    stream_openai_compat,
)

GITHUB_API_BASE = "https://models.inference.ai.azure.com/chat/completions"

__all__ = ["GITHUB_API_BASE", "sanitize_messages", "stream_generate", "generate"]


async def stream_generate(
    messages: list[dict],
    model: str = "gpt-4o-mini",
    temperature: float = None,
    max_tokens: int = None,
    api_key: str = None,
) -> AsyncGenerator[str, None]:
    settings = get_settings()
    async for chunk in stream_openai_compat(
        provider="github",
        display_name="GitHub",
        url=GITHUB_API_BASE,
        api_key=api_key or settings.GITHUB_API_KEY,
        messages=messages,
        model=model,
        temperature=temperature,
        max_tokens=max_tokens,
    ):
        yield chunk


async def generate(messages: list[dict], model: str = "gpt-4o-mini") -> str:
    settings = get_settings()
    return await generate_openai_compat(
        provider="github",
        display_name="GitHub",
        url=GITHUB_API_BASE,
        api_key=settings.GITHUB_API_KEY,
        messages=messages,
        model=model,
    )

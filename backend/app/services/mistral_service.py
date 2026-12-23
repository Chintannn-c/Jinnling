from typing import AsyncGenerator

from app.config import get_settings
from app.services.openai_compat import (
    generate_openai_compat,
    sanitize_openai_messages as sanitize_messages,
    stream_openai_compat,
)

MISTRAL_API_BASE = "https://api.mistral.ai/v1/chat/completions"

__all__ = ["MISTRAL_API_BASE", "sanitize_messages", "stream_generate", "generate"]


async def stream_generate(
    messages: list[dict],
    model: str = "mistral-large-latest",
    temperature: float = None,
    max_tokens: int = None,
    api_key: str = None,
) -> AsyncGenerator[str, None]:
    settings = get_settings()
    async for chunk in stream_openai_compat(
        provider="mistral",
        display_name="Mistral",
        url=MISTRAL_API_BASE,
        api_key=api_key or settings.MISTRAL_API_KEY,
        messages=messages,
        model=model,
        temperature=temperature,
        max_tokens=max_tokens,
    ):
        yield chunk


async def generate(messages: list[dict], model: str = "mistral-large-latest") -> str:
    settings = get_settings()
    return await generate_openai_compat(
        provider="mistral",
        display_name="Mistral",
        url=MISTRAL_API_BASE,
        api_key=settings.MISTRAL_API_KEY,
        messages=messages,
        model=model,
    )

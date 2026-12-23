import logging
from typing import AsyncGenerator

from app.config import get_settings
from app.services.openai_compat import generate_openai_compat, stream_openai_compat

logger = logging.getLogger(__name__)

OPENROUTER_URL = "https://openrouter.ai/api/v1/chat/completions"

# Currently available FREE models on OpenRouter
FREE_MODELS = [
    "meta-llama/llama-3.3-70b-instruct:free",
    "qwen/qwen-2.5-coder-32b:free",
    "openai/gpt-oss-120b:free",
    "google/gemini-3.1-flash:free",
    "google/gemini-3.1-pro:free",
    "google/gemini-3-pro:free",
    "google/gemini-3-flash:free",
    "google/gemini-2.0-flash-exp:free",
    "google/gemini-pro-1.5:free",
    "google/lyria-3-pro-preview",
    "qwen/qwen3-coder:free",
    "z-ai/glm-4.5-air:free",
    "nousresearch/hermes-3-llama-3.1-405b:free",
    "liquid/lfm-2.5-1.2b-thinking:free",
    "nvidia/nemotron-3-super-120b-a12b:free",
    "google/gemma-4-31b-it:free",
    "meta-llama/llama-3.2-3b-instruct:free",
    "openrouter/owl-alpha",
    "liquid/lfm-2.5-1.2b-instruct:free",
    "nvidia/nemotron-3-nano-omni-30b-a3b-reasoning:free",
]

# List of models that are free but might not have the :free suffix
VERIFIED_FREE_MODELS = [
    "google/gemini-3.1-pro",
    "google/gemini-3.1-flash",
    "google/gemini-3-pro",
    "google/gemini-3-flash",
    "google/gemini-2.0-flash-exp",
    "google/gemini-pro-1.5",
    "google/gemini-flash-1.5",
    "google/lyria-3-pro-preview",
]


def validate_free_model(model_id: str):
    """CRITICAL SAFETY FILTER: Ensures we NEVER call a paid model by accident."""
    if ":free" in model_id or model_id in VERIFIED_FREE_MODELS:
        return True

    logger.error(f"❌ BLOCKING PAID MODEL CALL: {model_id}")
    raise ValueError(
        f"Safety Error: {model_id} is not a verified FREE model. Request blocked to prevent billing."
    )


async def stream_generate(
    messages: list[dict],
    model: str = "meta-llama/llama-3.3-70b-instruct:free",
    temperature: float = None,
    max_tokens: int = None,
    api_key: str = None,
) -> AsyncGenerator[str, None]:
    """Stream a response from OpenRouter API (free models only)."""
    settings = get_settings()
    async for chunk in stream_openai_compat(
        provider="openrouter",
        display_name="OpenRouter",
        url=OPENROUTER_URL,
        api_key=api_key or settings.OPENROUTER_API_KEY,
        messages=messages,
        model=model,
        temperature=temperature,
        max_tokens=max_tokens,
        extra_headers={
            "HTTP-Referer": "http://localhost:3000",
            "X-Title": "Jinnling AI",
        },
        default_max_tokens=None,
        strip_empty_chunks=True,
        missing_key_message="[Error: OpenRouter API Key is missing. Please check your .env file.]",
        error_prefix="Could not connect to OpenRouter. ",
        validator=validate_free_model,
    ):
        yield chunk


async def generate(messages: list[dict], model: str = "meta-llama/llama-3.3-70b-instruct:free") -> str:
    """Generate a complete response from OpenRouter API (free models only)."""
    settings = get_settings()
    return await generate_openai_compat(
        provider="openrouter",
        display_name="OpenRouter",
        url=OPENROUTER_URL,
        api_key=settings.OPENROUTER_API_KEY,
        messages=messages,
        model=model,
        max_tokens=None,
        missing_key_message="[Error: OpenRouter API Key is missing.]",
        validator=validate_free_model,
    )

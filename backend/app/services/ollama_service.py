import json
import logging
from typing import AsyncGenerator, Optional
import httpx

from app.config import get_settings
from app.prompts.templates import SYSTEM_INSTRUCTION

logger = logging.getLogger(__name__)


async def stream_generate(
    messages: list[dict],
    model: Optional[str] = None,
    temperature: Optional[float] = None,
    max_tokens: Optional[int] = None,
) -> AsyncGenerator[str, None]:
    """Stream chat completions from a local Ollama instance (100% free & offline)."""
    settings = get_settings()
    base_url = settings.OLLAMA_BASE_URL.rstrip("/")
    target_model = model or settings.OLLAMA_MODEL

    normalized = [{"role": "system", "content": SYSTEM_INSTRUCTION}]
    for msg in messages:
        role = msg.get("role", "user")
        if role == "ai":
            role = "assistant"
        elif role not in ("system", "user", "assistant"):
            role = "user"
        normalized.append({"role": role, "content": str(msg.get("content", ""))})

    options: dict = {}
    if temperature is not None:
        options["temperature"] = temperature
    if max_tokens is not None:
        options["num_predict"] = max_tokens

    payload = {
        "model": target_model,
        "messages": normalized,
        "stream": True,
        **({"options": options} if options else {}),
    }

    async with httpx.AsyncClient(timeout=120.0) as client:
        async with client.stream("POST", f"{base_url}/api/chat", json=payload) as response:
            if response.status_code != 200:
                detail = (await response.aread()).decode("utf-8", errors="ignore")
                raise RuntimeError(f"Ollama returned {response.status_code}: {detail}")

            async for line in response.aiter_lines():
                if not line:
                    continue
                data = json.loads(line)
                content = (data.get("message") or {}).get("content", "")
                if content:
                    yield content
                if data.get("done"):
                    break

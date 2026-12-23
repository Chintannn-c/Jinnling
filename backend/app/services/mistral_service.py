import json
import logging
import time
import httpx
from typing import AsyncGenerator
from app.config import get_settings
from app.prompts.templates import SYSTEM_INSTRUCTION
from app.services.llm_logger import log_llm_call

logger = logging.getLogger(__name__)

MISTRAL_API_BASE = "https://api.mistral.ai/v1/chat/completions"

def sanitize_messages(messages: list[dict]) -> list[dict]:
    """Ensures roles are compatible with Mistral/OpenAI API."""
    sanitized = []
    for msg in messages:
        role = msg.get("role", "user")
        if role == "ai":
            role = "assistant"
        elif role not in ["system", "user", "assistant"]:
            role = "user"
            
        sanitized.append({
            "role": role, 
            "content": str(msg.get("content", ""))
        })
    return sanitized

async def stream_generate(
    messages: list[dict], 
    model: str = "mistral-large-latest",
    temperature: float = None,
    max_tokens: int = None,
    api_key: str = None
) -> AsyncGenerator[str, None]:
    settings = get_settings()
    active_key = api_key or settings.MISTRAL_API_KEY
    if not active_key:
        yield "[Error: Mistral API Key is missing in .env]"
        return

    messages = sanitize_messages(messages)
    messages.insert(0, {"role": "system", "content": SYSTEM_INSTRUCTION})

    headers = {
        "Authorization": f"Bearer {active_key}",
        "Content-Type": "application/json",
    }

    payload = {
        "model": model,
        "messages": messages,
        "temperature": temperature if temperature is not None else 0.7,
        "max_tokens": max_tokens if max_tokens is not None else 1024,
        "stream": True,
        "stream_options": {"include_usage": True},
    }

    t0 = time.perf_counter()
    reported_model = None
    in_tok = out_tok = tot_tok = None
    try:
        async with httpx.AsyncClient(timeout=60.0) as client:
            async with client.stream("POST", MISTRAL_API_BASE, headers=headers, json=payload) as response:
                if response.status_code != 200:
                    text = await response.aread()
                    log_llm_call(
                        provider="mistral",
                        model_requested=model,
                        elapsed_s=time.perf_counter() - t0,
                        status="error",
                        status_code=response.status_code,
                        error=text.decode("utf-8", errors="ignore")[:80],
                    )
                    yield f"[Error: Mistral API returned {response.status_code} - {text.decode('utf-8')}]"
                    return

                async for line in response.aiter_lines():
                    line = line.strip()
                    if line.startswith("data: "):
                        data_str = line[6:]
                        if data_str == "[DONE]":
                            break
                        try:
                            data = json.loads(data_str)
                            if data.get("model"):
                                reported_model = data["model"]
                            usage = data.get("usage")
                            if isinstance(usage, dict):
                                in_tok = usage.get("prompt_tokens")
                                out_tok = usage.get("completion_tokens")
                                tot_tok = usage.get("total_tokens")
                            content = data["choices"][0]["delta"].get("content", "")
                            if content:
                                yield content
                        except json.JSONDecodeError:
                            continue
        log_llm_call(
            provider="mistral",
            model_requested=model,
            model_reported=reported_model,
            input_tokens=in_tok,
            output_tokens=out_tok,
            total_tokens=tot_tok,
            elapsed_s=time.perf_counter() - t0,
            status="ok",
        )
    except Exception as e:
        log_llm_call(
            provider="mistral",
            model_requested=model,
            model_reported=reported_model,
            elapsed_s=time.perf_counter() - t0,
            status="error",
            error=str(e),
        )
        yield f"[Error: {str(e)}]"

async def generate(messages: list[dict], model: str = "mistral-large-latest") -> str:
    settings = get_settings()
    if not settings.MISTRAL_API_KEY:
        return "[Error: Mistral API Key is missing in .env]"

    headers = {
        "Authorization": f"Bearer {settings.MISTRAL_API_KEY}",
        "Content-Type": "application/json",
    }

    messages = sanitize_messages(messages)
    messages.insert(0, {"role": "system", "content": SYSTEM_INSTRUCTION})

    payload = {
        "model": model,
        "messages": messages,
        "temperature": 0.7,
        "max_tokens": 1024,
    }

    t0 = time.perf_counter()
    try:
        async with httpx.AsyncClient(timeout=60.0) as client:
            response = await client.post(MISTRAL_API_BASE, headers=headers, json=payload)
            if response.status_code != 200:
                log_llm_call(
                    provider="mistral",
                    model_requested=model,
                    elapsed_s=time.perf_counter() - t0,
                    status="error",
                    status_code=response.status_code,
                    error=response.text[:80],
                )
                return f"[Error: Mistral API returned {response.status_code} - {response.text}]"
            
            data = response.json()
            usage = data.get("usage") or {}
            log_llm_call(
                provider="mistral",
                model_requested=model,
                model_reported=data.get("model"),
                input_tokens=usage.get("prompt_tokens"),
                output_tokens=usage.get("completion_tokens"),
                total_tokens=usage.get("total_tokens"),
                elapsed_s=time.perf_counter() - t0,
                status="ok",
            )
            return data["choices"][0]["message"].get("content", "")
    except Exception as e:
        log_llm_call(
            provider="mistral",
            model_requested=model,
            elapsed_s=time.perf_counter() - t0,
            status="error",
            error=str(e),
        )
        return f"[Error: {str(e)}]"

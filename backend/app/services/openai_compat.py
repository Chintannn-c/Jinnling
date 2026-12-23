"""Shared OpenAI-compatible chat/completions streaming & non-streaming helper."""

from __future__ import annotations

import json
import logging
import time
from typing import AsyncGenerator, Callable, Optional

from app.prompts.templates import SYSTEM_INSTRUCTION
from app.services import http_client as _http_client
from app.services.llm_logger import log_llm_call

logger = logging.getLogger(__name__)


def sanitize_openai_messages(messages: list[dict]) -> list[dict]:
    """Normalize internal message roles to OpenAI-compatible roles (system, user, assistant)."""
    sanitized = []
    for msg in messages:
        role = msg.get("role", "user")
        if role == "ai":
            role = "assistant"
        elif role not in ("system", "user", "assistant"):
            role = "user"
        sanitized.append({"role": role, "content": str(msg.get("content", ""))})
    return sanitized


async def stream_openai_compat(
    *,
    provider: str,
    display_name: str,
    url: str,
    api_key: Optional[str],
    messages: list[dict],
    model: str,
    temperature: Optional[float] = None,
    max_tokens: Optional[int] = None,
    extra_headers: Optional[dict[str, str]] = None,
    meta_out: Optional[dict] = None,
    sanitize: bool = True,
    default_max_tokens: Optional[int] = 1024,
    strip_empty_chunks: bool = False,
    missing_key_message: Optional[str] = None,
    error_prefix: Optional[str] = None,
    validator: Optional[Callable[[str], object]] = None,
    timeout: float = 60.0,
) -> AsyncGenerator[str, None]:
    """Stream tokens from any OpenAI-compatible `/chat/completions` endpoint."""
    if validator is not None:
        validator(model)

    if not api_key:
        yield missing_key_message or f"[Error: {display_name} API Key is missing in .env]"
        return

    prepared = sanitize_openai_messages(messages) if sanitize else list(messages)
    full_messages = [{"role": "system", "content": SYSTEM_INSTRUCTION}] + prepared

    headers = {
        "Authorization": f"Bearer {api_key}",
        "Content-Type": "application/json",
    }
    if extra_headers:
        headers.update(extra_headers)

    payload: dict = {
        "model": model,
        "messages": full_messages,
        "temperature": temperature if temperature is not None else 0.7,
        "stream": True,
        "stream_options": {"include_usage": True},
    }
    resolved_max_tokens = max_tokens if max_tokens is not None else default_max_tokens
    if resolved_max_tokens is not None:
        payload["max_tokens"] = resolved_max_tokens

    if meta_out is not None:
        meta_out["provider"] = provider
        meta_out["model"] = model

    t0 = time.perf_counter()
    reported_model = None
    in_tok = out_tok = tot_tok = None
    try:
        client = _http_client.get_http_client(timeout)
        async with client.stream("POST", url, headers=headers, json=payload) as response:
            if response.status_code != 200:
                body = await response.aread()
                decoded = body.decode("utf-8", errors="ignore")
                log_llm_call(
                    provider=provider,
                    model_requested=model,
                    elapsed_s=time.perf_counter() - t0,
                    status="error",
                    status_code=response.status_code,
                    error=decoded[:80],
                )
                yield f"[Error: {display_name} API returned {response.status_code} - {decoded}]"
                return

            async for line in response.aiter_lines():
                line = line.strip()
                if not line.startswith("data: "):
                    continue
                data_str = line[6:].strip()
                if data_str == "[DONE]":
                    break
                try:
                    data = json.loads(data_str)
                except json.JSONDecodeError:
                    continue

                if data.get("model"):
                    reported_model = data["model"]
                usage = data.get("usage")
                if isinstance(usage, dict):
                    in_tok = usage.get("prompt_tokens")
                    out_tok = usage.get("completion_tokens")
                    tot_tok = usage.get("total_tokens")
                    if meta_out is not None:
                        meta_out["model"] = reported_model or model
                        meta_out["input_tokens"] = in_tok
                        meta_out["output_tokens"] = out_tok
                        meta_out["total_tokens"] = tot_tok

                choices = data.get("choices") or []
                if not choices:
                    continue
                content = (choices[0].get("delta") or {}).get("content") or ""
                if content and (not strip_empty_chunks or content.strip()):
                    yield content

        log_llm_call(
            provider=provider,
            model_requested=model,
            model_reported=reported_model,
            input_tokens=in_tok,
            output_tokens=out_tok,
            total_tokens=tot_tok,
            elapsed_s=time.perf_counter() - t0,
            status="ok",
        )
    except Exception as exc:
        log_llm_call(
            provider=provider,
            model_requested=model,
            model_reported=reported_model,
            elapsed_s=time.perf_counter() - t0,
            status="error",
            error=str(exc),
        )
        prefix = error_prefix or ""
        yield f"[Error: {prefix}{str(exc)}]"


async def generate_openai_compat(
    *,
    provider: str,
    display_name: str,
    url: str,
    api_key: Optional[str],
    messages: list[dict],
    model: str,
    temperature: float = 0.7,
    max_tokens: Optional[int] = 1024,
    sanitize: bool = True,
    missing_key_message: Optional[str] = None,
    validator: Optional[Callable[[str], object]] = None,
    timeout: float = 60.0,
) -> str:
    """Non-streaming completion from any OpenAI-compatible `/chat/completions` endpoint."""
    if validator is not None:
        validator(model)

    if not api_key:
        return missing_key_message or f"[Error: {display_name} API Key is missing in .env]"

    headers = {
        "Authorization": f"Bearer {api_key}",
        "Content-Type": "application/json",
    }
    prepared = sanitize_openai_messages(messages) if sanitize else list(messages)
    full_messages = [{"role": "system", "content": SYSTEM_INSTRUCTION}] + prepared

    payload: dict = {
        "model": model,
        "messages": full_messages,
        "temperature": temperature,
    }
    if max_tokens is not None:
        payload["max_tokens"] = max_tokens

    t0 = time.perf_counter()
    try:
        client = _http_client.get_http_client(timeout)
        response = await client.post(url, headers=headers, json=payload)
        if response.status_code != 200:
            log_llm_call(
                provider=provider,
                model_requested=model,
                elapsed_s=time.perf_counter() - t0,
                status="error",
                status_code=response.status_code,
                error=response.text[:80],
            )
            return f"[Error: {display_name} API returned {response.status_code} - {response.text}]"

        data = response.json()
        usage = data.get("usage") or {}
        log_llm_call(
            provider=provider,
            model_requested=model,
            model_reported=data.get("model"),
            input_tokens=usage.get("prompt_tokens"),
            output_tokens=usage.get("completion_tokens"),
            total_tokens=usage.get("total_tokens"),
            elapsed_s=time.perf_counter() - t0,
            status="ok",
        )
        return data["choices"][0]["message"].get("content", "")
    except Exception as exc:
        log_llm_call(
            provider=provider,
            model_requested=model,
            elapsed_s=time.perf_counter() - t0,
            status="error",
            error=str(exc),
        )
        return f"[Error: {str(exc)}]"

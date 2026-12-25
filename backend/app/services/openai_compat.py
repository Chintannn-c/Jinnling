"""Shared OpenAI-compatible chat/completions streaming & non-streaming helper."""

from __future__ import annotations

import json
import logging
import time
from typing import AsyncGenerator, Callable, Optional

from app.prompts.templates import SYSTEM_INSTRUCTION
from app.services import http_client as _http_client
from app.services.llm_logger import log_llm_call
from app.services.provider_limits import (
    ProviderRateLimitError,
    ProviderRequestError,
    mark_model_unavailable,
    parse_duration_seconds,
    sanitize_error_text,
)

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
    raise_on_error: bool = False,
    on_response: Optional[Callable[..., None]] = None,
) -> AsyncGenerator[str, None]:
    """Stream tokens from any OpenAI-compatible `/chat/completions` endpoint."""
    if validator is not None:
        validator(model)

    if not api_key:
        msg = missing_key_message or f"[Error: {display_name} API Key is missing in .env]"
        if raise_on_error:
            raise ProviderRequestError(provider, msg, status_code=None)
        yield msg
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
    output_chars = 0
    prompt_chars = sum(len(str(m.get("content", ""))) for m in full_messages)
    resp_headers = None
    emitted_any = False
    try:
        client = _http_client.get_http_client(timeout)
        async with client.stream("POST", url, headers=headers, json=payload) as response:
            resp_headers = getattr(response, "headers", None)
            if response.status_code != 200:
                body = await response.aread()
                decoded = body.decode("utf-8", errors="ignore")
                safe_err = sanitize_error_text(decoded, secrets_to_mask=(api_key,))
                log_llm_call(
                    provider=provider,
                    model_requested=model,
                    elapsed_s=time.perf_counter() - t0,
                    status="error",
                    status_code=response.status_code,
                    error=safe_err[:80],
                )
                if on_response is not None:
                    on_response(
                        status_code=response.status_code,
                        headers=resp_headers,
                        model=model,
                        total_tokens=None,
                        tokens_estimated=False,
                        error_message=safe_err,
                    )
                if raise_on_error:
                    if response.status_code == 429:
                        retry_s = None
                        if resp_headers and hasattr(resp_headers, "get"):
                            retry_s = parse_duration_seconds(
                                resp_headers.get("retry-after")
                                or resp_headers.get("Retry-After")
                            )
                        raise ProviderRateLimitError(
                            provider,
                            f"{display_name} rate limited (429): {safe_err}",
                            retry_after_seconds=retry_s,
                            status_code=429,
                        )
                    if response.status_code == 404:
                        mark_model_unavailable(model, f"HTTP 404: {safe_err[:80]}")
                    raise ProviderRequestError(
                        provider,
                        f"{display_name} API returned {response.status_code}: {safe_err}",
                        status_code=response.status_code,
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
                    emitted_any = True
                    output_chars += len(content)
                    yield content

        est = tot_tok is None
        final_tokens = tot_tok if tot_tok is not None else max(1, (prompt_chars + output_chars) // 4)
        if on_response is not None:
            on_response(
                status_code=200,
                headers=resp_headers,
                model=reported_model or model,
                total_tokens=final_tokens,
                tokens_estimated=est,
                error_message=None,
            )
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
    except (ProviderRateLimitError, ProviderRequestError):
        raise
    except Exception as exc:
        safe_exc = sanitize_error_text(str(exc), secrets_to_mask=(api_key,))
        log_llm_call(
            provider=provider,
            model_requested=model,
            model_reported=reported_model,
            elapsed_s=time.perf_counter() - t0,
            status="error",
            error=safe_exc,
        )
        if on_response is not None:
            on_response(
                status_code=None,
                headers=resp_headers,
                model=reported_model or model,
                total_tokens=None,
                tokens_estimated=False,
                error_message=safe_exc,
            )
        if raise_on_error and not emitted_any:
            raise ProviderRequestError(provider, safe_exc) from exc
        prefix = error_prefix or ""
        yield f"[Error: {prefix}{safe_exc}]"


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
    on_response: Optional[Callable[..., None]] = None,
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

    prompt_chars = sum(len(str(m.get("content", ""))) for m in full_messages)
    t0 = time.perf_counter()
    try:
        client = _http_client.get_http_client(timeout)
        response = await client.post(url, headers=headers, json=payload)
        resp_headers = getattr(response, "headers", None)
        if response.status_code != 200:
            safe_err = sanitize_error_text(response.text, secrets_to_mask=(api_key,))
            log_llm_call(
                provider=provider,
                model_requested=model,
                elapsed_s=time.perf_counter() - t0,
                status="error",
                status_code=response.status_code,
                error=safe_err[:80],
            )
            if on_response is not None:
                on_response(
                    status_code=response.status_code,
                    headers=resp_headers,
                    model=model,
                    total_tokens=None,
                    tokens_estimated=False,
                    error_message=safe_err,
                )
            return f"[Error: {display_name} API returned {response.status_code} - {response.text}]"

        data = response.json()
        usage = data.get("usage") or {}
        content = data["choices"][0]["message"].get("content", "")
        tot_tok = usage.get("total_tokens")
        est = tot_tok is None
        final_tokens = tot_tok if tot_tok is not None else max(1, (prompt_chars + len(content)) // 4)
        if on_response is not None:
            on_response(
                status_code=200,
                headers=resp_headers,
                model=data.get("model") or model,
                total_tokens=final_tokens,
                tokens_estimated=est,
                error_message=None,
            )
        log_llm_call(
            provider=provider,
            model_requested=model,
            model_reported=data.get("model"),
            input_tokens=usage.get("prompt_tokens"),
            output_tokens=usage.get("completion_tokens"),
            total_tokens=tot_tok,
            elapsed_s=time.perf_counter() - t0,
            status="ok",
        )
        return content
    except Exception as exc:
        safe_exc = sanitize_error_text(str(exc), secrets_to_mask=(api_key,))
        log_llm_call(
            provider=provider,
            model_requested=model,
            elapsed_s=time.perf_counter() - t0,
            status="error",
            error=safe_exc,
        )
        if on_response is not None:
            on_response(
                status_code=None,
                headers=None,
                model=model,
                total_tokens=None,
                tokens_estimated=False,
                error_message=safe_exc,
            )
        return f"[Error: {safe_exc}]"

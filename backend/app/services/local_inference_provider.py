import asyncio
import json
import logging
import time
from typing import AsyncGenerator, Optional
import httpx

from app.config import get_settings
from app.prompts.templates import LOCAL_CODE_SYSTEM_INSTRUCTION
from app.services.llm_logger import log_llm_call

logger = logging.getLogger(__name__)


class LocalInferenceProvider:
    """OpenAI-compatible local LLM client (llama-server, LM Studio, Jan, KoboldCpp)."""

    def __init__(self, base_url: Optional[str] = None, health_cache_ttl_s: float = 10.0):
        self._base_url_override = base_url
        self._health_cache_ttl_s = health_cache_ttl_s
        self._health_cache: tuple[float, bool, Optional[str]] = (0.0, False, None)
        # ponytail: single-process Semaphore(1) prevents CPU/RAM thrashing; use Redis/worker queue if multi-instance.
        self._sem: Optional[asyncio.Semaphore] = None
        self._sem_loop: Optional[asyncio.AbstractEventLoop] = None

    def _get_semaphore(self) -> asyncio.Semaphore:
        loop = asyncio.get_running_loop()
        if self._sem is None or self._sem_loop is not loop:
            self._sem = asyncio.Semaphore(1)
            self._sem_loop = loop
        return self._sem

    def is_cached_available(self) -> bool:
        """Non-blocking cached availability check for sync model-picker builders."""
        ts, ok, _ = self._health_cache
        return ok and (time.monotonic() - ts) <= self._health_cache_ttl_s

    def reset_health_cache(self) -> None:
        self._health_cache = (0.0, False, None)

    def _base_url(self) -> str:
        settings = get_settings()
        raw = (self._base_url_override or settings.LOCAL_LLM_BASE_URL).strip().rstrip("/")
        return raw if raw.endswith("/v1") else f"{raw}/v1"

    def _root_url(self) -> str:
        v1 = self._base_url()
        return v1[:-3] if v1.endswith("/v1") else v1

    def _headers(self) -> dict[str, str]:
        settings = get_settings()
        api_key = settings.LOCAL_LLM_API_KEY or "local-no-key"
        headers = {
            "Authorization": f"Bearer {api_key}",
            "Content-Type": "application/json",
        }
        if "ngrok" in self._base_url().lower():
            headers["ngrok-skip-browser-warning"] = "true"
        return headers

    def _trim_messages(
        self,
        messages: list[dict],
        context_limit: int,
        reserve_output_tokens: int = 0,
    ) -> list[dict]:
        """Keep system prompt + most recent turns within the local context limit, reserving output tokens."""
        from app.services.context_manager import ContextManager

        normalized: list[dict] = []
        for msg in messages:
            role = msg.get("role", "user")
            if role == "ai":
                role = "assistant"
            elif role not in ("system", "user", "assistant"):
                role = "user"
            normalized.append({"role": role, "content": str(msg.get("content", ""))})

        if not normalized:
            return [{"role": "system", "content": LOCAL_CODE_SYSTEM_INSTRUCTION}]

        current = normalized[-1]
        kept_history = ContextManager.trim_history_for_model(
            normalized[:-1],
            prompt_text=current["content"],
            system_prompt=LOCAL_CODE_SYSTEM_INSTRUCTION,
            context_limit=context_limit,
            reserve_output_tokens=reserve_output_tokens,
            chars_per_token=3,
        )
        return [{"role": "system", "content": LOCAL_CODE_SYSTEM_INSTRUCTION}] + kept_history + [current]

    async def health_check(
        self,
        client: Optional[httpx.AsyncClient] = None,
        *,
        use_cache: bool = False,
    ) -> tuple[bool, Optional[str]]:
        """Fast health check via /v1/models (or /health fallback) using the pooled HTTP client."""
        if use_cache:
            ts, ok, cached_model = self._health_cache
            if ts > 0.0 and (time.monotonic() - ts) <= self._health_cache_ttl_s:
                return ok, cached_model

        settings = get_settings()
        timeout_s = max(0.05, settings.LOCAL_LLM_HEALTH_TIMEOUT_MS / 1000.0)
        models_url = f"{self._base_url()}/models"
        health_url = f"{self._root_url()}/health"
        configured_model = settings.LOCAL_LLM_MODEL.strip() or None

        from app.services.http_client import get_http_client

        active_client = client if client is not None else get_http_client(timeout_s)
        try:
            try:
                resp = await active_client.get(
                    models_url, headers=self._headers(), timeout=timeout_s
                )
                if resp.status_code == 200:
                    data = resp.json()
                    items = data.get("data") if isinstance(data, dict) else None
                    first_id = (
                        items[0].get("id")
                        if isinstance(items, list) and items and isinstance(items[0], dict)
                        else None
                    )
                    resolved = first_id or configured_model
                    self._health_cache = (time.monotonic(), True, resolved)
                    return True, resolved
                logger.warning("Local LLM /v1/models returned HTTP %s", resp.status_code)
            except Exception as exc:
                logger.warning("Local LLM /v1/models probe failed (%s): %s", type(exc).__name__, exc)

            resp = await active_client.get(
                health_url, headers=self._headers(), timeout=timeout_s
            )
            if resp.status_code == 200:
                self._health_cache = (time.monotonic(), True, configured_model)
                return True, configured_model
            logger.warning("Local LLM /health returned HTTP %s", resp.status_code)
            self._health_cache = (time.monotonic(), False, None)
            return False, None
        except Exception as exc:
            logger.warning("Local LLM /health probe failed (%s): %s", type(exc).__name__, exc)
            self._health_cache = (time.monotonic(), False, None)
            return False, None

    async def stream_generate(
        self,
        messages: list[dict],
        model: Optional[str] = None,
        temperature: Optional[float] = None,
        max_tokens: Optional[int] = None,
        meta_out: Optional[dict] = None,
        client: Optional[httpx.AsyncClient] = None,
    ) -> AsyncGenerator[str, None]:
        """Stream chat completions from an OpenAI-compatible local server."""
        settings = get_settings()
        _, ok_cached, served_model = self._health_cache
        target_model = (
            served_model
            if (ok_cached and served_model and (not model or model == settings.LOCAL_LLM_MODEL))
            else (model or settings.LOCAL_LLM_MODEL or "local-model")
        ).strip()
        capped_tokens = min(
            max_tokens if max_tokens is not None else settings.LOCAL_LLM_MAX_TOKENS,
            settings.LOCAL_LLM_MAX_TOKENS,
        )
        trimmed = self._trim_messages(
            messages,
            settings.LOCAL_LLM_CONTEXT_LIMIT,
            reserve_output_tokens=capped_tokens,
        )

        payload = {
            "model": target_model,
            "messages": trimmed,
            "temperature": temperature if temperature is not None else 0.15,
            "max_tokens": capped_tokens,
            "stream": True,
            "stream_options": {"include_usage": True},
        }

        if meta_out is not None:
            meta_out["provider"] = "local"
            meta_out["model"] = target_model

        owns_client = client is None
        active_client = client or httpx.AsyncClient(timeout=120.0)
        emitted = False
        t0 = time.perf_counter()
        reported_model = None
        in_tok = out_tok = tot_tok = None
        try:
            async with self._get_semaphore():
                async with active_client.stream(
                    "POST",
                    f"{self._base_url()}/chat/completions",
                    headers=self._headers(),
                    json=payload,
                ) as response:
                    if response.status_code != 200:
                        detail = (await response.aread()).decode("utf-8", errors="ignore")
                        log_llm_call(
                            provider="local",
                            model_requested=target_model,
                            elapsed_s=time.perf_counter() - t0,
                            status="error",
                            status_code=response.status_code,
                            error=detail[:80],
                        )
                        raise RuntimeError(
                            f"Local engine returned {response.status_code}: {detail[:200]}"
                        )

                    async for line in response.aiter_lines():
                        stripped = line.strip()
                        if not stripped.startswith("data: "):
                            continue
                        data_str = stripped[6:]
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
                                meta_out["model"] = reported_model or target_model
                                meta_out["input_tokens"] = in_tok
                                meta_out["output_tokens"] = out_tok
                                meta_out["total_tokens"] = tot_tok

                        choices = data.get("choices") or []
                        if choices:
                            delta = choices[0].get("delta") or {}
                            content = delta.get("content", "")
                            if content:
                                emitted = True
                                yield content

            if not emitted:
                log_llm_call(
                    provider="local",
                    model_requested=target_model,
                    model_reported=reported_model,
                    elapsed_s=time.perf_counter() - t0,
                    status="error",
                    error="empty stream",
                )
                raise RuntimeError("Local engine closed stream without emitting content")
            log_llm_call(
                provider="local",
                model_requested=target_model,
                model_reported=reported_model,
                input_tokens=in_tok,
                output_tokens=out_tok,
                total_tokens=tot_tok,
                elapsed_s=time.perf_counter() - t0,
                status="ok",
            )
        except Exception as exc:
            if not isinstance(exc, RuntimeError) or ("returned " not in str(exc) and "empty" not in str(exc) and "closed stream" not in str(exc)):
                log_llm_call(
                    provider="local",
                    model_requested=target_model,
                    model_reported=reported_model,
                    elapsed_s=time.perf_counter() - t0,
                    status="error",
                    error=str(exc),
                )
            raise
        finally:
            if owns_client:
                await active_client.aclose()


local_inference_provider = LocalInferenceProvider()

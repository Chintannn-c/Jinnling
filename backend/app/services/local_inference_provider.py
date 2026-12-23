import json
import logging
import time
from typing import AsyncGenerator, Optional
import httpx

from app.config import get_settings
from app.prompts.templates import SYSTEM_INSTRUCTION
from app.services.llm_logger import log_llm_call

logger = logging.getLogger(__name__)


class LocalInferenceProvider:
    """OpenAI-compatible local LLM client (llama-server, LM Studio, Jan, KoboldCpp)."""

    def __init__(self, base_url: Optional[str] = None):
        self._base_url_override = base_url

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

    def _trim_messages(self, messages: list[dict], context_limit: int) -> list[dict]:
        """Keep system prompt + most recent turns within the tight local context limit."""
        char_budget = max(512, context_limit * 4)
        normalized: list[dict] = []
        for msg in messages:
            role = msg.get("role", "user")
            if role == "ai":
                role = "assistant"
            elif role not in ("system", "user", "assistant"):
                role = "user"
            normalized.append({"role": role, "content": str(msg.get("content", ""))})

        kept_reversed: list[dict] = []
        used = len(SYSTEM_INSTRUCTION)
        for msg in reversed(normalized):
            cost = len(msg["content"]) + 16
            if kept_reversed and used + cost > char_budget:
                break
            kept_reversed.append(msg)
            used += cost

        kept = list(reversed(kept_reversed))
        return [{"role": "system", "content": SYSTEM_INSTRUCTION}] + kept

    async def health_check(
        self,
        client: Optional[httpx.AsyncClient] = None,
    ) -> tuple[bool, Optional[str]]:
        """Fast <=500ms health check via /v1/models (or /health fallback)."""
        settings = get_settings()
        timeout_s = max(0.05, settings.LOCAL_LLM_HEALTH_TIMEOUT_MS / 1000.0)
        models_url = f"{self._base_url()}/models"
        health_url = f"{self._root_url()}/health"
        configured_model = settings.LOCAL_LLM_MODEL.strip() or None

        owns_client = client is None
        active_client = client or httpx.AsyncClient(timeout=timeout_s)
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
                    return True, configured_model or first_id
            except Exception:
                pass

            resp = await active_client.get(
                health_url, headers=self._headers(), timeout=timeout_s
            )
            if resp.status_code == 200:
                return True, configured_model
            return False, None
        except Exception:
            return False, None
        finally:
            if owns_client:
                await active_client.aclose()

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
        target_model = (model or settings.LOCAL_LLM_MODEL or "local-model").strip()
        capped_tokens = min(
            max_tokens if max_tokens is not None else settings.LOCAL_LLM_MAX_TOKENS,
            settings.LOCAL_LLM_MAX_TOKENS,
        )
        trimmed = self._trim_messages(messages, settings.LOCAL_LLM_CONTEXT_LIMIT)

        payload = {
            "model": target_model,
            "messages": trimmed,
            "temperature": temperature if temperature is not None else 0.7,
            "max_tokens": capped_tokens,
            "stream": True,
            "stream_options": {"include_usage": True},
        }

        if meta_out is not None:
            meta_out["provider"] = "local"
            meta_out["model"] = target_model

        owns_client = client is None
        active_client = client or httpx.AsyncClient(timeout=30.0)
        emitted = False
        t0 = time.perf_counter()
        reported_model = None
        in_tok = out_tok = tot_tok = None
        try:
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

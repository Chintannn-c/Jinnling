import json
import logging
import time
from typing import AsyncGenerator, Optional
import httpx

from app.config import get_settings
from app.prompts.templates import SYSTEM_INSTRUCTION
from app.services.llm_logger import log_llm_call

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

    t0 = time.perf_counter()
    reported_model = None
    in_tok = out_tok = tot_tok = None
    try:
        async with httpx.AsyncClient(timeout=120.0) as client:
            async with client.stream("POST", f"{base_url}/api/chat", json=payload) as response:
                if response.status_code != 200:
                    detail = (await response.aread()).decode("utf-8", errors="ignore")
                    log_llm_call(
                        provider="ollama",
                        model_requested=target_model,
                        elapsed_s=time.perf_counter() - t0,
                        status="error",
                        status_code=response.status_code,
                        error=detail[:80],
                    )
                    raise RuntimeError(f"Ollama returned {response.status_code}: {detail}")

                async for line in response.aiter_lines():
                    if not line:
                        continue
                    data = json.loads(line)
                    if data.get("model"):
                        reported_model = data["model"]
                    content = (data.get("message") or {}).get("content", "")
                    if content:
                        yield content
                    if data.get("done"):
                        in_tok = data.get("prompt_eval_count")
                        out_tok = data.get("eval_count")
                        if in_tok is not None and out_tok is not None:
                            tot_tok = int(in_tok) + int(out_tok)
                        break
        log_llm_call(
            provider="ollama",
            model_requested=target_model,
            model_reported=reported_model,
            input_tokens=in_tok,
            output_tokens=out_tok,
            total_tokens=tot_tok,
            elapsed_s=time.perf_counter() - t0,
            status="ok",
        )
    except Exception as e:
        log_llm_call(
            provider="ollama",
            model_requested=target_model,
            model_reported=reported_model,
            elapsed_s=time.perf_counter() - t0,
            status="error",
            error=str(e),
        )
        raise

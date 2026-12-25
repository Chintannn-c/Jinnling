import asyncio
import logging
import re
import time
from typing import AsyncGenerator
from google import genai
from google.genai import types
from app.config import get_settings
from app.prompts.templates import SYSTEM_INSTRUCTION
from app.services.llm_logger import log_llm_call
from app.services.provider_limits import (
    ProviderRateLimitError,
    ProviderRequestError,
    sanitize_error_text,
)

logger = logging.getLogger(__name__)

# Cache for multiple clients
_clients: list[genai.Client] = []

def get_gemini_clients() -> list[genai.Client]:
    """Get or create the pool of Gemini clients based on rotated keys."""
    if not _clients:
        settings = get_settings()
        keys = settings.gemini_keys
        if not keys:
            logger.error("No GEMINI_API_KEY found in settings!")
            return []
            
        for key in keys:
            try:
                client = genai.Client(api_key=key)
                _clients.append(client)
            except Exception as e:
                logger.error(f"Failed to initialize Gemini client for key ending in ...{key[-4:]}: {e}")
        
        logger.info(f"Initialized {len(_clients)} Gemini clients for rotation.")
    return _clients

def _record_gemini_usage(meta_out: dict | None, model_name: str, response_obj) -> None:
    reported = getattr(response_obj, "model_version", None) or model_name
    if meta_out is None:
        return
    meta_out["provider"] = "gemini"
    meta_out["model"] = reported
    um = getattr(response_obj, "usage_metadata", None)
    if um is not None:
        if getattr(um, "prompt_token_count", None) is not None:
            meta_out["input_tokens"] = um.prompt_token_count
        if getattr(um, "candidates_token_count", None) is not None:
            meta_out["output_tokens"] = um.candidates_token_count
        if getattr(um, "total_token_count", None) is not None:
            meta_out["total_tokens"] = um.total_token_count


def _extract_http_status(exc: Exception) -> int | None:
    code = getattr(exc, "code", None) or getattr(exc, "status_code", None)
    if isinstance(code, int):
        return code
    m = re.search(r"\b(4\d\d|5\d\d)\b", str(exc))
    return int(m.group(1)) if m else None


async def stream_generate(
    contents: list[dict], 
    model: str = None,
    temperature: float = None,
    max_output_tokens: int = None,
    api_key: str = None,
    meta_out: dict | None = None,
) -> AsyncGenerator[str, None]:
    """
    Stream a response from Gemini API with automatic model AND key rotation failover.
    """
    settings = get_settings()
    clean_user_key = (api_key or "").strip()
    
    # Custom API Key overrides from client settings
    if clean_user_key:
        try:
            logger.info("Using custom client Gemini API key override")
            clients = [genai.Client(api_key=clean_user_key)]
        except Exception as e:
            logger.error(f"Failed to initialize custom Gemini client: {sanitize_error_text(str(e), secrets_to_mask=(clean_user_key,))}")
            raise ProviderRequestError("gemini", "Invalid custom Gemini API key.") from e
    else:
        clients = get_gemini_clients()
    
    if not clients:
        raise ProviderRequestError("gemini", "No valid Gemini API keys configured.")

    # Failover strategy: Try each model with each key if necessary
    # Using more stable model aliases to avoid 404s
    models_to_try = [
        model or settings.GEMINI_MODEL,
        "gemini-2.5-flash",
        "gemini-2.0-flash",
        "gemma-4-31b-it",
        "gemini-flash-latest",
    ]
    models_to_try = list(dict.fromkeys(models_to_try))

    last_error = None
    saw_rate_limit = False
    attempt = 0
    first_model = models_to_try[0]
    secrets_mask = tuple(k for k in (clean_user_key, *settings.gemini_keys) if k)

    # Outer loop: Rotate models
    for model_name in models_to_try:
        # Inner loop: Rotate keys (clients) for the current model
        for i, client in enumerate(clients):
            attempt += 1
            t0 = time.perf_counter()
            local_meta: dict = {}
            try:
                response = await asyncio.wait_for(
                    client.aio.models.generate_content_stream(
                        model=model_name,
                        contents=contents,
                        config=types.GenerateContentConfig(
                            system_instruction=SYSTEM_INSTRUCTION,
                            temperature=temperature if temperature is not None else 0.7,
                            max_output_tokens=max_output_tokens if max_output_tokens is not None else 8192,
                        ),
                    ),
                    timeout=8.0,
                )

                iterator = response.__aiter__()
                first_chunk = await asyncio.wait_for(iterator.__anext__(), timeout=8.0)
                _record_gemini_usage(meta_out, model_name, first_chunk)
                _record_gemini_usage(local_meta, model_name, first_chunk)
                first_text = getattr(first_chunk, "text", None)
                if first_text:
                    yield first_text

                async for chunk in iterator:
                    _record_gemini_usage(meta_out, model_name, chunk)
                    _record_gemini_usage(local_meta, model_name, chunk)
                    try:
                        text = chunk.text
                        if text:
                            yield text
                    except Exception:
                        continue

                log_llm_call(
                    provider="gemini",
                    model_requested=model_name,
                    model_reported=local_meta.get("model"),
                    input_tokens=local_meta.get("input_tokens"),
                    output_tokens=local_meta.get("output_tokens"),
                    total_tokens=local_meta.get("total_tokens"),
                    elapsed_s=time.perf_counter() - t0,
                    status="ok",
                    retry=attempt - 1 if attempt > 1 else None,
                    fallback_from=first_model if model_name != first_model else None,
                )
                return # Success! Exit both loops

            except Exception as e:
                last_error = e
                error_str = str(e).upper()
                safe_err = sanitize_error_text(str(e), secrets_to_mask=secrets_mask)
                status_code = _extract_http_status(e)
                is_quota = (
                    status_code == 429
                    or "429" in error_str
                    or "RESOURCE_EXHAUSTED" in error_str
                    or "QUOTA" in error_str
                )
                if is_quota:
                    saw_rate_limit = True
                log_llm_call(
                    provider="gemini",
                    model_requested=model_name,
                    elapsed_s=time.perf_counter() - t0,
                    status="error",
                    status_code=status_code,
                    error=type(e).__name__ if isinstance(e, asyncio.TimeoutError) else safe_err,
                    retry=attempt - 1 if attempt > 1 else None,
                    fallback_from=first_model if model_name != first_model else None,
                )

                # If rate limited (429), overloaded (503), Not Found (404), or timeout, try next key/model
                if isinstance(e, asyncio.TimeoutError) or "429" in error_str or "503" in error_str or "404" in error_str or "UNAVAILABLE" in error_str or "QUOTA" in error_str or "RESOURCE_EXHAUSTED" in error_str:
                    continue
                else:
                    if "API KEY NOT VALID" in error_str or "400" in error_str:
                        continue # Try next key
                    break # Break inner loop and try next model

    safe_last = sanitize_error_text(str(last_error), secrets_to_mask=secrets_mask)
    if saw_rate_limit:
        logger.error(f"❌ ALL GEMINI KEYS AND MODELS RATE LIMITED: {safe_last}")
        raise ProviderRateLimitError("gemini", f"All Gemini keys and models rate limited: {safe_last}")
    logger.error(f"❌ ALL KEYS AND MODELS FAILED: {safe_last}")
    raise ProviderRequestError("gemini", f"All Gemini keys and models failed: {safe_last}")

async def generate(contents: list[dict], model: str = None, api_key: str = None) -> str:
    """
    Generate a complete response with key and model rotation.
    """
    settings = get_settings()
    clean_user_key = (api_key or "").strip()
    if clean_user_key:
        clients = [genai.Client(api_key=clean_user_key)]
    else:
        clients = get_gemini_clients()
    if not clients:
        return "[Error: No valid Gemini API keys configured.]"

    models_to_try = [
        model or settings.GEMINI_MODEL,
        "gemini-2.5-flash",
        "gemini-2.0-flash",
        "gemma-4-31b-it",
    ]
    models_to_try = list(dict.fromkeys(models_to_try))
    
    last_error = None
    attempt = 0
    first_model = models_to_try[0]
    secrets_mask = tuple(k for k in (clean_user_key, *settings.gemini_keys) if k)
    for model_name in models_to_try:
        for i, client in enumerate(clients):
            attempt += 1
            t0 = time.perf_counter()
            try:
                response = await client.aio.models.generate_content(
                    model=model_name,
                    contents=contents,
                    config=types.GenerateContentConfig(
                        system_instruction=SYSTEM_INSTRUCTION,
                        temperature=0.7,
                    ),
                )
                um = getattr(response, "usage_metadata", None)
                reported = getattr(response, "model_version", None) or model_name
                tot_tok = getattr(um, "total_token_count", None) if um else None
                res_text = response.text or ""
                log_llm_call(
                    provider="gemini",
                    model_requested=model_name,
                    model_reported=reported,
                    input_tokens=getattr(um, "prompt_token_count", None) if um else None,
                    output_tokens=getattr(um, "candidates_token_count", None) if um else None,
                    total_tokens=tot_tok,
                    elapsed_s=time.perf_counter() - t0,
                    status="ok",
                    retry=attempt - 1 if attempt > 1 else None,
                    fallback_from=first_model if model_name != first_model else None,
                )
                return res_text
            except Exception as e:
                last_error = e
                error_str = str(e).upper()
                safe_err = sanitize_error_text(str(e), secrets_to_mask=secrets_mask)
                status_code = _extract_http_status(e)
                log_llm_call(
                    provider="gemini",
                    model_requested=model_name,
                    elapsed_s=time.perf_counter() - t0,
                    status="error",
                    status_code=status_code,
                    error=safe_err,
                    retry=attempt - 1 if attempt > 1 else None,
                    fallback_from=first_model if model_name != first_model else None,
                )
                if "429" in error_str or "503" in error_str or "404" in error_str or "UNAVAILABLE" in error_str or "QUOTA" in error_str or "RESOURCE_EXHAUSTED" in error_str:
                    continue
                break
    safe_last = sanitize_error_text(str(last_error), secrets_to_mask=secrets_mask)
    return f"Error: All Gemini models failed. Last error: {safe_last}"

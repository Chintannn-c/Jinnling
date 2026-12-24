import json
import logging
from typing import AsyncGenerator, List, Dict, Optional
from sse_starlette.sse import ServerSentEvent
from app.services import (
    chat_service,
    gemini_service,
    groq_service,
    openrouter_service,
    github_service,
    mistral_service,
    huggingface_service,
    ollama_service,
)
from app.services.local_inference_provider import local_inference_provider
from app.services.routing import task_router
from app.config import get_settings
from app.services.tracing_service import trace_span
from app.services.llm_logger import llm_request_scope, llm_stage

import asyncio
import time

logger = logging.getLogger(__name__)

# Registry to track active generation loops for interrupt signaling (cross-device support)
active_streams: Dict[str, asyncio.Event] = {}

# Stream Recovery Buffer: chat_id -> List[str]
# Stores the ongoing generation so a dropped connection can resume & tail live.
stream_buffers: Dict[str, List[str]] = {}
stream_conditions: Dict[str, asyncio.Condition] = {}

STREAM_CANCEL_CHANNEL = "stream:cancel"


async def _notify_stream_listeners(chat_id: str) -> None:
    cond = stream_conditions.get(chat_id)
    if cond is not None:
        async with cond:
            cond.notify_all()


async def _append_stream_chunk(chat_id: str, chunk: str) -> None:
    buf = stream_buffers.get(chat_id)
    if buf is not None:
        buf.append(chunk)
    await _notify_stream_listeners(chat_id)


async def _close_gen(gen) -> None:
    """Explicitly close an async generator so upstream HTTP streams abort immediately."""
    aclose = getattr(gen, "aclose", None)
    if aclose is not None:
        try:
            await aclose()
        except Exception as exc:
            logger.debug("Stream generator aclose warning: %s", exc)


async def cancel_stream(chat_id: str) -> bool:
    """Cancel an active stream locally and broadcast cancellation via Redis Pub/Sub for multi-worker setups."""
    local_hit = False
    ev = active_streams.get(chat_id)
    if ev is not None:
        ev.set()
        local_hit = True
    try:
        from app.services.redis_service import redis_service
        if redis_service._redis is not None:
            await redis_service.publish(
                STREAM_CANCEL_CHANNEL,
                {"type": "stream_cancel", "chat_id": chat_id},
            )
    except Exception as exc:
        logger.warning("Redis stream cancel publish failed for %s: %s", chat_id, exc)
    return local_hit

async def _build_gemini_contents(
    history: List[Dict],
    prompt_text: str,
    file_id: Optional[str],
    log_vision: bool = False,
) -> List[Dict]:
    """Build Gemini-compatible message history with optional vision image attachment."""
    contents = []
    for msg in history:
        role = msg.get("role", "user")
        if role in ("assistant", "ai"):
            role = "model"
        contents.append({"role": role, "parts": [{"text": msg["content"]}]})

    user_parts: list = [{"text": prompt_text}]
    if file_id:
        meta = await chat_service.get_file_metadata(file_id)
        if meta and meta.get("mime_type", "").startswith("image/"):
            import os

            if os.path.exists(meta["file_path"]):
                try:
                    with open(meta["file_path"], "rb") as img_f:
                        img_data = img_f.read()
                    from google.genai import types

                    user_parts.append(
                        types.Part.from_bytes(data=img_data, mime_type=meta["mime_type"])
                    )
                    if log_vision:
                        logger.info(
                            f"📸 [VISION] Injected image attachment '{meta['file_name']}' into Gemini request parts."
                        )
                except Exception as img_err:
                    if log_vision:
                        logger.error(f"❌ [VISION] Failed to load image bytes: {img_err}")

    contents.append({"role": "user", "parts": user_parts})
    return contents


async def _stream_local_guarded(
    messages: List[Dict],
    model: Optional[str],
    temperature: Optional[float],
    max_tokens: Optional[int],
    meta_out: dict,
    ttft_timeout_s: float,
) -> AsyncGenerator[str, None]:
    """Probe local OpenAI-compat server (500ms) and enforce a strict TTFT timeout."""
    healthy, detected_model = await local_inference_provider.health_check()
    if not healthy:
        raise RuntimeError("Local inference engine is offline or failed health probe")

    resolved_model = model or detected_model
    with llm_stage("local"):
        gen = local_inference_provider.stream_generate(
            messages,
            model=resolved_model,
            temperature=temperature,
            max_tokens=max_tokens,
            meta_out=meta_out,
        )
        iterator = gen.__aiter__()
        try:
            first_chunk = await asyncio.wait_for(iterator.__anext__(), timeout=ttft_timeout_s)
        except asyncio.TimeoutError as exc:
            await gen.aclose()
            raise RuntimeError(
                f"Local engine did not emit first token within {ttft_timeout_s}s"
            ) from exc

        yield first_chunk
        async for chunk in iterator:
            yield chunk


async def _stream_cloud_backup(
    history: List[Dict],
    prompt_text: str,
    file_id: Optional[str],
    temperature: Optional[float],
    max_tokens: Optional[int],
    keys: Dict[str, str],
    response_meta: dict,
) -> AsyncGenerator[str, None]:
    """Try Gemini cloud backup first, escalating to Groq if Gemini fails."""
    settings = get_settings()
    try:
        contents = await _build_gemini_contents(history, prompt_text, file_id)
        response_meta["provider"] = "gemini"
        response_meta["model"] = settings.GEMINI_MODEL
        with llm_stage("fallback/gemini"):
            async for chunk in gemini_service.stream_generate(
                contents,
                temperature=temperature,
                max_output_tokens=max_tokens,
                api_key=keys.get("gemini"),
                meta_out=response_meta,
            ):
                yield chunk
        return
    except Exception as gemini_err:
        logger.warning(f"Cloud Gemini backup failed ({gemini_err}); escalating to Groq...")

    response_meta["provider"] = "groq"
    response_meta["model"] = "qwen/qwen3.8-27b"
    messages = history + [{"role": "user", "content": prompt_text}]
    with llm_stage("fallback/groq"):
        async for chunk in groq_service.stream_generate(
            messages,
            model="qwen/qwen3.8-27b",
            temperature=temperature,
            max_tokens=max_tokens,
            api_key=keys.get("groq"),
            meta_out=response_meta,
        ):
            yield chunk


async def stream_with_failover(
    provider: str,
    model_name: Optional[str],
    prompt_text: str,
    history: List[Dict],
    current_user_id: str,
    chat_id: str,
    msg_type: str,
    language: str,
    temperature: Optional[float] = None,
    max_tokens: Optional[int] = None,
    custom_api_keys: Optional[Dict[str, str]] = None,
    file_id: Optional[str] = None,
    deep_mode: bool = False,
    plan_mode: bool = False,
    web_search: bool = False,
    web_search_query: str = "",
    force_cloud: bool = False,
    force_local: bool = False,
    file_ids: Optional[List[str]] = None,
    raw_prompt: str = "",
    raw_code: str = "",
    raw_error: str = "",
    difficulty: str = "beginner",
    tone: Optional[str] = None,
    response_language: Optional[str] = None,
    bypass_cache: bool = False,
) -> AsyncGenerator[ServerSentEvent, None]:
    """
    Centralized streaming logic with automatic failover to Gemini.
    Returns an async generator of ServerSentEvents.
    """
    full_response = []
    final_model_name = "unknown"
    active_modes = [
        m for m, enabled in (("plan", plan_mode), ("deep", deep_mode), ("web", web_search))
        if enabled
    ]
    saved_web_sources: list[dict] = []
    saved_not_web_verified = False
    saved_agent_statuses_map: dict[str, dict] = {}
    settings = get_settings()
    keys = custom_api_keys or {}

    # Fetch active user settings dynamically from central SQL/Postgres layered store
    from app.services.pg_settings import resolve_active_configuration
    try:
        ai_settings = await resolve_active_configuration(current_user_id, chat_id)
    except Exception as dbe:
        logger.warning(f"SQL settings hydration failed, using defaults: {dbe}")
        ai_settings = {}

    # Enforce active global settings overrides
    pinned_memories_text = ""
    if ai_settings:
        if ai_settings.get("temperature") is not None:
            temperature = float(ai_settings["temperature"])
        if ai_settings.get("max_tokens") is not None:
            max_tokens = int(ai_settings["max_tokens"])

        # Enforce memory persistence context directly into system/prompt guidelines
        if ai_settings.get("memory_persist", False):
            memories = ai_settings.get("memories", [])
            # Inject pinned, non-encrypted development memories
            pinned_memories = [m for m in memories if m.get("pinned") == True and not m.get("encrypted")]
            if pinned_memories:
                mem_block = "\n\n[STRICT USER COGNITIVE MEMORIES & STYLE GUIDELINES]:\n"
                for pm in pinned_memories:
                    mem_block += f"- {pm.get('text')}\n"
                pinned_memories_text = mem_block
                prompt_text += mem_block

        # Suppress RAG if disabled globally
        if not ai_settings.get("rag_context", True):
            import re
            prompt_text = re.sub(r"--- FILE ATTACHED:.*?\n.*?(?=\n--- FILE ATTACHED:|\Z)", "", prompt_text, flags=re.DOTALL)
            prompt_text = re.sub(r"--- FILE:.*?\n.*?(?=\n--- FILE:|\Z)", "", prompt_text, flags=re.DOTALL)

    cancel_event = asyncio.Event()
    active_streams[chat_id] = cancel_event
    stream_buffers[chat_id] = []
    stream_conditions[chat_id] = asyncio.Condition()
    
    last_heartbeat = time.time()

    with llm_request_scope(stage="deep" if deep_mode else ("plan" if plan_mode else "chat")), trace_span(
        "llm.stream_with_failover",
        {
            "openinference.span.kind": "LLM",
            "llm.provider": provider,
            "llm.model_name": model_name or "default",
            "session.id": chat_id,
            "user.id": current_user_id,
            "jinnling.msg_type": msg_type,
        },
    ) as root_span:
        try:
            # Emit chat_id immediately so interrupted/stopped first replies stay in one chat.
            yield ServerSentEvent(data=json.dumps({"text": "", "chat_id": chat_id, "status": "Retrieving prior conversation memory...", "done": False}))

            if "FILE ATTACHED" in prompt_text or "--- FILE" in prompt_text:
                yield ServerSentEvent(data=json.dumps({"text": "", "status": "Parsing attached documents...", "done": False}))

            yield ServerSentEvent(data=json.dumps({"text": "", "status": "Compiling unified context prompt...", "done": False}))

            # --- TWO-LAYER RESPONSE CACHE (exact Redis + semantic Chroma) ---
            from app.services import semantic_cache

            cache_eligible = semantic_cache.is_cache_eligible(
                cache_enabled=bool(settings.CACHE_ENABLED),
                is_first_message=(len(history) == 0),
                msg_type=msg_type,
                raw_prompt=raw_prompt,
                file_ids=file_ids or ([file_id] if file_id else None),
                code=raw_code,
                error=raw_error,
                web_search=web_search,
                deep_mode=deep_mode,
                plan_mode=plan_mode,
                bypass_cache=bypass_cache,
            )
            cache_norm_prompt = ""
            cache_scope_hash = ""
            if cache_eligible:
                cache_norm_prompt = semantic_cache.normalize_prompt(raw_prompt)
                system_basis = (
                    prompt_text.replace(raw_prompt, "", 1) if raw_prompt else prompt_text
                )
                cache_scope_hash = semantic_cache.build_scope_hash(
                    user_id=current_user_id,
                    msg_type=msg_type,
                    provider=provider,
                    model_name=model_name or settings.GEMINI_MODEL,
                    language=language,
                    difficulty=difficulty,
                    tone=tone,
                    response_language=response_language,
                    temperature=temperature,
                    max_tokens=max_tokens,
                    pinned_memories_hash=semantic_cache.sha256_text(pinned_memories_text),
                    system_prompt_hash=semantic_cache.sha256_text(system_basis),
                )
                cached_entry = await semantic_cache.lookup(
                    normalized_prompt=cache_norm_prompt,
                    scope_hash=cache_scope_hash,
                    user_id=current_user_id,
                )
                if cached_entry is not None:
                    cached_text = cached_entry["text"]
                    cached_model = cached_entry.get("model_name") or model_name or settings.GEMINI_MODEL
                    root_span.set_attribute("cache.hit", True)
                    root_span.set_attribute("cache.layer", cached_entry.get("layer", "unknown"))
                    yield ServerSentEvent(data=json.dumps({"text": cached_text, "done": False}))
                    message_id = await chat_service.save_message(
                        chat_id=chat_id,
                        role="ai",
                        content=cached_text,
                        current_user_id=current_user_id,
                        msg_type=msg_type,
                        language=language,
                        model_name=cached_model,
                        file_id=file_id,
                        modes=active_modes,
                    )
                    yield ServerSentEvent(
                        event="message",
                        data=json.dumps({
                            "text": "",
                            "done": True,
                            "chat_id": chat_id,
                            "message_id": message_id,
                            "model_name": cached_model,
                            "cached": True,
                        }),
                    )
                    return

            # --- OPTIONAL LIVE WEB SEARCH (real SSE progress events) ---
            if web_search and web_search_query.strip():
                yield ServerSentEvent(data=json.dumps({
                    "type": "web_search",
                    "state": "searching",
                    "text": "",
                    "status": "Searching the web...",
                    "done": False,
                }))
                try:
                    from app.services.web_search_service import (
                        WebSearchNotConfiguredError,
                        format_web_context,
                        search_web,
                    )
                    raw_results = await search_web(web_search_query, max_results=5)
                    safe_sources = [
                        {
                            "index": idx,
                            "title": item["title"],
                            "url": item["url"],
                        }
                        for idx, item in enumerate(raw_results, start=1)
                        if str(item.get("url") or "").startswith(("http://", "https://"))
                    ]
                    if safe_sources:
                        saved_web_sources = safe_sources
                        prompt_text = prompt_text + "\n\n" + format_web_context(raw_results)
                        yield ServerSentEvent(data=json.dumps({
                            "type": "web_search",
                            "state": "done",
                            "count": len(safe_sources),
                            "sources": safe_sources,
                            "not_verified": False,
                            "text": "",
                            "status": f"Found {len(safe_sources)} source(s)",
                            "done": False,
                        }))
                    else:
                        saved_not_web_verified = True
                        prompt_text += (
                            "\n\n[Note: Live web search returned no results. "
                            "Answer using general knowledge and note that the answer is not web-verified.]"
                        )
                        yield ServerSentEvent(data=json.dumps({
                            "type": "web_search",
                            "state": "empty",
                            "count": 0,
                            "sources": [],
                            "not_verified": True,
                            "text": "",
                            "status": "No web sources found — not web-verified",
                            "done": False,
                        }))
                except WebSearchNotConfiguredError:
                    saved_not_web_verified = True
                    prompt_text += (
                        "\n\n[Note: Live web search is not configured on the server (missing TAVILY_API_KEY). "
                        "Answer using general knowledge and note that the answer is not web-verified.]"
                    )
                    yield ServerSentEvent(data=json.dumps({
                        "type": "web_search",
                        "state": "error",
                        "count": 0,
                        "sources": [],
                        "not_verified": True,
                        "text": "",
                        "status": "Web search unavailable — not web-verified",
                        "done": False,
                    }))
                except Exception as wex:
                    saved_not_web_verified = True
                    logger.warning("Tavily web search skipped for chat %s: %s", chat_id, wex)
                    prompt_text += (
                        "\n\n[Note: Live web search failed or timed out. "
                        "Answer using general knowledge and clearly note that the answer is not web-verified.]"
                    )
                    yield ServerSentEvent(data=json.dumps({
                        "type": "web_search",
                        "state": "error",
                        "count": 0,
                        "sources": [],
                        "not_verified": True,
                        "text": "",
                        "status": "Web search failed — not web-verified",
                        "done": False,
                    }))

            # --- PHASE 1: Complexity Routing + Primary Request ---
            route_decision = None
            active_provider = provider
            if provider in ("gemini", "local") and not deep_mode:
                route_decision = task_router.route(
                    prompt_text,
                    history=history,
                    msg_type=msg_type,
                    plan_mode=plan_mode,
                    deep_mode=deep_mode,
                    file_ids=file_ids or ([file_id] if file_id else None),
                    force_cloud=force_cloud,
                    force_local=force_local or (provider == "local"),
                    local_enabled=settings.LOCAL_LLM_ENABLED,
                    token_threshold=settings.LOCAL_ROUTER_TOKEN_THRESHOLD,
                )
                active_provider = "local" if route_decision.target == "local" else "gemini"
                root_span.set_attribute("router.target", route_decision.target)
                root_span.set_attribute("router.reason", route_decision.reason)

            response_meta: dict = {
                "provider": active_provider,
                "model": model_name or settings.GEMINI_MODEL,
            }
            try:
                if deep_mode:
                    from app.services.orchestrator_service import orchestrator

                    yield ServerSentEvent(data=json.dumps({
                        "text": "",
                        "status": "Deploying parallel specialist agents...",
                        "done": False,
                    }))
                    response_meta["provider"] = "orchestrator"
                    event_queue: asyncio.Queue = asyncio.Queue()
                    sentinel = object()

                    async def _on_agent_event(evt: dict):
                        await event_queue.put({"kind": "event", "data": evt})

                    async def _pump_deep():
                        try:
                            async for chunk in orchestrator.stream_collaborative_response(
                                prompt=prompt_text,
                                history=history,
                                user_id=current_user_id,
                                meta_out=response_meta,
                                event_callback=_on_agent_event,
                            ):
                                await event_queue.put({"kind": "chunk", "data": chunk})
                        finally:
                            await event_queue.put(sentinel)

                    pump_task = asyncio.create_task(_pump_deep())

                    async def _deep_stream_gen():
                        try:
                            while True:
                                try:
                                    item = await asyncio.wait_for(event_queue.get(), timeout=5.0)
                                except asyncio.TimeoutError:
                                    # Keep SSE alive during parallel role waits / synthesis.
                                    yield {
                                        "kind": "event",
                                        "data": {"type": "ping", "timestamp": time.time()},
                                    }
                                    continue
                                if item is sentinel:
                                    break
                                yield item
                            if pump_task.done() and not pump_task.cancelled():
                                exc = pump_task.exception()
                                if exc is not None:
                                    raise exc
                        finally:
                            if not pump_task.done():
                                pump_task.cancel()

                    stream = _deep_stream_gen()
                    final_model_name = settings.GEMINI_MODEL
                elif active_provider == "local":
                    yield ServerSentEvent(data=json.dumps({
                        "text": "",
                        "status": "Running on local engine...",
                        "done": False,
                    }))
                    messages = history + [{"role": "user", "content": prompt_text}]
                    stream = _stream_local_guarded(
                        messages=messages,
                        model=model_name,
                        temperature=temperature,
                        max_tokens=max_tokens,
                        meta_out=response_meta,
                        ttft_timeout_s=settings.LOCAL_LLM_TTFT_TIMEOUT_S,
                    )
                    final_model_name = model_name or settings.LOCAL_LLM_MODEL or "local-model"
                elif active_provider == "gemini":
                    contents = await _build_gemini_contents(history, prompt_text, file_id, log_vision=True)
                    stream = gemini_service.stream_generate(
                        contents,
                        model=model_name,
                        temperature=temperature,
                        max_output_tokens=max_tokens,
                        api_key=keys.get("gemini"),
                        meta_out=response_meta,
                    )
                    final_model_name = model_name or settings.GEMINI_MODEL
                elif active_provider == "openrouter":
                    model = model_name or "meta-llama/llama-3.3-70b-instruct:free"
                    messages = history + [{"role": "user", "content": prompt_text}]
                    stream = openrouter_service.stream_generate(
                        messages,
                        model=model,
                        temperature=temperature,
                        max_tokens=max_tokens,
                        api_key=keys.get("openrouter"),
                    )
                    final_model_name = model
                elif active_provider == "groq":
                    model = model_name or "qwen/qwen3.8-27b"
                    messages = history + [{"role": "user", "content": prompt_text}]
                    stream = groq_service.stream_generate(
                        messages,
                        model=model,
                        temperature=temperature,
                        max_tokens=max_tokens,
                        api_key=keys.get("groq"),
                        meta_out=response_meta,
                    )
                    final_model_name = model
                elif active_provider == "huggingface":
                    messages = history + [{"role": "user", "content": prompt_text}]
                    stream = huggingface_service.stream_generate(messages)
                    final_model_name = model_name or "mistralai/Mistral-7B-Instruct-v0.3"
                elif active_provider == "github":
                    model = model_name or "gpt-4o-mini"
                    messages = history + [{"role": "user", "content": prompt_text}]
                    stream = github_service.stream_generate(
                        messages,
                        model=model,
                        temperature=temperature,
                        max_tokens=max_tokens,
                        api_key=keys.get("github"),
                    )
                    final_model_name = model
                elif active_provider == "mistral":
                    model = model_name or "mistral-large-latest"
                    messages = history + [{"role": "user", "content": prompt_text}]
                    stream = mistral_service.stream_generate(
                        messages,
                        model=model,
                        temperature=temperature,
                        max_tokens=max_tokens,
                        api_key=keys.get("mistral"),
                    )
                    final_model_name = model
                elif active_provider == "ollama":
                    model = model_name or settings.OLLAMA_MODEL
                    messages = history + [{"role": "user", "content": prompt_text}]
                    stream = ollama_service.stream_generate(
                        messages,
                        model=model,
                        temperature=temperature,
                        max_tokens=max_tokens,
                    )
                    final_model_name = f"ollama/{model}"
                else:
                    raise ValueError(f"Unsupported provider: {active_provider}")

                try:
                    async for chunk in stream:
                        if cancel_event.is_set():
                            logger.info(f"🛑 [STREAM CONTROL] Stream cancellation triggered in primary provider for chat {chat_id}")
                            break

                        if isinstance(chunk, dict) and chunk.get("kind") == "event":
                            evt = dict(chunk.get("data") or {})
                            if evt.get("type") == "agent_status" and evt.get("role"):
                                rec = {
                                    "role": str(evt["role"]),
                                    "state": str(evt.get("state") or "waiting"),
                                }
                                if evt.get("detail"):
                                    rec["detail"] = str(evt["detail"])[:220]
                                if evt.get("error"):
                                    rec["error"] = str(evt["error"])
                                saved_agent_statuses_map[str(evt["role"])] = rec
                            evt.setdefault("text", "")
                            evt.setdefault("done", False)
                            yield ServerSentEvent(data=json.dumps(evt))
                            continue
                        if isinstance(chunk, dict) and chunk.get("kind") == "chunk":
                            chunk = chunk.get("data") or ""
                        if not chunk:
                            continue

                        if time.time() - last_heartbeat > 5.0:
                            yield ServerSentEvent(data=json.dumps({"type": "ping", "timestamp": time.time()}))
                            last_heartbeat = time.time()

                        full_response.append(chunk)
                        await _append_stream_chunk(chat_id, chunk)
                        yield ServerSentEvent(data=json.dumps({"text": chunk, "done": False}))
                finally:
                    await _close_gen(stream)

            except Exception as e:
                root_span.set_attribute("llm.failover_triggered", True)
                root_span.record_exception(e)
                if current_user_id:
                    try:
                        from app.database import get_database
                        from app.services.notification_dispatcher import emit_notification
                        fallback_label = "Groq" if active_provider == "gemini" else "cloud backup"
                        await emit_notification(
                            get_database(),
                            current_user_id,
                            title="Model failover triggered",
                            message=f"Primary provider ({active_provider}) failed; switched to {fallback_label}.",
                            channel="model_failure",
                            severity="high",
                        )
                    except Exception as n_exc:
                        logger.debug("Failover notification skipped: %s", n_exc)
                if active_provider == "gemini":
                    logger.warning(f"Primary provider (gemini) failed: {e}. Attempting failover to Groq...")
                    final_model_name = "qwen/qwen3.8-27b"
                    response_meta = {"provider": "groq", "model": final_model_name}
                    messages = history + [{"role": "user", "content": prompt_text}]
                    async def _groq_failover():
                        with llm_stage("fallback/groq"):
                            async for c in groq_service.stream_generate(
                                messages,
                                model="qwen/qwen3.8-27b",
                                temperature=temperature,
                                max_tokens=max_tokens,
                                api_key=keys.get("groq"),
                                meta_out=response_meta,
                            ):
                                yield c
                    stream = _groq_failover()
                else:
                    logger.warning(f"Primary provider ({active_provider}) failed: {e}. Escalating to Cloud API...")
                    if active_provider == "local":
                        yield ServerSentEvent(data=json.dumps({
                            "text": "",
                            "status": "Local engine unavailable; escalating to Cloud API...",
                            "done": False,
                        }))
                    stream = _stream_cloud_backup(
                        history=history,
                        prompt_text=prompt_text,
                        file_id=file_id,
                        temperature=temperature,
                        max_tokens=max_tokens,
                        keys=keys,
                        response_meta=response_meta,
                    )
                    final_model_name = settings.GEMINI_MODEL
                try:
                    async for chunk in stream:
                        if cancel_event.is_set():
                            logger.info(f"🛑 [STREAM CONTROL] Stream cancellation triggered in backup provider for chat {chat_id}")
                            break

                        if time.time() - last_heartbeat > 5.0:
                            yield ServerSentEvent(data=json.dumps({"type": "ping", "timestamp": time.time()}))
                            last_heartbeat = time.time()

                        full_response.append(chunk)
                        await _append_stream_chunk(chat_id, chunk)
                        yield ServerSentEvent(data=json.dumps({"text": chunk, "done": False}))
                finally:
                    await _close_gen(stream)

            # --- PHASE 3: Success Handling ---
            if cancel_event.is_set():
                logger.info(f"🛑 [STREAM CONTROL] Save partial generation for cancelled chat {chat_id}")
                complete_text = "".join(full_response) + "\n\n[Generation stopped by user]"
                root_span.set_attribute("llm.model_name", final_model_name)
                root_span.set_attribute("llm.output_chars", len(complete_text))
                message_id = await chat_service.save_message(
                    chat_id=chat_id,
                    role="ai",
                    content=complete_text,
                    current_user_id=current_user_id,
                    msg_type=msg_type,
                    language=language,
                    model_name=final_model_name,
                    file_id=file_id,
                )
                yield ServerSentEvent(
                    event="message",
                    data=json.dumps({
                        "text": "",
                        "done": True,
                        "chat_id": chat_id,
                        "message_id": message_id,
                        "model_name": final_model_name,
                    }),
                )
                return

            if not full_response:
                raise ValueError("No response generated from any provider")

            complete_text = "".join(full_response)
            used_provider = response_meta.get("provider", provider).upper()
            final_model_name = response_meta.get("model", final_model_name)
            total_tokens = response_meta.get("total_tokens")
            in_tokens = response_meta.get("input_tokens")
            out_tokens = response_meta.get("output_tokens")
            if total_tokens is None:
                est_in = max(1, len(prompt_text) // 4)
                est_out = max(1, len(complete_text) // 4)
                token_summary = f"{est_in + est_out} (estimated; in: ~{est_in}, out: ~{est_out})"
                usage_payload = {
                    "input_tokens": est_in,
                    "output_tokens": est_out,
                    "total_tokens": est_in + est_out,
                    "estimated": True,
                }
            else:
                token_summary = f"{total_tokens} (in: {in_tokens}, out: {out_tokens})"
                root_span.set_attribute("llm.total_tokens", total_tokens)
                usage_payload = {
                    "input_tokens": in_tokens or 0,
                    "output_tokens": out_tokens or 0,
                    "total_tokens": total_tokens,
                    "estimated": False,
                }

            logger.info(
                f"🤖 [AI RESPONSE] Provider: {used_provider} | "
                f"Model: {final_model_name} | Total Tokens: {token_summary}"
            )
            root_span.set_attribute("llm.model_name", final_model_name)
            root_span.set_attribute("llm.output_chars", len(complete_text))
            if cancel_event.is_set():
                return

            message_id = await chat_service.save_message(
                chat_id=chat_id,
                role="ai",
                content=complete_text,
                current_user_id=current_user_id,
                msg_type=msg_type,
                language=language,
                model_name=final_model_name,
                file_id=file_id,
                usage=usage_payload,
                modes=active_modes,
                sources=saved_web_sources or None,
                not_web_verified=saved_not_web_verified,
                agent_statuses=list(saved_agent_statuses_map.values()) or None,
            )

            if cache_eligible and complete_text.strip() and not cancel_event.is_set():
                await semantic_cache.store(
                    normalized_prompt=cache_norm_prompt,
                    scope_hash=cache_scope_hash,
                    user_id=current_user_id,
                    answer=complete_text,
                    model_name=final_model_name,
                )

            yield ServerSentEvent(
                event="message",
                data=json.dumps({
                    "text": "",
                    "done": True,
                    "chat_id": chat_id,
                    "message_id": message_id,
                    "model_name": final_model_name,
                }),
            )

        except Exception as e:
            root_span.record_exception(e)
            logger.error(f"LLM Gateway Error: {e}")
            error_msg = "AI can't generate answer, please try later"

            # Save partial response only if not explicitly cancelled (e.g. edit/unsend)
            if full_response and not cancel_event.is_set():
                try:
                    complete_text = "".join(full_response) + f"\n\n[STREAM INTERRUPTED: {e}]"
                    await chat_service.save_message(
                        chat_id=chat_id,
                        role="ai",
                        content=complete_text,
                        current_user_id=current_user_id,
                        msg_type=msg_type,
                        language=language,
                        model_name=final_model_name,
                        file_id=file_id,
                    )
                except Exception as save_exc:
                    logger.warning("Failed to persist interrupted stream for chat %s: %s", chat_id, save_exc)

            yield ServerSentEvent(data=json.dumps({"text": error_msg, "done": False}))
            yield ServerSentEvent(
                event="message",
                data=json.dumps({
                    "text": "",
                    "done": True,
                    "chat_id": chat_id,
                    "error": error_msg,
                }),
            )
        finally:
            active_streams.pop(chat_id, None)
            await _notify_stream_listeners(chat_id)
            if chat_id in stream_buffers and not cancel_event.is_set():
                asyncio.create_task(_delayed_buffer_cleanup(chat_id))
            else:
                stream_conditions.pop(chat_id, None)

async def generate_with_failover(
    prompt_text: str,
    *,
    preferred_provider: str = "gemini",
    model_name: Optional[str] = None,
) -> str:
    """Non-streaming generation with automatic provider failover (Gemini -> Groq -> OpenRouter)."""
    providers = [preferred_provider]
    for fallback in ("gemini", "groq", "openrouter"):
        if fallback not in providers:
            providers.append(fallback)

    last_err: Optional[Exception] = None
    with llm_request_scope(stage="generate"):
        for prov in providers:
            try:
                stage_label = "generate" if prov == preferred_provider else f"fallback/{prov}"
                with llm_stage(stage_label):
                    if prov == "gemini":
                        res = await gemini_service.generate(
                            [{"role": "user", "parts": [{"text": prompt_text}]}],
                            model=model_name if prov == preferred_provider else None,
                        )
                    elif prov == "groq":
                        res = await groq_service.generate(
                            [{"role": "user", "content": prompt_text}],
                            model=model_name if prov == preferred_provider else None,
                        )
                    elif prov == "openrouter":
                        res = await openrouter_service.generate(
                            [{"role": "user", "content": prompt_text}],
                            model=model_name if prov == preferred_provider else None,
                        )
                    else:
                        continue
                if res and res.strip() and not res.lstrip().startswith(("[Error:", "Error:")):
                    return res
                last_err = RuntimeError(res or f"Empty response from {prov}")
            except Exception as exc:
                last_err = exc
                logger.warning(f"generate_with_failover: {prov} failed: {exc}")
    raise RuntimeError(f"All providers failed: {last_err}")


async def _delayed_buffer_cleanup(chat_id: str, delay: int = 300):
    await asyncio.sleep(delay)
    if chat_id not in active_streams:
        stream_buffers.pop(chat_id, None)
        stream_conditions.pop(chat_id, None)

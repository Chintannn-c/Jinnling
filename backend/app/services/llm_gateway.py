import json
import logging
from typing import AsyncGenerator, List, Dict, Optional
from sse_starlette.sse import ServerSentEvent
from app.services import (
    chat_service,
    gemini_service,
    groq_service,
    openrouter_service,
)
from app.services.local_inference_provider import local_inference_provider
from app.services.routing import task_router
from app.config import get_settings
from app.services.tracing_service import trace_span
from app.services.llm_logger import llm_request_scope, llm_stage
from app.services.provider_limits import (
    ProviderRateLimitError,
    agent_quota_store,
    build_agent_status,
    get_unlocked_model_options,
    is_model_unavailable,
    mark_model_unavailable,
)
from app.services.subscriptions import (
    get_model_weight,
    get_plan_monthly_limit,
    get_plan_token_limit,
    get_user_subscription,
    is_model_allowed_for_plan,
    required_plan_for_model,
)

import asyncio
import time
from datetime import datetime, timezone

logger = logging.getLogger(__name__)

# Registry to track active generation loops for interrupt signaling (cross-device support)
active_streams: Dict[str, asyncio.Event] = {}
# Events cancelled by edit/unsend: abort cleanly without saving a partial reply.
_discard_on_cancel: set[asyncio.Event] = set()

# Stream Recovery Buffer: chat_id -> List[str]
# Stores the ongoing generation so a dropped connection can resume & tail live.
stream_buffers: Dict[str, List[str]] = {}
stream_conditions: Dict[str, asyncio.Condition] = {}

STREAM_CANCEL_CHANNEL = "stream:cancel"


async def _wait_or_cancel(cancel_event: asyncio.Event, timeout_s: float) -> bool:
    """Sleep up to timeout_s via asyncio.sleep, returning True immediately if cancel_event fires."""
    if cancel_event.is_set():
        return True
    sleep_task = asyncio.create_task(asyncio.sleep(timeout_s))
    cancel_task = asyncio.create_task(cancel_event.wait())
    done, pending = await asyncio.wait(
        {sleep_task, cancel_task}, return_when=asyncio.FIRST_COMPLETED
    )
    for task in pending:
        task.cancel()
    return cancel_event.is_set()


async def _notify_stream_listeners(chat_id: str) -> None:
    cond = stream_conditions.get(chat_id)
    if cond is not None:
        async with cond:
            cond.notify_all()


_STREAM_REDIS_TTL_S = 600


def _stream_redis():
    try:
        from app.services.redis_service import redis_service
        return redis_service._redis
    except Exception:
        return None


async def _append_stream_chunk(chat_id: str, chunk: str) -> None:
    buf = stream_buffers.get(chat_id)
    if buf is not None and len(buf) < 4000:
        buf.append(chunk)
        r = _stream_redis()
        if r is not None:
            try:
                key = f"stream:chunks:{chat_id}"
                await r.rpush(key, chunk)
                await r.expire(key, _STREAM_REDIS_TTL_S)
            except Exception as exc:
                logger.debug("Redis stream chunk push failed for %s: %s", chat_id, exc)
    await _notify_stream_listeners(chat_id)


async def _close_gen(gen) -> None:
    """Explicitly close an async generator so upstream HTTP streams abort immediately."""
    aclose = getattr(gen, "aclose", None)
    if aclose is not None:
        try:
            await aclose()
        except Exception as exc:
            logger.debug("Stream generator aclose warning: %s", exc)


async def cancel_stream(chat_id: str, *, discard_partial: bool = False) -> bool:
    """Cancel an active stream locally and broadcast cancellation via Redis Pub/Sub for multi-worker setups."""
    local_hit = False
    ev = active_streams.get(chat_id)
    if ev is not None:
        if discard_partial:
            _discard_on_cancel.add(ev)
        ev.set()
        local_hit = True
    try:
        from app.services.redis_service import redis_service
        if redis_service._redis is not None:
            payload = {"type": "stream_cancel", "chat_id": chat_id}
            if discard_partial:
                payload["discard_partial"] = True
            await redis_service.publish(STREAM_CANCEL_CHANNEL, payload)
    except Exception as exc:
        logger.warning("Redis stream cancel publish failed for %s: %s", chat_id, exc)
    return local_hit

async def _build_gemini_contents(
    history: List[Dict],
    prompt_text: str,
    file_id: Optional[str],
    log_vision: bool = False,
    owner_user_id: Optional[str] = None,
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
        if owner_user_id and meta and meta.get("user_id") != owner_user_id:
            logger.warning("Blocked cross-user file_id %s attachment in vision loader", file_id)
            meta = None
        if meta and meta.get("mime_type", "").startswith("image/"):
            import os

            file_path = meta.get("file_path") or ""
            if await asyncio.to_thread(os.path.exists, file_path):
                try:
                    def _read_bytes(p: str) -> bytes:
                        with open(p, "rb") as img_f:
                            return img_f.read()

                    img_data = await asyncio.to_thread(_read_bytes, file_path)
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


def _compute_retry_after_seconds(next_refresh_at: Optional[str]) -> Optional[int]:
    if not next_refresh_at:
        return None
    try:
        target = datetime.fromisoformat(next_refresh_at).timestamp()
        return max(1, int(round(target - time.time())))
    except Exception:
        return None


def _build_agent_status_snapshot(
    settings,
    user_id: str = "",
    *,
    plan: str = "free",
    subscription: Optional[dict] = None,
) -> dict:
    try:
        return build_agent_status(
            user_id,
            settings,
            quota_store=agent_quota_store,
            plan=plan,
            subscription=subscription,
        )
    except Exception as exc:
        logger.debug("Agent status snapshot failed: %s", exc)
        return {}


def _retry_after_cap(err: Exception) -> float:
    """Cap Retry-After sleep at 10s so SSE streams stay responsive."""
    raw = getattr(err, "retry_after_seconds", None)
    try:
        return min(max(0.0, float(raw if raw is not None else 1.0)), 10.0)
    except (TypeError, ValueError):
        return 1.0


async def _stream_cloud_provider(
    prov: str,
    *,
    history: List[Dict],
    prompt_text: str,
    file_id: Optional[str],
    model_name: Optional[str],
    temperature: Optional[float],
    max_tokens: Optional[int],
    keys: Dict[str, str],
    response_meta: dict,
) -> AsyncGenerator[str, None]:
    settings = get_settings()
    if prov == "gemini":
        contents = await _build_gemini_contents(history, prompt_text, file_id, log_vision=True)
        resolved_model = model_name or settings.GEMINI_MODEL
        response_meta["provider"] = "gemini"
        response_meta["model"] = resolved_model
        async for chunk in gemini_service.stream_generate(
            contents,
            model=model_name,
            temperature=temperature,
            max_output_tokens=max_tokens,
            api_key=keys.get("gemini"),
            meta_out=response_meta,
        ):
            yield chunk
        return

    if prov == "openrouter":
        resolved_model = model_name or settings.OPENROUTER_MODEL
        response_meta["provider"] = "openrouter"
        response_meta["model"] = resolved_model
        messages = history + [{"role": "user", "content": prompt_text}]
        async for chunk in openrouter_service.stream_generate(
            messages,
            model=resolved_model,
            temperature=temperature,
            max_tokens=max_tokens,
            api_key=keys.get("openrouter"),
            meta_out=response_meta,
            raise_on_error=True,
        ):
            yield chunk
        return

    resolved_model = model_name or settings.GROQ_MODEL
    response_meta["provider"] = "groq"
    response_meta["model"] = resolved_model
    messages = history + [{"role": "user", "content": prompt_text}]
    async for chunk in groq_service.stream_generate(
        messages,
        model=resolved_model,
        temperature=temperature,
        max_tokens=max_tokens,
        api_key=keys.get("groq"),
        meta_out=response_meta,
        raise_on_error=True,
    ):
        yield chunk


async def _stream_cloud_backup(
    history: List[Dict],
    prompt_text: str,
    file_id: Optional[str],
    temperature: Optional[float],
    max_tokens: Optional[int],
    keys: Dict[str, str],
    response_meta: dict,
    *,
    preferred: str = "gemini",
    plan: str = "free",
    exclude_models: Optional[set[str]] = None,
) -> AsyncGenerator[str, None]:
    """Route across unlocked, available models only (429: wait Retry-After + retry once; 404: mark unavailable)."""
    settings = get_settings()
    excluded = exclude_models or set()
    options = [
        o for o in get_unlocked_model_options(settings, plan=plan, include_frontier=False)
        if o["model"] not in excluded
    ]
    options.sort(key=lambda o: 0 if o["provider"] == preferred else 1)
    last_err: Optional[Exception] = None
    for idx, opt in enumerate(options):
        prov, mod = opt["provider"], opt["model"]
        stage_label = f"fallback/{prov}" if idx > 0 or preferred == "local" else prov
        for attempt in range(2):
            emitted = False
            try:
                with llm_stage(stage_label):
                    async for chunk in _stream_cloud_provider(
                        prov,
                        history=history,
                        prompt_text=prompt_text,
                        file_id=file_id,
                        model_name=mod,
                        temperature=temperature,
                        max_tokens=max_tokens,
                        keys=keys,
                        response_meta=response_meta,
                    ):
                        emitted = True
                        yield chunk
                return
            except Exception as err:
                last_err = err
                if emitted:
                    raise
                if getattr(err, "status_code", None) == 404:
                    mark_model_unavailable(mod, "HTTP 404 Not Found")
                    break
                if isinstance(err, ProviderRateLimitError) and attempt == 0:
                    await asyncio.sleep(_retry_after_cap(err))
                    continue
                logger.warning("Cloud model %s (%s) failed (%s); trying next unlocked model...", mod, prov, err)
                break
    if last_err is not None:
        raise last_err
    raise RuntimeError("No unlocked cloud models available")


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
    quota_reservation=None,
    user_message_id: Optional[str] = None,
    user_sub: Optional[dict] = None,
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
    quota_used_model = False
    quota_actual_tokens: Optional[int] = None
    saved_ai_message = False
    saved_web_sources: list[dict] = []
    saved_not_web_verified = False
    saved_agent_statuses_map: dict[str, dict] = {}
    settings = get_settings()
    user_sub = user_sub if user_sub is not None else await get_user_subscription(current_user_id, settings=settings)
    user_plan = user_sub["plan"]
    user_tok_limit = get_plan_token_limit(user_plan, settings)
    user_monthly_limit = get_plan_monthly_limit(user_plan, settings)
    billing_model_name = (model_name or "").strip() if (model_name and not deep_mode) else ""

    def _settle_quota(actual_tokens: Optional[int], used_model: bool):
        if actual_tokens is not None and used_model:
            w = max(
                get_model_weight(billing_model_name, settings),
                get_model_weight(final_model_name, settings),
            )
            actual_tokens = int(
                round(
                    actual_tokens
                    * w
                    * (settings.AGENT_DEEP_TOKEN_MULTIPLIER if deep_mode else 1.0)
                )
            )
        return agent_quota_store.settle(
            quota_reservation,
            actual_tokens=actual_tokens,
            used_model=used_model,
            tok_limit=user_tok_limit,
            window_hours=settings.AGENT_WINDOW_HOURS,
            deep_min_tokens=settings.AGENT_DEEP_MIN_TOKENS,
            monthly_limit=user_monthly_limit,
        )
    keys = {
        str(k).lower(): str(v).strip()
        for k, v in (custom_api_keys or {}).items()
        if v and str(v).strip()
    }

    # Hydrate active user settings via shared helper
    from app.services.pg_settings import apply_user_settings
    prompt_text, temperature, max_tokens, pinned_memories_text = await apply_user_settings(
        prompt_text,
        current_user_id,
        chat_id,
        temperature=temperature,
        max_tokens=max_tokens,
    )

    if quota_reservation is not None:
        max_tokens = min(
            int(max_tokens) if max_tokens is not None else quota_reservation.capped_max_tokens,
            quota_reservation.capped_max_tokens,
        )

    cancel_event = asyncio.Event()
    active_streams[chat_id] = cancel_event
    stream_buffers[chat_id] = []
    stream_conditions[chat_id] = asyncio.Condition()
    r = _stream_redis()
    if r is not None:
        try:
            await r.delete(f"stream:chunks:{chat_id}")
            await r.set(f"stream:active:{chat_id}", "1", ex=_STREAM_REDIS_TTL_S)
        except Exception as exc:
            logger.debug("Redis stream init failed for %s: %s", chat_id, exc)
    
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
            # Emit chat_id (and saved user_message_id) immediately so stop/edit/unsend stay in sync.
            init_evt: dict = {"text": "", "chat_id": chat_id, "status": "Retrieving prior conversation memory...", "done": False}
            if user_message_id:
                init_evt["user_message_id"] = user_message_id
            yield ServerSentEvent(data=json.dumps(init_evt))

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
                if raw_prompt and raw_prompt in prompt_text:
                    before, _, after = prompt_text.rpartition(raw_prompt)
                    system_basis = before + after
                else:
                    system_basis = prompt_text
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
                    saved_ai_message = True
                    _settle_quota(0, False)
                    yield ServerSentEvent(
                        event="message",
                        data=json.dumps({
                            "text": "",
                            "done": True,
                            "chat_id": chat_id,
                            "message_id": message_id,
                            "model_name": cached_model,
                            "cached": True,
                            "agent_status": _build_agent_status_snapshot(settings, current_user_id, plan=user_plan, subscription=user_sub),
                        }),
                    )
                    return

            # --- PREFLIGHT QUOTA CHECK (before paid web search) ---
            explicit_selection = bool(model_name and model_name.strip()) and not deep_mode
            if provider in ("gemini", "groq", "openrouter") and not force_local and not deep_mode and not explicit_selection:
                preflight_snap = _build_agent_status_snapshot(settings, current_user_id, plan=user_plan, subscription=user_sub)
                if preflight_snap.get("status") == "limit_reached":
                    _settle_quota(0, False)
                    refresh_iso = preflight_snap.get("next_refresh_at")
                    yield ServerSentEvent(
                        event="message",
                        data=json.dumps({
                            "text": "",
                            "done": True,
                            "chat_id": chat_id,
                            "error": "Limit reached",
                            "limit_reached": True,
                            "next_refresh_at": refresh_iso,
                            "retry_after_seconds": _compute_retry_after_seconds(refresh_iso),
                            "agent_status": preflight_snap,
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
            if provider in ("gemini", "local") and not deep_mode and not explicit_selection:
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

            if explicit_selection and model_name:
                if not is_model_allowed_for_plan(model_name, user_plan, settings):
                    req_plan = required_plan_for_model(model_name, settings)
                    _settle_quota(0, False)
                    yield ServerSentEvent(
                        event="message",
                        data=json.dumps({
                            "text": "",
                            "done": True,
                            "chat_id": chat_id,
                            "error": f"{model_name} requires the {req_plan.title()} plan.",
                            "model_unavailable": True,
                            "locked": True,
                            "required_plan": req_plan,
                            "unavailable_model": model_name,
                            "agent_status": _build_agent_status_snapshot(settings, current_user_id, plan=user_plan, subscription=user_sub),
                        }),
                    )
                    return
                if is_model_unavailable(model_name):
                    _settle_quota(0, False)
                    yield ServerSentEvent(
                        event="message",
                        data=json.dumps({
                            "text": "",
                            "done": True,
                            "chat_id": chat_id,
                            "error": f"{model_name} is unavailable (404). Please choose another model.",
                            "model_unavailable": True,
                            "unavailable_model": model_name,
                            "agent_status": _build_agent_status_snapshot(settings, current_user_id, plan=user_plan, subscription=user_sub),
                        }),
                    )
                    return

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
                    final_model_name = "unknown"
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
                    from app.services.context_manager import ContextManager
                    from app.prompts.templates import SYSTEM_INSTRUCTION
                    trimmed_history = ContextManager.trim_history_for_model(
                        history,
                        prompt_text=prompt_text,
                        system_prompt=SYSTEM_INSTRUCTION,
                        model_name=model_name or settings.GEMINI_MODEL,
                        reserve_output_tokens=int(max_tokens or 1024),
                    )
                    contents = await _build_gemini_contents(trimmed_history, prompt_text, file_id, log_vision=True, owner_user_id=current_user_id)
                    stream = gemini_service.stream_generate(
                        contents,
                        model=model_name,
                        temperature=temperature,
                        max_output_tokens=max_tokens,
                        api_key=keys.get("gemini"),
                        meta_out=response_meta,
                    )
                    final_model_name = model_name or settings.GEMINI_MODEL
                elif active_provider == "groq":
                    from app.services.context_manager import ContextManager
                    from app.prompts.templates import SYSTEM_INSTRUCTION
                    model = model_name or settings.GROQ_MODEL
                    trimmed_history = ContextManager.trim_history_for_model(
                        history,
                        prompt_text=prompt_text,
                        system_prompt=SYSTEM_INSTRUCTION,
                        model_name=model,
                        reserve_output_tokens=int(max_tokens or 1024),
                    )
                    messages = trimmed_history + [{"role": "user", "content": prompt_text}]
                    stream = groq_service.stream_generate(
                        messages,
                        model=model,
                        temperature=temperature,
                        max_tokens=max_tokens,
                        api_key=keys.get("groq"),
                        meta_out=response_meta,
                        raise_on_error=True,
                    )
                    final_model_name = model
                elif active_provider == "openrouter":
                    from app.services.context_manager import ContextManager
                    from app.prompts.templates import SYSTEM_INSTRUCTION
                    model = model_name or settings.OPENROUTER_MODEL
                    trimmed_history = ContextManager.trim_history_for_model(
                        history,
                        prompt_text=prompt_text,
                        system_prompt=SYSTEM_INSTRUCTION,
                        model_name=model,
                        reserve_output_tokens=int(max_tokens or 1024),
                    )
                    messages = trimmed_history + [{"role": "user", "content": prompt_text}]
                    stream = openrouter_service.stream_generate(
                        messages,
                        model=model,
                        temperature=temperature,
                        max_tokens=max_tokens,
                        api_key=keys.get("openrouter"),
                        meta_out=response_meta,
                        raise_on_error=True,
                    )
                    final_model_name = model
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
                if getattr(e, "status_code", None) == 404 and model_name:
                    mark_model_unavailable(model_name, "HTTP 404 Not Found")
                if isinstance(e, ProviderRateLimitError) and not full_response and explicit_selection and model_name:
                    wait_s = _retry_after_cap(e)
                    yield ServerSentEvent(data=json.dumps({
                        "text": "",
                        "status": f"Rate limited on {model_name}; retrying in {int(round(wait_s))}s...",
                        "done": False,
                    }))
                    await _wait_or_cancel(cancel_event, wait_s)
                    if cancel_event.is_set():
                        return
                    try:
                        async for chunk in _stream_cloud_provider(
                            active_provider,
                            history=history,
                            prompt_text=prompt_text,
                            file_id=file_id,
                            model_name=model_name,
                            temperature=temperature,
                            max_tokens=max_tokens,
                            keys=keys,
                            response_meta=response_meta,
                        ):
                            if cancel_event.is_set():
                                break
                            full_response.append(chunk)
                            await _append_stream_chunk(chat_id, chunk)
                            yield ServerSentEvent(data=json.dumps({"text": chunk, "done": False}))
                    except Exception as retry_err:
                        if getattr(retry_err, "status_code", None) == 404:
                            mark_model_unavailable(model_name, "HTTP 404 Not Found")
                        e = retry_err
                if not full_response and explicit_selection and not isinstance(e, ProviderRateLimitError):
                    # Non-429 explicit failure: never switch silently — report unavailable and let user pick.
                    _settle_quota(0, False)
                    unavail_msg = f"{model_name} is unavailable right now. Please choose another model."
                    yield ServerSentEvent(
                        event="message",
                        data=json.dumps({
                            "text": "",
                            "done": True,
                            "chat_id": chat_id,
                            "error": unavail_msg,
                            "model_unavailable": True,
                            "unavailable_model": model_name,
                            "agent_status": _build_agent_status_snapshot(settings, current_user_id, plan=user_plan, subscription=user_sub),
                        }),
                    )
                    return
                if deep_mode and not full_response:
                    raise
                if not full_response:
                    if current_user_id:
                        try:
                            from app.database import get_database
                            from app.services.notification_dispatcher import emit_notification
                            await emit_notification(
                                get_database(),
                                current_user_id,
                                title="Model failover triggered",
                                message=f"Primary provider ({active_provider}) failed; switched to another unlocked model.",
                                channel="model_failure",
                                severity="high",
                            )
                        except Exception as n_exc:
                            logger.debug("Failover notification skipped: %s", n_exc)
                    if isinstance(e, ProviderRateLimitError):
                        if not explicit_selection:
                            wait_s = _retry_after_cap(e)
                            yield ServerSentEvent(data=json.dumps({
                                "text": "",
                                "status": f"Rate limited on {active_provider}; retrying once, then switching to another unlocked model...",
                                "done": False,
                            }))
                            await _wait_or_cancel(cancel_event, wait_s)
                            if cancel_event.is_set():
                                return
                        else:
                            yield ServerSentEvent(data=json.dumps({
                                "text": "",
                                "status": f"Rate limited on {model_name} after retry; switching to another unlocked model.",
                                "done": False,
                            }))
                    elif active_provider == "local":
                        yield ServerSentEvent(data=json.dumps({
                            "text": "",
                            "status": "Local engine unavailable; escalating to Cloud API...",
                            "done": False,
                        }))
                    else:
                        yield ServerSentEvent(data=json.dumps({
                            "text": "",
                            "status": f"Switched from {active_provider} to another unlocked model.",
                            "done": False,
                        }))
                    excluded = {model_name} if (model_name and (getattr(e, "status_code", None) == 404 or isinstance(e, ProviderRateLimitError))) else None
                    stream = _stream_cloud_backup(
                        history=history,
                        prompt_text=prompt_text,
                        file_id=file_id,
                        temperature=temperature,
                        max_tokens=max_tokens,
                        keys=keys,
                        response_meta=response_meta,
                        preferred=active_provider,
                        plan=user_plan,
                        exclude_models=excluded,
                    )
                    billing_model_name = ""
                    final_model_name = "unknown"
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
                if cancel_event in _discard_on_cancel:
                    logger.info(f"🛑 [STREAM CONTROL] Discard cancelled stream (edit/unsend) for chat {chat_id}")
                    return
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
                saved_ai_message = True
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
                history_chars = sum(len(str(m.get("content", ""))) for m in (history or []))
                est_in = max(1, (len(prompt_text) + history_chars) // 4)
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
            if response_meta.get("est_cost_usd") is not None:
                usage_payload["est_cost_usd"] = float(response_meta["est_cost_usd"])
            if user_sub.get("is_developer") or user_plan == "developer":
                usage_payload["is_developer"] = True
                usage_payload["exclude_from_revenue"] = True
                usage_payload["exclude_from_free_budget"] = True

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
            saved_ai_message = True

            if cache_eligible and complete_text.strip() and not cancel_event.is_set():
                await semantic_cache.store(
                    normalized_prompt=cache_norm_prompt,
                    scope_hash=cache_scope_hash,
                    user_id=current_user_id,
                    answer=complete_text,
                    model_name=final_model_name,
                )

            _settle_quota(int(usage_payload["total_tokens"]), True)
            agent_snap = _build_agent_status_snapshot(settings, current_user_id, plan=user_plan, subscription=user_sub)
            yield ServerSentEvent(
                event="message",
                data=json.dumps({
                    "text": "",
                    "done": True,
                    "chat_id": chat_id,
                    "message_id": message_id,
                    "model_name": final_model_name,
                    "agent_status": agent_snap,
                }),
            )

        except Exception as e:
            root_span.record_exception(e)
            logger.error(f"LLM Gateway Error: {e}")
            if full_response:
                quota_used_model = True
                quota_actual_tokens = max(1, (len(prompt_text) + sum(len(c) for c in full_response)) // 4)
            _settle_quota(quota_actual_tokens, quota_used_model)
            agent_snap = _build_agent_status_snapshot(settings, current_user_id, plan=user_plan, subscription=user_sub)
            is_limit_reached = (
                isinstance(e, ProviderRateLimitError)
                and agent_snap.get("status") == "limit_reached"
            ) or (
                not full_response and agent_snap.get("status") == "limit_reached"
            )
            error_msg = "Limit reached" if is_limit_reached else "AI can't generate answer, please try later"

            # Save partial response only if not explicitly cancelled (e.g. edit/unsend)
            if full_response and not cancel_event.is_set():
                try:
                    complete_text = "".join(full_response) + "\n\n[STREAM INTERRUPTED]"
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
                    saved_ai_message = True
                except Exception as save_exc:
                    logger.warning("Failed to persist interrupted stream for chat %s: %s", chat_id, save_exc)

            done_payload: dict = {
                "text": "",
                "done": True,
                "chat_id": chat_id,
                "error": error_msg,
                "agent_status": agent_snap,
            }
            if is_limit_reached:
                refresh_iso = agent_snap.get("next_refresh_at")
                done_payload["limit_reached"] = True
                done_payload["next_refresh_at"] = refresh_iso
                done_payload["retry_after_seconds"] = _compute_retry_after_seconds(refresh_iso)
            else:
                yield ServerSentEvent(data=json.dumps({"text": error_msg, "done": False}))
            yield ServerSentEvent(
                event="message",
                data=json.dumps(done_payload),
            )
        finally:
            if full_response and not saved_ai_message and not cancel_event.is_set():
                try:
                    asyncio.create_task(
                        chat_service.save_message(
                            chat_id=chat_id,
                            role="ai",
                            content="".join(full_response),
                            current_user_id=current_user_id,
                            msg_type=msg_type,
                            language=language,
                            model_name=final_model_name,
                            file_id=file_id,
                            modes=active_modes,
                            sources=saved_web_sources or None,
                            not_web_verified=saved_not_web_verified,
                            agent_statuses=list(saved_agent_statuses_map.values()) or None,
                        )
                    )
                except RuntimeError as save_exc:
                    logger.debug("Skipped partial save for %s: %s", chat_id, save_exc)
            if quota_reservation is not None and not quota_reservation.settled:
                reported_tok = response_meta.get("total_tokens")
                if reported_tok is not None and int(reported_tok) > 0:
                    _settle_quota(int(reported_tok), True)
                elif full_response:
                    partial_tok = max(
                        1, (len(prompt_text) + sum(len(c) for c in full_response)) // 4
                    )
                    _settle_quota(partial_tok, True)
                else:
                    _settle_quota(0, False)
            _discard_on_cancel.discard(cancel_event)
            is_current = active_streams.get(chat_id) is cancel_event
            if is_current:
                active_streams.pop(chat_id, None)
                r = _stream_redis()
                if r is not None:
                    try:
                        await r.delete(f"stream:active:{chat_id}")
                        if cancel_event.is_set():
                            await r.delete(f"stream:chunks:{chat_id}")
                    except Exception as exc:
                        logger.debug("Redis stream finish failed for %s: %s", chat_id, exc)
            await _notify_stream_listeners(chat_id)
            if is_current:
                if chat_id in stream_buffers and not cancel_event.is_set():
                    asyncio.create_task(_delayed_buffer_cleanup(chat_id))
                else:
                    stream_buffers.pop(chat_id, None)
                    stream_conditions.pop(chat_id, None)

async def generate_with_failover(
    prompt_text: str,
    *,
    preferred_provider: str = "gemini",
    model_name: Optional[str] = None,
    user_id: str = "",
    plan: Optional[str] = None,
) -> str:
    """Non-streaming generation using only unlocked, available models."""
    settings = get_settings()
    effective_plan = plan if plan is not None else (await get_user_subscription(user_id, settings=settings))["plan"]
    options = get_unlocked_model_options(settings, plan=effective_plan, include_frontier=False)
    options.sort(key=lambda o: (0 if o["provider"] == preferred_provider else 1, 0 if model_name and o["model"] == model_name else 1))

    last_err: Optional[Exception] = None
    with llm_request_scope(stage="generate"):
        for opt in options:
            prov, mod = opt["provider"], opt["model"]
            stage_label = "generate" if prov == preferred_provider else f"fallback/{prov}"
            for attempt in range(2):
                try:
                    with llm_stage(stage_label):
                        if prov == "gemini":
                            res = await gemini_service.generate(
                                [{"role": "user", "parts": [{"text": prompt_text}]}],
                                model=mod,
                            )
                        elif prov == "groq":
                            res = await groq_service.generate(
                                [{"role": "user", "content": prompt_text}],
                                model=mod,
                            )
                        elif prov == "openrouter":
                            res = await openrouter_service.generate(
                                [{"role": "user", "content": prompt_text}],
                                model=mod,
                            )
                        else:
                            continue
                    if res and res.strip() and not res.lstrip().startswith(("[Error:", "Error:")):
                        return res
                    if res and "404" in res:
                        mark_model_unavailable(mod, "HTTP 404 Not Found")
                        last_err = RuntimeError(res)
                        break
                    if res and "429" in res and attempt == 0:
                        await asyncio.sleep(1.0)
                        continue
                    last_err = RuntimeError(res or f"Empty response from {prov}")
                    break
                except Exception as exc:
                    if getattr(exc, "status_code", None) == 404:
                        mark_model_unavailable(mod, "HTTP 404 Not Found")
                        last_err = exc
                        break
                    if isinstance(exc, ProviderRateLimitError) and attempt == 0:
                        await asyncio.sleep(_retry_after_cap(exc))
                        continue
                    last_err = exc
                    logger.warning(f"generate_with_failover: {prov}/{mod} failed: {exc}")
                    break
    raise RuntimeError(f"All unlocked providers failed: {last_err}")


async def _delayed_buffer_cleanup(chat_id: str, delay: int = 300):
    await asyncio.sleep(delay)
    if chat_id not in active_streams:
        stream_buffers.pop(chat_id, None)
        stream_conditions.pop(chat_id, None)

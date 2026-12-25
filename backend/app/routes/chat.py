import json
import logging
import asyncio
from fastapi import APIRouter, HTTPException, Depends, BackgroundTasks
from fastapi.responses import JSONResponse
from pydantic import BaseModel, Field
from sse_starlette.sse import EventSourceResponse, ServerSentEvent
from app.config import get_settings
from app.models.requests import GenerateRequest, DebugRequest, ExplainRequest, StreamRequest, StopGenerationRequest, SearchRequest, TransformRequest
from app.models.responses import ChatResponse
from app.services import chat_service, file_service, ai_service as gemini_service, groq_service, orchestrator_service
from app.services.provider_limits import (
    agent_quota_store,
    build_agent_status,
    reserve_quota_or_429 as _reserve_quota_or_429,
    settle_quota as _settle_quota,
)
from app.services.subscriptions import (
    get_model_weight,
    get_plan_monthly_limit,
    get_plan_token_limit,
    get_user_subscription,
    is_model_allowed_for_plan,
    required_plan_for_model,
)
from app.services.socket_manager import manager as socket_manager
from app.prompts.templates import build_prompt
from app.routes.deps import get_current_user_id
from app.services.llm_gateway import cancel_stream

logger = logging.getLogger(__name__)
router = APIRouter(prefix="/api", tags=["chat"])

from fastapi import Request
from app.limiter import limiter

@router.post("/chat/stop")
@limiter.limit("20/minute")
async def stop_generation(request: Request, body_req: StopGenerationRequest, current_user_id: str = Depends(get_current_user_id)):
    """Triggers cancellation of an active inference stream by setting its asyncio.Event flag."""
    chat_id = body_req.chat_id
    
    # SECURITY FIX: Ensure the user actually owns the chat before terminating it
    if not await chat_service.is_chat_owner(chat_id, current_user_id):
        logger.warning(f"IDOR Attempt: User {current_user_id} tried to stop chat {chat_id}")
        raise HTTPException(status_code=403, detail="Not authorized to stop this chat")
        
    cancelled_local = await cancel_stream(chat_id)
    if cancelled_local:
        logger.info(f"🛑 [STREAM CONTROL] Stop event triggered for chat {chat_id} by user {current_user_id}")
        return {"status": "success", "message": "Termination signal sent to inference pipeline."}
    return {"status": "success", "message": "No local active stream found; stop signal broadcast if multi-worker."}

@router.post("/search")
@limiter.limit("30/minute")
async def workspace_search(request: Request, body_req: SearchRequest, current_user_id: str = Depends(get_current_user_id)):
    """Semantic workspace search using ChromaDB vector index."""
    from app.services.indexer_service import indexer
    results = await indexer.search_context(body_req.query, limit=body_req.limit or 10, user_id=current_user_id)
    return {"results": results, "query": body_req.query}

async def _build_file_context(file_ids: list[str] | None, current_user_id: str, prompt_text: str = "") -> str:
    """Validate and extract document contents to inject into system/user prompts."""
    file_context = ""
    if file_ids:
        logger.info(f"📁 [FILE INJECTION] Processing {len(file_ids)} files for user {current_user_id}")
        meta_by_id: dict[str, dict] = {}
        try:
            from app.database import get_database
            db = get_database()
            if db is not None and hasattr(db, "files") and hasattr(db.files, "find"):
                async for doc in db.files.find({"file_id": {"$in": list(dict.fromkeys(file_ids))}}):
                    if doc.get("file_id"):
                        meta_by_id[doc["file_id"]] = doc
        except Exception:
            meta_by_id = {}
        for fid in file_ids:
            meta = meta_by_id.get(fid)
            if meta is None:
                meta = await chat_service.get_file_metadata(fid)
            if not meta:
                raise HTTPException(
                    status_code=400,
                    detail=f"Document failed to attach to AI context: File '{fid}' not found in registry."
                )
            if meta["user_id"] != current_user_id:
                raise HTTPException(
                    status_code=403,
                    detail=f"Document failed to attach to AI context: Access denied for file '{meta['file_name']}'."
                )
            if meta.get("status", "safe") not in {"safe", "ready"}:
                raise HTTPException(
                    status_code=409,
                    detail=f"Document '{meta['file_name']}' is not available because its security status is '{meta.get('status')}'."
                )
            try:
                if meta.get("mime_type", "").startswith("image/"):
                    logger.info(f"📸 [FILE INJECTION] Found image file attachment: '{meta['file_name']}'")
                    file_context += f"\n\n--- SCREENSHOT ATTACHED: {meta['file_name']} ---\n[Image will be processed by vision model]\n"
                    continue

                # Always extract readable text first (handles PDF, DOCX, OCR, and code/text)
                content = await file_service.read_file_content(meta["file_path"])
                MAX_DIRECT_CHARS = 12000

                # For long documents, retrieve the most relevant indexed chunks for the user's prompt
                if prompt_text and len(content) > MAX_DIRECT_CHARS:
                    from app.services.indexer_service import indexer
                    chunks = await indexer.search_file_context(
                        query=prompt_text,
                        user_id=current_user_id,
                        file_id=fid,
                        limit=6,
                    )
                    if chunks:
                        logger.info(
                            f"🔍 [FILE INJECTION] Injected {len(chunks)} semantic chunks from '{meta['file_name']}'"
                        )
                        content = "\n\n---\n\n".join(c["content"] for c in chunks)
                        if len(content) > MAX_DIRECT_CHARS:
                            content = content[:MAX_DIRECT_CHARS] + "\n...[Content truncated for token limits]..."
                    else:
                        content = content[:MAX_DIRECT_CHARS] + "\n...[Content truncated for token limits]..."

                from app.services.tool_registry import fence_untrusted_data
                fenced = fence_untrusted_data(f"attached_file:{meta['file_name']}", content)
                file_context += f"\n\n--- FILE ATTACHED: {meta['file_name']} ---\n{fenced}\n"
                logger.info(f"✅ [FILE INJECTION] Appended {len(content)} chars from '{meta['file_name']}'")
            except Exception as fe:
                logger.error(f"❌ [FILE INJECTION] Failed to read {meta['file_name']}: {fe}")
                raise HTTPException(
                    status_code=500,
                    detail=f"Document failed to attach to AI context: Failed to read content of file '{meta['file_name']}'."
                )
    return file_context

async def _apply_user_settings(prompt_text: str, current_user_id: str, chat_id: str | None = None) -> tuple[str, float | None, int | None]:
    """Hydrate prompt text and model parameters via the shared settings helper."""
    from app.services.pg_settings import apply_user_settings
    out_prompt, temperature, max_tokens, _ = await apply_user_settings(prompt_text, current_user_id, chat_id)
    return out_prompt, temperature, max_tokens


@router.post("/generate", response_model=ChatResponse)
async def generate_code(request: GenerateRequest, current_user_id: str = Depends(get_current_user_id)):
    """Generate code (non-streaming). Returns complete response."""
    try:
        try:
            chat_id = await chat_service.ensure_chat(current_user_id, request.chat_id, request.prompt)
        except PermissionError:
            raise HTTPException(status_code=403, detail="Not authorized to access this chat")

        # Load prior chat history BEFORE saving current message (and count it in quota).
        history = await chat_service.get_chat_context(chat_id, max_messages=10) if request.chat_id else []

        # SECURITY FIX: Pass current_user_id for ownership verification
        fid = request.file_ids[0] if request.file_ids else None
        await chat_service.save_message(
            chat_id=chat_id,
            role="user",
            content=request.prompt,
            current_user_id=current_user_id,
            msg_type="generate",
            language=request.language,
            file_id=fid,
        )

        file_context = await _build_file_context(request.file_ids, current_user_id, request.prompt)
        prompt_text = build_prompt(
            prompt=request.prompt + file_context,
            language=request.language,
            difficulty=request.difficulty,
            type="generate",
            tone=request.tone,
            response_language=request.response_language,
        )
        prompt_text, temperature, max_tokens = await _apply_user_settings(prompt_text, current_user_id, chat_id)
        from app.services.context_manager import ContextManager
        from app.prompts.templates import SYSTEM_INSTRUCTION
        trimmed_history = ContextManager.trim_history_for_model(
            history,
            prompt_text=prompt_text,
            system_prompt=SYSTEM_INSTRUCTION,
            model_name=get_settings().GEMINI_MODEL,
            reserve_output_tokens=int(max_tokens or 1024),
        )
        quota_prompt = prompt_text + "\n".join(str(m.get("content", "")) for m in trimmed_history)
        reservation, err_resp = await _reserve_quota_or_429(
            current_user_id,
            quota_prompt,
            max_tokens,
            is_deep=request.deep_mode,
        )
        if err_resp is not None:
            return err_resp
        content = ""
        try:
            contents = ContextManager.to_gemini_contents(trimmed_history, prompt_text)
            content = await gemini_service.generate(
                contents,
                temperature=temperature,
                max_output_tokens=reservation.capped_max_tokens,
                deep_mode=request.deep_mode,
            )
        finally:
            await _settle_quota(reservation, prompt_text=quota_prompt, output_text=content, is_deep=request.deep_mode)

        # SECURITY FIX: Pass current_user_id for ownership verification
        message_id = await chat_service.save_message(
            chat_id=chat_id,
            role="ai",
            content=content,
            current_user_id=current_user_id,
            msg_type="generate",
            language=request.language,
            file_id=fid,
        )

        from datetime import datetime, timezone
        return ChatResponse(
            chat_id=chat_id,
            message_id=message_id,
            content=content,
            type="generate",
            language=request.language,
            timestamp=datetime.now(timezone.utc),
        )
    except HTTPException:
        raise
    except Exception as e:
        logger.error(f"Generate error: {e}")
        raise HTTPException(status_code=500, detail="Code generation failed due to a server error.")

@router.post("/debug", response_model=ChatResponse)
async def debug_code(request: DebugRequest, current_user_id: str = Depends(get_current_user_id)):
    """Debug code with error analysis (non-streaming)."""
    try:
        try:
            chat_id = await chat_service.ensure_chat(current_user_id, request.chat_id, request.error or request.prompt or request.code)
        except PermissionError:
            raise HTTPException(status_code=403, detail="Not authorized to access this chat")

        history = await chat_service.get_chat_context(chat_id, max_messages=10) if request.chat_id else []
        user_content = f"**Code:**\n```{request.language}\n{request.code}\n```\n\n**Error:** {request.error}"
        
        # SECURITY FIX: Pass current_user_id
        fid = request.file_ids[0] if request.file_ids else None
        await chat_service.save_message(
            chat_id=chat_id, role="user", content=user_content,
            current_user_id=current_user_id,
            msg_type="debug", language=request.language,
            file_id=fid,
        )

        file_context = await _build_file_context(request.file_ids, current_user_id, request.error)
        prompt_text = build_prompt(prompt="Fix this code" + file_context, language=request.language, difficulty=request.difficulty, type="debug", code=request.code, error=request.error)
        prompt_text, temperature, max_tokens = await _apply_user_settings(prompt_text, current_user_id, chat_id)
        from app.services.context_manager import ContextManager
        from app.prompts.templates import SYSTEM_INSTRUCTION
        trimmed_history = ContextManager.trim_history_for_model(
            history,
            prompt_text=prompt_text,
            system_prompt=SYSTEM_INSTRUCTION,
            model_name=get_settings().GEMINI_MODEL,
            reserve_output_tokens=int(max_tokens or 1024),
        )
        quota_prompt = prompt_text + "\n".join(str(m.get("content", "")) for m in trimmed_history)
        reservation, err_resp = await _reserve_quota_or_429(
            current_user_id,
            quota_prompt,
            max_tokens,
            is_deep=request.deep_mode,
        )
        if err_resp is not None:
            return err_resp
        content = ""
        try:
            contents = ContextManager.to_gemini_contents(trimmed_history, prompt_text)
            content = await gemini_service.generate(
                contents,
                temperature=temperature,
                max_output_tokens=reservation.capped_max_tokens,
                deep_mode=request.deep_mode,
            )
        finally:
            await _settle_quota(reservation, prompt_text=quota_prompt, output_text=content, is_deep=request.deep_mode)

        # SECURITY FIX: Pass current_user_id
        message_id = await chat_service.save_message(
            chat_id=chat_id, role="ai", content=content,
            current_user_id=current_user_id,
            msg_type="debug", language=request.language,
            file_id=fid,
        )

        from datetime import datetime, timezone
        return ChatResponse(
            chat_id=chat_id, message_id=message_id, content=content,
            type="debug", language=request.language, timestamp=datetime.now(timezone.utc),
        )
    except HTTPException:
        raise
    except Exception as e:
        logger.error(f"Debug error: {e}")
        raise HTTPException(status_code=500, detail="Debugging failed due to a server error.")

@router.post("/explain", response_model=ChatResponse)
async def explain_code(request: ExplainRequest, current_user_id: str = Depends(get_current_user_id)):
    """Explain code in simple terms (non-streaming)."""
    try:
        try:
            chat_id = await chat_service.ensure_chat(current_user_id, request.chat_id, request.code or request.prompt)
        except PermissionError:
            raise HTTPException(status_code=403, detail="Not authorized to access this chat")

        history = await chat_service.get_chat_context(chat_id, max_messages=10) if request.chat_id else []

        # SECURITY FIX: Pass current_user_id
        fid = request.file_ids[0] if request.file_ids else None
        await chat_service.save_message(
            chat_id=chat_id, role="user",
            content=f"```{request.language}\n{request.code}\n```",
            current_user_id=current_user_id,
            msg_type="explain", language=request.language,
            file_id=fid,
        )

        file_context = await _build_file_context(request.file_ids, current_user_id, request.code)
        prompt_text = build_prompt(prompt="Explain this code" + file_context, language=request.language, difficulty=request.difficulty, type="explain", code=request.code)
        prompt_text, temperature, max_tokens = await _apply_user_settings(prompt_text, current_user_id, chat_id)
        from app.services.context_manager import ContextManager
        from app.prompts.templates import SYSTEM_INSTRUCTION
        trimmed_history = ContextManager.trim_history_for_model(
            history,
            prompt_text=prompt_text,
            system_prompt=SYSTEM_INSTRUCTION,
            model_name=get_settings().GEMINI_MODEL,
            reserve_output_tokens=int(max_tokens or 1024),
        )
        quota_prompt = prompt_text + "\n".join(str(m.get("content", "")) for m in trimmed_history)
        reservation, err_resp = await _reserve_quota_or_429(
            current_user_id,
            quota_prompt,
            max_tokens,
            is_deep=request.deep_mode,
        )
        if err_resp is not None:
            return err_resp
        content = ""
        try:
            contents = ContextManager.to_gemini_contents(trimmed_history, prompt_text)
            content = await gemini_service.generate(
                contents,
                temperature=temperature,
                max_output_tokens=reservation.capped_max_tokens,
                deep_mode=request.deep_mode,
            )
        finally:
            await _settle_quota(reservation, prompt_text=quota_prompt, output_text=content, is_deep=request.deep_mode)

        # SECURITY FIX: Pass current_user_id
        message_id = await chat_service.save_message(
            chat_id=chat_id, role="ai", content=content,
            current_user_id=current_user_id,
            msg_type="explain", language=request.language,
            file_id=fid,
        )

        from datetime import datetime, timezone
        return ChatResponse(
            chat_id=chat_id, message_id=message_id, content=content,
            type="explain", language=request.language, timestamp=datetime.now(timezone.utc),
        )
    except HTTPException:
        raise
    except Exception as e:
        logger.error(f"Explain error: {e}")
        raise HTTPException(status_code=500, detail="Explanation failed due to a server error.")

@router.post("/orchestrate")
async def orchestrate_response(request: StreamRequest, current_user_id: str = Depends(get_current_user_id)):
    """Parallel AI Orchestration."""
    try:
        try:
            chat_id = await chat_service.ensure_chat(current_user_id, request.chat_id, request.prompt)
        except PermissionError:
            raise HTTPException(status_code=403, detail="Not authorized to access this chat")

        # Read history BEFORE saving current prompt so it isn't sent to the model twice.
        history = await chat_service.get_chat_context(chat_id, max_messages=10)
        file_context = await _build_file_context(request.file_ids, current_user_id, request.prompt)

        # SECURITY FIX: Pass current_user_id
        fid = request.file_ids[0] if request.file_ids else None
        await chat_service.save_message(
            chat_id=chat_id, role="user", content=request.prompt,
            current_user_id=current_user_id,
            msg_type="orchestrate", language=request.language,
            file_id=fid,
        )
        orch_prompt = request.prompt + file_context
        reservation, err_resp = await _reserve_quota_or_429(
            current_user_id,
            orch_prompt,
            request.max_tokens,
            is_deep=True,
        )
        if err_resp is not None:
            return err_resp
        result = None
        try:
            result = await orchestrator_service.orchestrator.get_parallel_response(
                prompt=orch_prompt,
                history=history,
                user_id=current_user_id,
                user_level="intermediate",
            )
        finally:
            await _settle_quota(
                reservation,
                prompt_text=orch_prompt,
                output_text=(result or {}).get("answer", ""),
                is_deep=True,
            )

        # SECURITY FIX: Pass current_user_id
        message_id = await chat_service.save_message(
            chat_id=chat_id, role="ai", content=result["answer"],
            current_user_id=current_user_id,
            msg_type="orchestrate", language=request.language,
            model_name=f"ORCHESTRATOR ({', '.join(result['models_participated'])})",
            file_id=fid,
        )

        return {
            "chat_id": chat_id,
            "message_id": message_id,
            "content": result["answer"],
            "strategy": result["strategy"],
            "models_participated": result["models_participated"],
            "latency": result["latency"]
        }
    except HTTPException:
        raise
    except Exception as e:
        logger.error(f"Orchestration Error: {e}")
        raise HTTPException(status_code=500, detail="Orchestration failed due to a server error.")

@router.post("/stream")
async def stream_response(request: StreamRequest, current_user_id: str = Depends(get_current_user_id)):
    """SSE streaming endpoint."""
    try:
        chat_id = request.chat_id
        if request.type == "generate":
            raw_title = request.prompt
        elif request.type == "debug":
            raw_title = request.error or request.prompt or request.code
        else:
            raw_title = request.code or request.prompt or request.error
        try:
            chat_id = await chat_service.ensure_chat(
                current_user_id, request.chat_id, raw_title
            )
        except PermissionError:
            raise HTTPException(status_code=403, detail="Not authorized to access this chat")

        if request.type == "generate" or (
            request.type in {"debug", "explain"}
            and not request.code.strip()
            and not request.error.strip()
            and request.prompt.strip()
        ):
            user_content = request.prompt
        elif request.type == "debug":
            user_content = f"**Code:**\n```{request.language}\n{request.code}\n```\n\n**Error:** {request.error}"
        else:
            user_content = f"```{request.language}\n{request.code}\n```"

        active_modes = [
            m for m, on in (("plan", request.plan_mode), ("deep", request.deep_mode), ("web", request.web_search))
            if on
        ]
        # Read history and validate attached files, subscription, locked-model,
        # and quota BEFORE saving the user message so rejected requests leave no orphan msg.
        history = await chat_service.get_chat_context(chat_id, max_messages=10)
        file_context = await _build_file_context(request.file_ids, current_user_id, request.prompt)

        prompt_text = build_prompt(
            prompt=(request.prompt if request.prompt else f"Process this {request.type} request")
            + file_context,
            language=request.language,
            difficulty=request.difficulty,
            type=request.type,
            code=request.code,
            error=request.error,
            tone=request.tone,
            response_language=request.response_language,
        )

        s = get_settings()
        sub = await get_user_subscription(current_user_id, settings=s)
        if request.model_name and not request.deep_mode:
            if not is_model_allowed_for_plan(request.model_name, sub["plan"], s):
                req_plan = required_plan_for_model(request.model_name, s)
                status_snap = build_agent_status(
                    current_user_id, s, quota_store=agent_quota_store, plan=sub["plan"], subscription=sub
                )
                return JSONResponse(
                    status_code=403,
                    content={
                        "error": f"{request.model_name} requires the {req_plan.title()} plan.",
                        "detail": f"{request.model_name} requires the {req_plan.title()} plan.",
                        "locked": True,
                        "required_plan": req_plan,
                        "agent_status": status_snap,
                    },
                )

        stream_quota_prompt = prompt_text + "\n".join(str(m.get("content", "")) for m in history)
        reservation, err_resp = await _reserve_quota_or_429(
            current_user_id,
            stream_quota_prompt,
            request.max_tokens,
            is_deep=request.deep_mode,
            plan=sub["plan"],
            model_name=request.model_name,
        )
        if err_resp is not None:
            return err_resp

        # SECURITY FIX: Pass current_user_id (skip duplicate save when regenerating after an edit)
        # Release reservation if saving user message or creating stream fails before streaming begins.
        fid = request.file_ids[0] if request.file_ids else None
        user_message_id = None
        if not request.skip_save_user_message:
            try:
                user_message_id = await chat_service.save_message(
                    chat_id=chat_id, role="user", content=user_content,
                    current_user_id=current_user_id,
                    msg_type=request.type, language=request.language,
                    file_id=fid,
                    modes=active_modes,
                    skip_ownership_check=True,
                )
            except Exception:
                await _settle_quota(reservation, prompt_text=prompt_text, output_text="", plan=sub["plan"])
                raise

        from app.services.llm_gateway import stream_with_failover
        return EventSourceResponse(
            stream_with_failover(
                provider=request.provider,
                model_name=request.model_name,
                prompt_text=prompt_text,
                history=history,
                current_user_id=current_user_id,
                chat_id=chat_id,
                msg_type=request.type,
                language=request.language,
                temperature=request.temperature,
                max_tokens=reservation.capped_max_tokens,
                custom_api_keys=request.custom_api_keys,
                file_id=fid,
                deep_mode=request.deep_mode,
                plan_mode=request.plan_mode,
                web_search=request.web_search,
                web_search_query=request.prompt,
                force_cloud=request.force_cloud,
                force_local=request.force_local,
                file_ids=request.file_ids,
                raw_prompt=request.prompt,
                raw_code=request.code,
                raw_error=request.error,
                difficulty=request.difficulty,
                tone=request.tone,
                response_language=request.response_language,
                bypass_cache=request.bypass_cache,
                quota_reservation=reservation,
                user_message_id=user_message_id,
                user_sub=sub,
            ),
            headers={"X-Accel-Buffering": "no"}
        )
    except HTTPException:
        raise
    except Exception as e:
        logger.error(f"Stream setup error: {e}")
        raise HTTPException(status_code=500, detail="Stream setup failed due to a server error.")

@router.post("/transform")
@limiter.limit("30/minute")
async def transform_content(
    request: Request,
    body_req: TransformRequest,
    current_user_id: str = Depends(get_current_user_id),
):
    """Writing, extraction, classification, translation, test, and doc generation endpoint."""
    from app.services.llm_gateway import generate_with_failover

    extra = ""
    if body_req.schema_hint:
        extra += f"\n\nTarget JSON schema:\n{body_req.schema_hint}"
    if body_req.categories:
        extra += f"\n\nAllowed categories: {', '.join(body_req.categories)}"

    prompt_text = build_prompt(
        prompt=body_req.text + extra,
        language=body_req.language,
        type=body_req.task,
        tone=body_req.tone,
        response_language=body_req.response_language,
    )
    sub = await get_user_subscription(current_user_id, settings=get_settings())
    reservation, err_resp = await _reserve_quota_or_429(
        current_user_id, prompt_text, None, plan=sub["plan"]
    )
    if err_resp is not None:
        return err_resp
    output = ""
    try:
        output = await generate_with_failover(
            prompt_text,
            preferred_provider="gemini",
            user_id=current_user_id,
            plan=sub["plan"],
        )
        parsed_json = None
        if body_req.task in {"extract_json", "classify"}:
            import re as _re
            cleaned = output.strip()
            if cleaned.startswith("```"):
                cleaned = _re.sub(r"^```(?:json)?", "", cleaned)
                cleaned = _re.sub(r"```$", "", cleaned).strip()
            try:
                parsed_json = json.loads(cleaned)
            except Exception:
                match = _re.search(r"\{.*\}", output, _re.DOTALL)
                if match:
                    try:
                        parsed_json = json.loads(match.group(0))
                    except Exception:
                        parsed_json = None
        return {
            "status": "success",
            "task": body_req.task,
            "result": output,
            "json": parsed_json,
        }
    except Exception as exc:
        logger.error("Transform failed (%s) for user %s: %s", body_req.task, current_user_id, exc)
        raise HTTPException(status_code=500, detail="Content transform failed due to a server error.")
    finally:
        await _settle_quota(reservation, prompt_text=prompt_text, output_text=output, plan=sub["plan"])


@router.get("/resume-stream")
async def resume_stream(
    chat_id: str,
    from_index: int = 0,
    current_user_id: str = Depends(get_current_user_id),
):
    """Resume a dropped SSE stream from `from_index` and tail live chunks until done."""
    if not await chat_service.is_chat_owner(chat_id, current_user_id):
        raise HTTPException(status_code=403, detail="Not authorized to access this chat")

    from app.services.llm_gateway import active_streams, stream_buffers, stream_conditions
    from app.services.redis_service import redis_service

    async def buffer_generator():
        idx = max(0, int(from_index))
        while True:
            if chat_id in stream_buffers or chat_id in active_streams:
                buffer = stream_buffers.get(chat_id, [])
                if idx < len(buffer):
                    batch = buffer[idx:]
                    idx = len(buffer)
                    for chunk in batch:
                        yield ServerSentEvent(data=json.dumps({"text": chunk, "done": False}))
                    continue

                if chat_id not in active_streams:
                    yield ServerSentEvent(data=json.dumps({"text": "", "done": True, "chat_id": chat_id}))
                    return

                cond = stream_conditions.get(chat_id)
                if cond is None:
                    await asyncio.sleep(0.1)
                    continue

                try:
                    async with cond:
                        # Re-check buffer length and active flag inside the lock to avoid lost wakeups.
                        buffer = stream_buffers.get(chat_id, [])
                        if idx < len(buffer) or chat_id not in active_streams:
                            continue
                        await asyncio.wait_for(cond.wait(), timeout=15.0)
                except asyncio.TimeoutError:
                    yield ServerSentEvent(data=json.dumps({"type": "ping", "text": "", "done": False}))
                continue

            # Cross-worker resume via Redis when stream isn't hosted on this process.
            r = redis_service._redis
            if r is not None:
                try:
                    batch = await r.lrange(f"stream:chunks:{chat_id}", idx, -1)
                    if batch:
                        idx += len(batch)
                        for chunk in batch:
                            yield ServerSentEvent(data=json.dumps({"text": chunk, "done": False}))
                        continue
                    is_active = await r.exists(f"stream:active:{chat_id}")
                    if is_active:
                        await asyncio.sleep(0.25)
                        continue
                except Exception:
                    pass

            yield ServerSentEvent(data=json.dumps({"text": "", "done": True, "chat_id": chat_id}))
            return

    return EventSourceResponse(buffer_generator(), headers={"X-Accel-Buffering": "no"})


class BranchChatRequest(BaseModel):
    from_message_id: str = Field(..., min_length=1, max_length=128)
    title: str | None = Field(None, max_length=80)


@router.post("/chat/{chat_id}/branch")
async def branch_chat_endpoint(
    chat_id: str,
    body: BranchChatRequest,
    current_user_id: str = Depends(get_current_user_id),
):
    """Fork a conversation up to `from_message_id` into a new independent chat."""
    try:
        result = await chat_service.branch_chat(
            source_chat_id=chat_id,
            from_message_id=body.from_message_id,
            current_user_id=current_user_id,
            title=body.title,
        )
        return {"status": "success", **result}
    except PermissionError:
        raise HTTPException(status_code=403, detail="Not authorized to branch this chat.")
    except FileNotFoundError as exc:
        raise HTTPException(status_code=404, detail=str(exc))

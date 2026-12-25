from fastapi import Depends
import asyncio
import logging
import json
import os
import re
from uuid import uuid4
from fastapi import APIRouter, HTTPException, UploadFile, File, Form, Query
from fastapi.responses import JSONResponse
from sse_starlette.sse import EventSourceResponse, ServerSentEvent
from app.config import get_settings
from app.models.files import (
    UploadResponse,
    FileAnalysisRequest,
    FileDebugRequest,
    PatchRequest,
    StreamFileAnalysisRequest,
    StreamFileDebugRequest,
)
from app.models.responses import ChatResponse
from app.services import chat_service, file_service, ai_service as gemini_service, groq_service
from app.services.provider_limits import (
    agent_quota_store,
    build_agent_status,
    reserve_quota_or_429,
    settle_quota,
)
from app.services.subscriptions import (
    get_user_subscription,
    is_model_allowed_for_plan,
    required_plan_for_model,
)
from app.prompts.templates import build_prompt
from app.routes.deps import get_current_user_id
from datetime import datetime, timezone

logger = logging.getLogger(__name__)
router = APIRouter(prefix="/api", tags=["files"])


from fastapi import APIRouter, HTTPException, UploadFile, File, Request, Depends, BackgroundTasks
from app.limiter import limiter
import aiofiles


def _require_safe_file(file_meta: dict) -> None:
    """Block AI ingestion or download until the async security scan has cleared the file."""
    status = file_meta.get("status", "safe")
    if status not in {"safe", "ready"}:
        raise HTTPException(
            status_code=409,
            detail=f"File is not available because its security status is '{status}'."
        )


def _check_model_plan_or_403(user_id: str, model_name: str | None, sub: dict):
    if not model_name:
        return None
    s = get_settings()
    if is_model_allowed_for_plan(model_name, sub["plan"], s):
        return None
    req_plan = required_plan_for_model(model_name, s)
    status_snap = build_agent_status(
        user_id, s, quota_store=agent_quota_store, plan=sub["plan"], subscription=sub
    )
    detail = f"{model_name} requires the {req_plan.title()} plan."
    return JSONResponse(
        status_code=403,
        content={
            "error": detail,
            "detail": detail,
            "locked": True,
            "required_plan": req_plan,
            "agent_status": status_snap,
        },
    )


def _validate_zip_sync(path: str) -> None:
    import zipfile
    MAX_UNCOMPRESSED_ZIP_BYTES = 100 * 1024 * 1024  # 100MB
    with zipfile.ZipFile(path, 'r') as zip_ref:
        infos = zip_ref.infolist()
        if len(infos) > 100:
            raise HTTPException(
                status_code=400,
                detail="Security: ZIP contains too many files (Limit: 100 files)."
            )
        total_uncompressed = 0
        for info in infos:
            if info.is_dir():
                continue
            with zip_ref.open(info, 'r') as zf_entry:
                while chunk := zf_entry.read(65536):
                    total_uncompressed += len(chunk)
                    if total_uncompressed > MAX_UNCOMPRESSED_ZIP_BYTES:
                        raise HTTPException(
                            status_code=400,
                            detail="Security: ZIP uncompressed size exceeds 100MB limit."
                        )


@router.post("/upload", response_model=list[UploadResponse])
@limiter.limit("20/minute")
async def upload_files(
    request: Request,
    background_tasks: BackgroundTasks,
    files: list[UploadFile] = File(...),
    current_user_id: str = Depends(get_current_user_id)
):
    """Upload one or more files and store metadata using streaming to prevent OOM."""
    responses = []
    try:
        if len(files) > 10:
            raise HTTPException(status_code=400, detail="A maximum of 10 files can be uploaded at once.")

        for file in files:
            file_id = str(uuid4())
            filename = file.filename or "upload"
            
            # 1. Create user directory
            from app.services import file_service
            import os
            safe_user_id = "".join([c for c in current_user_id if c.isalnum() or c in ('-', '_')])
            user_dir = os.path.join(file_service.UPLOAD_DIR, safe_user_id)
            os.makedirs(user_dir, exist_ok=True)
            
            # 2. Generate safe path
            ext = os.path.splitext(filename)[1].lower()
            
            # Security: File extension validation
            BLOCKED_EXTENSIONS = {'.exe', '.bat', '.sh', '.cmd', '.msi', '.dll', '.so', '.dylib', '.elf', '.bin', '.com', '.vbs'}
            if ext in BLOCKED_EXTENSIONS:
                raise HTTPException(
                    status_code=400,
                    detail=f"Security: Uploading executable or binary payload file type '{ext}' is strictly prohibited."
                )

            # Security: MIME type verification
            BLOCKED_MIMES = {'application/x-dosexec', 'application/x-sharedlib', 'application/x-executable', 'application/x-msi'}
            if file.content_type in BLOCKED_MIMES:
                raise HTTPException(
                    status_code=400,
                    detail="Security: Executable and system binary files are strictly prohibited."
                )
            
            safe_name = f"{file_id}{ext}"
            path = os.path.join(user_dir, safe_name)
            
            # 3. STREAM the file to disk in chunks to prevent memory spikes
            total_uploaded_size = 0
            MAX_UPLOAD_SIZE = 15 * 1024 * 1024  # 15MB
            
            async with aiofiles.open(path, 'wb') as out_file:
                while content := await file.read(1024 * 1024):  # 1MB chunks
                    total_uploaded_size += len(content)
                    if total_uploaded_size > MAX_UPLOAD_SIZE:
                        # Clean up partial file
                        await out_file.close()
                        if os.path.exists(path):
                            os.remove(path)
                        raise HTTPException(
                            status_code=400, 
                            detail="Security: File size exceeds the maximum allowed limit of 15MB."
                        )
                    await out_file.write(content)
            
            # Security: ZIP Validation off the event loop (entry count + real streamed byte limit)
            if ext == '.zip':
                import zipfile
                try:
                    await asyncio.to_thread(_validate_zip_sync, path)
                except zipfile.BadZipFile:
                    if os.path.exists(path):
                        os.remove(path)
                    raise HTTPException(status_code=400, detail="Invalid ZIP archive.")
                except HTTPException:
                    if os.path.exists(path):
                        os.remove(path)
                    raise
            
            # Detect language
            lang = file_service.get_language_from_ext(filename)
            size = os.path.getsize(path)
            
            # Save metadata to DB (stream upload to S3/R2 without buffering full file in RAM)
            storage_key = None
            from app.services.object_storage import object_storage
            if object_storage.is_remote_enabled:
                storage_key = f"uploads/{safe_user_id}/{safe_name}"
                await object_storage.put_file(
                    storage_key,
                    path,
                    content_type=file.content_type or "application/octet-stream",
                )

            await chat_service.save_file_metadata(
                user_id=current_user_id,
                file_id=file_id,
                file_name=filename,
                file_path=path,
                language=lang,
                size=size,
                storage_key=storage_key,
            )
            
            # Dispatch Async Background Security Pipeline Validation
            from app.services.security_pipeline import run_file_security_pipeline
            background_tasks.add_task(
                run_file_security_pipeline,
                file_id=file_id,
                file_path=path,
                filename=filename,
                user_id=current_user_id
            )
            
            responses.append(UploadResponse(
                file_id=file_id,
                file_name=filename,
                language=lang,
                size=size
            ))
            
        return responses
    except HTTPException:
        raise
    except Exception as e:
        logger.error(f"Upload error: {e}")
        # SECURITY FIX: Generic message
        raise HTTPException(status_code=500, detail="File upload failed due to a server error.")


@router.get("/user-files")
@router.get("/user-files/{user_id}") # Support both path and JWT-only versions for compatibility
async def list_files(
    user_id: str | None = None,
    skip: int = Query(0, ge=0),
    limit: int = Query(50, ge=1, le=200),
    current_user_id: str = Depends(get_current_user_id),
):
    """List files for the authenticated user (paginated, stripping server paths)."""
    files = await chat_service.get_user_files(current_user_id)
    return [
        {k: v for k, v in f.items() if k not in ("file_path", "storage_key")}
        for f in files[skip : skip + limit]
    ]


@router.post("/analyze-file", response_model=ChatResponse)
async def analyze_file(
    request: FileAnalysisRequest, 
    current_user_id: str = Depends(get_current_user_id), 
    chat_id: str | None = None
):
    """Analyze a specific file using Gemini."""
    try:
        file_meta = await chat_service.get_file_metadata(request.file_id)
        if not file_meta:
            raise HTTPException(status_code=404, detail="File not found")
            
        # SECURITY FIX: Verify ownership
        if file_meta["user_id"] != current_user_id:
            raise HTTPException(status_code=403, detail="Not authorized to access this file")
            
        _require_safe_file(file_meta)
        content = await file_service.read_file_content(file_meta["file_path"])
        
        # Reuse active conversation or create one if unsaved
        try:
            chat_id = await chat_service.ensure_chat(current_user_id, chat_id, f"Analysis: {file_meta['file_name']}")
        except PermissionError:
            raise HTTPException(status_code=403, detail="Not authorized to access this chat")
            
        # Save user message
        await chat_service.save_message(
            chat_id=chat_id,
            role="user",
            content=f"Analyze this file: {file_meta['file_name']}",
            current_user_id=current_user_id,
            msg_type="file_analysis",
            language=file_meta["language"],
            file_id=request.file_id,
        )
        
        prompt_text = build_prompt(prompt=f"Analyze this file: {file_meta['file_name']}", language=file_meta["language"], difficulty=request.difficulty if hasattr(request, 'difficulty') else "beginner", type="file_analysis", code=content)
        sub = await get_user_subscription(current_user_id)
        model_choice = request.model_name or ("qwen/qwen3.8-27b" if request.provider == "groq" else None)
        locked_resp = _check_model_plan_or_403(current_user_id, model_choice, sub)
        if locked_resp is not None:
            return locked_resp
        reservation, err_resp = await reserve_quota_or_429(
            current_user_id, prompt_text, None, plan=sub["plan"], model_name=model_choice
        )
        if err_resp is not None:
            return err_resp
        contents = [{"role": "user", "parts": [{"text": prompt_text}]}]
        ai_response = ""
        try:
            if request.provider == "groq":
                ai_response = await groq_service.generate([{"role": "user", "content": prompt_text}], model=model_choice)
            else:
                ai_response = await gemini_service.generate(contents)
        finally:
            await settle_quota(reservation, prompt_text=prompt_text, output_text=ai_response, plan=sub["plan"], model_name=model_choice)
        
        # Save AI message
        message_id = await chat_service.save_message(
            chat_id=chat_id,
            role="ai",
            content=ai_response,
            current_user_id=current_user_id,
            msg_type="file_analysis",
            language=file_meta["language"],
            model_name=request.model_name or f"{request.provider.upper() if request.provider else 'GEMINI'} (Direct)",
            file_id=request.file_id,
        )
        
        return ChatResponse(
            chat_id=chat_id,
            message_id=message_id,
            content=ai_response,
            type="file_analysis",
            language=file_meta["language"],
            timestamp=datetime.now(timezone.utc)
        )
    except HTTPException:
        raise
    except Exception as e:
        logger.error(f"Analysis error: {e}")
        raise HTTPException(status_code=500, detail="File analysis failed due to a server error.")


@router.post("/debug-file", response_model=ChatResponse)
async def debug_file(
    request: FileDebugRequest, 
    current_user_id: str = Depends(get_current_user_id), 
    chat_id: str | None = None
):
    """Debug a specific file based on an error message."""
    try:
        file_meta = await chat_service.get_file_metadata(request.file_id)
        if not file_meta:
            raise HTTPException(status_code=404, detail="File not found")

        # SECURITY FIX: Verify ownership
        if file_meta["user_id"] != current_user_id:
            raise HTTPException(status_code=403, detail="Not authorized to access this file")
            
        _require_safe_file(file_meta)
        content = await file_service.read_file_content(file_meta["file_path"])
        
        try:
            chat_id = await chat_service.ensure_chat(current_user_id, chat_id, f"Debug: {file_meta['file_name']}")
        except PermissionError:
            raise HTTPException(status_code=403, detail="Not authorized to access this chat")
            
        await chat_service.save_message(
            chat_id=chat_id,
            role="user",
            content=f"Debug {file_meta['file_name']}: {request.error}",
            current_user_id=current_user_id,
            msg_type="file_debug",
            language=file_meta["language"],
            file_id=request.file_id,
        )
        
        prompt_text = build_prompt(prompt=f"Debug {file_meta['file_name']}: {request.error}", language=file_meta["language"], difficulty=request.difficulty if hasattr(request, 'difficulty') else "beginner", type="file_debug", code=content, error=request.error)
        sub = await get_user_subscription(current_user_id)
        model_choice = request.model_name or ("qwen/qwen3.8-27b" if request.provider == "groq" else None)
        locked_resp = _check_model_plan_or_403(current_user_id, model_choice, sub)
        if locked_resp is not None:
            return locked_resp
        reservation, err_resp = await reserve_quota_or_429(
            current_user_id, prompt_text, None, plan=sub["plan"], model_name=model_choice
        )
        if err_resp is not None:
            return err_resp
        contents = [{"role": "user", "parts": [{"text": prompt_text}]}]
        ai_response = ""
        try:
            if request.provider == "groq":
                ai_response = await groq_service.generate([{"role": "user", "content": prompt_text}], model=model_choice)
            else:
                ai_response = await gemini_service.generate(contents)
        finally:
            await settle_quota(reservation, prompt_text=prompt_text, output_text=ai_response, plan=sub["plan"], model_name=model_choice)
        
        message_id = await chat_service.save_message(
            chat_id=chat_id,
            role="ai",
            content=ai_response,
            current_user_id=current_user_id,
            msg_type="file_debug",
            language=file_meta["language"],
            model_name=request.model_name or f"{request.provider.upper() if request.provider else 'GEMINI'} (Direct)",
            file_id=request.file_id,
        )
        
        return ChatResponse(
            chat_id=chat_id,
            message_id=message_id,
            content=ai_response,
            type="file_debug",
            language=file_meta["language"],
            timestamp=datetime.now(timezone.utc)
        )
    except HTTPException:
        raise
    except Exception as e:
        logger.error(f"Debug error: {e}")
        raise HTTPException(status_code=500, detail="File debug failed due to a server error.")


@router.post("/stream-analyze-file")
async def stream_analyze_file(payload: StreamFileAnalysisRequest, current_user_id: str = Depends(get_current_user_id)):
    """SSE streaming endpoint for file analysis."""
    try:
        file_id = payload.file_id
        chat_id = payload.chat_id
        difficulty = payload.difficulty

        file_meta = await chat_service.get_file_metadata(file_id)
        if not file_meta:
            raise HTTPException(status_code=404, detail="File not found")

        # SECURITY FIX: Verify ownership
        if file_meta["user_id"] != current_user_id:
            raise HTTPException(status_code=403, detail="Not authorized to access this file")

        _require_safe_file(file_meta)
        content = await file_service.read_file_content(file_meta["file_path"])
        
        try:
            chat_id = await chat_service.ensure_chat(current_user_id, chat_id, f"Analysis: {file_meta['file_name']}")
        except PermissionError:
            raise HTTPException(status_code=403, detail="Not authorized to access this chat")

        prompt_text = build_prompt(
            prompt=f"Analyze this file: {file_meta['file_name']}",
            language=file_meta["language"],
            difficulty=difficulty,
            type="file_analysis",
            code=content
        )

        sub = await get_user_subscription(current_user_id)
        locked_resp = _check_model_plan_or_403(current_user_id, payload.model_name, sub)
        if locked_resp is not None:
            return locked_resp
        reservation, err_resp = await reserve_quota_or_429(
            current_user_id, prompt_text, None, plan=sub["plan"], model_name=payload.model_name
        )
        if err_resp is not None:
            return err_resp

        from app.services.llm_gateway import stream_with_failover
        return EventSourceResponse(
            stream_with_failover(
                provider=payload.provider,
                model_name=payload.model_name,
                prompt_text=prompt_text,
                history=[], # Analysis doesn't usually need deep history
                current_user_id=current_user_id,
                chat_id=chat_id,
                msg_type="file_analysis",
                language=file_meta["language"],
                max_tokens=reservation.capped_max_tokens,
                quota_reservation=reservation,
                user_sub=sub,
            ),
            headers={"X-Accel-Buffering": "no"}
        )

    except HTTPException:
        raise
    except Exception as e:
        logger.error(f"Stream analysis error: {e}")
        raise HTTPException(status_code=500, detail="File stream analysis failed due to a server error.")


@router.post("/stream-debug-file")
async def stream_debug_file(payload: StreamFileDebugRequest, current_user_id: str = Depends(get_current_user_id)):
    """SSE streaming endpoint for file debugging."""
    try:
        file_id = payload.file_id
        error = payload.error
        chat_id = payload.chat_id
        difficulty = payload.difficulty

        file_meta = await chat_service.get_file_metadata(file_id)
        if not file_meta:
            raise HTTPException(status_code=404, detail="File not found")

        # SECURITY FIX: Verify ownership
        if file_meta["user_id"] != current_user_id:
            raise HTTPException(status_code=403, detail="Not authorized to access this file")

        _require_safe_file(file_meta)
        content = await file_service.read_file_content(file_meta["file_path"])
        
        try:
            chat_id = await chat_service.ensure_chat(current_user_id, chat_id, f"Debug File: {file_meta['file_name']}")
        except PermissionError:
            raise HTTPException(status_code=403, detail="Not authorized to access this chat")

        prompt_text = build_prompt(
            prompt=f"Debug this file: {file_meta['file_name']}",
            language=file_meta["language"],
            difficulty=difficulty,
            type="file_debug",
            code=content,
            error=error
        )

        sub = await get_user_subscription(current_user_id)
        locked_resp = _check_model_plan_or_403(current_user_id, payload.model_name, sub)
        if locked_resp is not None:
            return locked_resp
        reservation, err_resp = await reserve_quota_or_429(
            current_user_id, prompt_text, None, plan=sub["plan"], model_name=payload.model_name
        )
        if err_resp is not None:
            return err_resp

        from app.services.llm_gateway import stream_with_failover
        return EventSourceResponse(
            stream_with_failover(
                provider=payload.provider,
                model_name=payload.model_name,
                prompt_text=prompt_text,
                history=[],
                current_user_id=current_user_id,
                chat_id=chat_id,
                msg_type="file_debug",
                language=file_meta["language"],
                max_tokens=reservation.capped_max_tokens,
                quota_reservation=reservation,
                user_sub=sub,
            ),
            headers={"X-Accel-Buffering": "no"}
        )

    except HTTPException:
        raise
    except Exception as e:
        logger.error(f"Stream debug error: {e}")
        raise HTTPException(status_code=500, detail="File stream debug failed due to a server error.")


@router.post("/generate-patch")
async def generate_patch(request: PatchRequest, current_user_id: str = Depends(get_current_user_id)):
    """Generate a unified diff patch for a file issue."""
    try:
        file_meta = await chat_service.get_file_metadata(request.file_id)
        if not file_meta:
            raise HTTPException(status_code=404, detail="File not found")
        
        # SECURITY FIX: Verify ownership
        if file_meta["user_id"] != current_user_id:
            raise HTTPException(status_code=403, detail="Not authorized to access this file")
            
        _require_safe_file(file_meta)
        content = await file_service.read_file_content(file_meta["file_path"])
        prompt = build_prompt(
            prompt=f"Generate a unified diff patch for: {request.issue}",
            language=file_meta["language"],
            type="patch",
            code=content,
            error=request.issue,
        )
        from app.services.llm_gateway import generate_with_failover
        sub = await get_user_subscription(current_user_id)
        reservation, err_resp = await reserve_quota_or_429(
            current_user_id, prompt, None, plan=sub["plan"]
        )
        if err_resp is not None:
            return err_resp
        patch = ""
        try:
            patch = await generate_with_failover(
                prompt, preferred_provider="gemini", user_id=current_user_id, plan=sub["plan"]
            )
        finally:
            await settle_quota(reservation, prompt_text=prompt, output_text=patch, plan=sub["plan"])
        
        return {"patch": patch, "file_name": file_meta["file_name"]}
    except HTTPException:
        raise
    except Exception as e:
        logger.error(f"Patch error: {e}")
        raise HTTPException(status_code=500, detail="Failed to generate patch due to a server error.")

@router.get("/file/{file_id}")
async def download_file(
    file_id: str,
    preview: bool = False,
    current_user_id: str = Depends(get_current_user_id),
):
    """Download or view a specific file (pass preview=true for extracted doc text)."""
    try:
        file_meta = await chat_service.get_file_metadata(file_id)
        if not file_meta:
            raise HTTPException(status_code=404, detail="File not found")
            
        # SECURITY FIX: Verify ownership
        if file_meta["user_id"] != current_user_id:
            raise HTTPException(status_code=403, detail="Not authorized to access this file")
            
        _require_safe_file(file_meta)
        from fastapi.responses import FileResponse, Response
        from app.services.object_storage import object_storage

        raw_name = os.path.basename(file_meta.get("file_name") or file_meta["file_path"])
        ext = os.path.splitext(raw_name)[1].lower()
        if preview and ext in {".pdf", ".docx", ".xlsx"}:
            import tempfile
            local_path = file_meta["file_path"]
            temp_path = None
            try:
                storage_key = file_meta.get("storage_key")
                if storage_key and object_storage.is_remote_enabled and not os.path.isfile(local_path):
                    blob = await object_storage.get_bytes(storage_key)
                    fd, temp_path = tempfile.mkstemp(suffix=ext)
                    with os.fdopen(fd, "wb") as tf:
                        tf.write(blob)
                    local_path = temp_path
                if ext == ".pdf":
                    text = await asyncio.to_thread(
                        file_service._extract_pdf_text_sync, local_path, include_page_headers=True
                    )
                else:
                    text = await file_service.read_file_content(local_path)
            finally:
                if temp_path and os.path.exists(temp_path):
                    await asyncio.to_thread(os.remove, temp_path)
            return Response(
                content=text.encode("utf-8"),
                media_type="text/plain; charset=utf-8",
                headers={"X-Content-Type-Options": "nosniff"},
            )

        safe_dl_name = re.sub(r'[^A-Za-z0-9._\-]', '_', raw_name) or "download"
        dl_headers = {
            "Content-Disposition": f'attachment; filename="{safe_dl_name}"',
            "X-Content-Type-Options": "nosniff",
        }
        storage_key = file_meta.get("storage_key")
        if storage_key and object_storage.is_remote_enabled and not os.path.isfile(file_meta["file_path"]):
            blob = await object_storage.get_bytes(storage_key)
            return Response(
                content=blob,
                media_type="application/octet-stream",
                headers=dl_headers,
            )
        return FileResponse(
            file_meta["file_path"],
            media_type="application/octet-stream",
            headers=dl_headers,
        )
    except HTTPException:
        raise
    except Exception as e:
        logger.error(f"Download error: {e}")
        raise HTTPException(status_code=500, detail="File download failed due to a server error.")

@router.get("/file-metadata/{file_id}")
async def get_file_metadata(file_id: str, current_user_id: str = Depends(get_current_user_id)):
    """Get metadata for a specific file."""
    try:
        file_meta = await chat_service.get_file_metadata(file_id)
        if not file_meta:
            raise HTTPException(status_code=404, detail="File not found")
            
        # SECURITY FIX: Verify ownership
        if file_meta["user_id"] != current_user_id:
            raise HTTPException(status_code=403, detail="Not authorized to access this file")
            
        return {
            "file_id": file_meta["file_id"],
            "file_name": file_meta["file_name"],
            "language": file_meta["language"],
            "size": file_meta["size"],
            "status": file_meta.get("status", "safe"),
            "risk_score": file_meta.get("risk_score", 0),
            "risk_level": file_meta.get("risk_level", "low"),
            "quarantine_reason": file_meta.get("quarantine_reason"),
            "warnings": file_meta.get("warnings") or [],
            "created_at": file_meta.get("created_at").isoformat() if file_meta.get("created_at") else None
        }
    except HTTPException:
        raise
    except Exception as e:
        logger.error(f"Metadata error: {e}")
        raise HTTPException(status_code=500, detail="Failed to load file metadata due to a server error.")

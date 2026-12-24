import asyncio
import json
import logging
from fastapi import APIRouter, BackgroundTasks, Depends, HTTPException, Query
from fastapi.responses import Response
from pydantic import BaseModel, Field
from sse_starlette.sse import EventSourceResponse, ServerSentEvent

from app.database import get_db
from app.models.requests import PlanRequest
from app.routes.deps import get_current_user_id
from app.services import chat_service
from app.services.plan_build_service import plan_build_service

logger = logging.getLogger(__name__)
router = APIRouter(prefix="/api/plan", tags=["planning"])


class FollowUpRequest(BaseModel):
    prompt: str = Field(..., min_length=1, max_length=4000)


class PlanUpdateRequest(BaseModel):
    title: str | None = None
    goal: str | None = None
    success_criteria: list[str] | None = None
    steps: list[dict]


async def _get_owned_plan(db, plan_id: str, current_user_id: str) -> dict:
    plan = await db.plans.find_one({"id": plan_id})
    if not plan:
        raise HTTPException(status_code=404, detail="Plan not found")
    if plan.get("user_id") != current_user_id:
        raise HTTPException(status_code=403, detail="Access denied")
    plan.pop("_id", None)
    return plan


async def _run_plan_bg(user_id: str, plan_id: str, plan_data: dict, only_step_id: str | None = None):
    db = None
    try:
        db = await get_db()
    except Exception as exc:
        logger.warning("Background plan %s failed to acquire DB handle: %s", plan_id, exc)
    await plan_build_service.run_plan(
        user_id=user_id,
        plan_id=plan_id,
        plan_data=plan_data,
        db=db,
        only_step_id=only_step_id,
    )


@router.post("/questions")
async def get_clarifying_questions(
    request: PlanRequest,
    current_user_id: str = Depends(get_current_user_id),
):
    """Return 0–3 essential clarifying questions before creating a build plan."""
    try:
        history = []
        if request.chat_id:
            if not await chat_service.is_chat_owner(request.chat_id, current_user_id):
                raise HTTPException(status_code=403, detail="Not authorized to access this chat")
            history = await chat_service.get_chat_context(request.chat_id, max_messages=8)
        questions = await plan_build_service.generate_clarifying_questions(
            goal=request.prompt,
            history=history,
        )
        return {"questions": questions}
    except HTTPException:
        raise
    except Exception as exc:
        logger.error("Error generating clarifying questions: %s", exc)
        return {"questions": []}


@router.post("")
async def generate_plan(
    request: PlanRequest,
    current_user_id: str = Depends(get_current_user_id),
):
    """Generate a draft structured plan inside the active (or new) conversation."""
    try:
        try:
            chat_id = await chat_service.ensure_chat(
                current_user_id, request.chat_id, request.prompt
            )
        except PermissionError:
            raise HTTPException(status_code=403, detail="Not authorized to access this chat")

        history = await chat_service.get_chat_context(chat_id, max_messages=10)
        plan_data = await plan_build_service.generate_structured_plan(
            goal=request.prompt,
            history=history,
            answers=request.answers,
            chat_id=chat_id,
        )
        db = await get_db()
        plan_data["user_id"] = current_user_id
        plan_data["chat_id"] = chat_id
        plan_data["run_state"] = "draft"
        plan_data["status"] = "draft"

        # Save user message & assistant plan message directly in the SAME conversation
        await chat_service.save_message(
            chat_id=chat_id,
            role="user",
            content=request.prompt,
            current_user_id=current_user_id,
            msg_type="generate",
            modes=["plan"],
            skip_ownership_check=True,
        )
        assistant_msg_id = await chat_service.save_message(
            chat_id=chat_id,
            role="ai",
            content=f"Plan: {plan_data.get('title') or request.prompt}",
            current_user_id=current_user_id,
            msg_type="generate",
            modes=["plan"],
            plan_id=plan_data["id"],
            plan=plan_data,
            skip_ownership_check=True,
        )
        plan_data["assistant_message_id"] = assistant_msg_id

        await db.plans.update_one(
            {"id": plan_data["id"]},
            {"$set": plan_data},
            upsert=True,
        )
        await chat_service.update_message_plan(assistant_msg_id, plan_data, db=db)
        await plan_build_service.emit_event(
            plan_data["id"],
            "plan_ready",
            {
                "run_state": "draft",
                "title": plan_data.get("title") or plan_data.get("goal"),
                "step_count": len(plan_data.get("steps", [])),
            },
            run_id=plan_data["run_id"],
            db=db,
        )
        return plan_data
    except HTTPException:
        raise
    except Exception as e:
        logger.error("Error generating plan: %s", e)
        raise HTTPException(status_code=500, detail="Failed to generate plan.")


@router.get("/user/{user_id}")
async def get_user_plans(
    user_id: str,
    skip: int = Query(0, ge=0),
    limit: int = Query(50, ge=1, le=100),
    current_user_id: str = Depends(get_current_user_id),
):
    """Retrieve saved plans for a user (paginated)."""
    if user_id != current_user_id:
        raise HTTPException(status_code=403, detail="Access denied")
    try:
        db = await get_db()
        cursor = db.plans.find({"user_id": user_id}).sort("created_at", -1)
        if hasattr(cursor, "skip"):
            cursor = cursor.skip(skip)
        plans = await cursor.to_list(length=limit)
        for p in plans:
            p.pop("_id", None)
        return plans
    except Exception as e:
        logger.error("Error fetching user plans: %s", e)
        raise HTTPException(status_code=500, detail="Failed to fetch plans.")


@router.get("/{plan_id}")
async def get_plan(
    plan_id: str,
    current_user_id: str = Depends(get_current_user_id),
):
    """Retrieve full state of a specific plan from MongoDB."""
    db = await get_db()
    return await _get_owned_plan(db, plan_id, current_user_id)


@router.patch("/{plan_id}")
async def update_plan(
    plan_id: str,
    body: PlanUpdateRequest,
    current_user_id: str = Depends(get_current_user_id),
):
    """Save plan edits after validating DAG order and cycle freedom."""
    db = await get_db()
    plan = await _get_owned_plan(db, plan_id, current_user_id)
    updated = dict(plan)
    if body.title is not None:
        updated["title"] = body.title.strip()[:80]
    if body.goal is not None:
        updated["goal"] = body.goal.strip()
    if body.success_criteria is not None:
        updated["success_criteria"] = [str(c)[:200] for c in body.success_criteria if str(c).strip()][:8]
    updated["steps"] = body.steps
    try:
        plan_build_service.validate_plan_dag(updated)
    except Exception as val_err:
        raise HTTPException(status_code=422, detail=f"Invalid plan DAG: {val_err}")
    await db.plans.update_one({"id": plan_id}, {"$set": updated})
    if updated.get("assistant_message_id"):
        await chat_service.update_message_plan(str(updated["assistant_message_id"]), updated, db=db)
    return updated


@router.post("/{plan_id}/execute")
async def execute_plan(
    plan_id: str,
    plan_data: dict,
    background_tasks: BackgroundTasks,
    current_user_id: str = Depends(get_current_user_id),
):
    """Validate and start autonomous plan build in the background."""
    try:
        plan_build_service.validate_plan_dag(plan_data)
    except Exception as val_err:
        raise HTTPException(status_code=422, detail=f"Invalid plan DAG: {val_err}")

    db = await get_db()
    existing = await db.plans.find_one({"id": plan_id})
    if existing and existing.get("user_id") != current_user_id:
        raise HTTPException(status_code=403, detail="Access denied")

    merged = dict(existing or {})
    merged.pop("_id", None)
    merged.update(plan_data)
    merged["id"] = plan_id
    merged["user_id"] = current_user_id
    merged["is_approved"] = True
    merged["run_state"] = "running"
    merged["status"] = "running"
    if not merged.get("run_id"):
        import uuid
        merged["run_id"] = f"run_{uuid.uuid4().hex[:10]}"

    await db.plans.update_one({"id": plan_id}, {"$set": merged}, upsert=True)
    background_tasks.add_task(_run_plan_bg, current_user_id, plan_id, merged)
    return {
        "status": "success",
        "run_id": merged["run_id"],
        "run_state": "running",
        "message": f"Execution started for plan {plan_id}",
    }


@router.post("/{plan_id}/pause")
async def pause_plan(
    plan_id: str,
    current_user_id: str = Depends(get_current_user_id),
):
    db = await get_db()
    await _get_owned_plan(db, plan_id, current_user_id)
    return await plan_build_service.pause_plan(plan_id, db=db)


@router.post("/{plan_id}/resume")
async def resume_plan(
    plan_id: str,
    background_tasks: BackgroundTasks,
    current_user_id: str = Depends(get_current_user_id),
):
    db = await get_db()
    plan = await _get_owned_plan(db, plan_id, current_user_id)
    background_tasks.add_task(_run_plan_bg, current_user_id, plan_id, plan)
    return {"status": "running", "plan_id": plan_id, "run_id": plan.get("run_id")}


@router.post("/{plan_id}/stop")
async def stop_plan(
    plan_id: str,
    current_user_id: str = Depends(get_current_user_id),
):
    db = await get_db()
    await _get_owned_plan(db, plan_id, current_user_id)
    return await plan_build_service.stop_plan(plan_id, db=db)


@router.post("/{plan_id}/steps/{step_id}/retry")
async def retry_step(
    plan_id: str,
    step_id: str,
    background_tasks: BackgroundTasks,
    current_user_id: str = Depends(get_current_user_id),
):
    db = await get_db()
    plan = await _get_owned_plan(db, plan_id, current_user_id)
    if not any(s.get("id") == step_id for s in plan.get("steps", [])):
        raise HTTPException(status_code=404, detail="Step not found")
    background_tasks.add_task(_run_plan_bg, current_user_id, plan_id, plan, step_id)
    return {"status": "running", "plan_id": plan_id, "step_id": step_id}


@router.post("/{plan_id}/steps/{step_id}/skip")
async def skip_step(
    plan_id: str,
    step_id: str,
    current_user_id: str = Depends(get_current_user_id),
):
    db = await get_db()
    plan = await _get_owned_plan(db, plan_id, current_user_id)
    if not any(s.get("id") == step_id for s in plan.get("steps", [])):
        raise HTTPException(status_code=404, detail="Step not found")
    return await plan_build_service.skip_step(plan_id, step_id, db=db)


@router.post("/{plan_id}/followup")
async def add_followup(
    plan_id: str,
    body: FollowUpRequest,
    current_user_id: str = Depends(get_current_user_id),
):
    """Append follow-up steps targeting the same project workspace."""
    db = await get_db()
    plan = await _get_owned_plan(db, plan_id, current_user_id)
    try:
        updated = await plan_build_service.append_followup_steps(plan, body.prompt)
    except Exception as val_err:
        raise HTTPException(status_code=422, detail=str(val_err))
    await db.plans.update_one({"id": plan_id}, {"$set": updated})
    if updated.get("assistant_message_id"):
        await chat_service.update_message_plan(str(updated["assistant_message_id"]), updated, db=db)
    await plan_build_service.emit_event(
        plan_id,
        "plan_ready",
        {"run_state": "draft", "title": updated.get("title"), "step_count": len(updated.get("steps", []))},
        run_id=updated.get("run_id"),
        db=db,
    )
    return updated


@router.get("/{plan_id}/events")
async def stream_plan_events(
    plan_id: str,
    since_seq: int = Query(0, ge=0),
    current_user_id: str = Depends(get_current_user_id),
):
    """Replay unseen SSE events after since_seq and stream live updates without duplicates."""
    db = await get_db()
    plan = await _get_owned_plan(db, plan_id, current_user_id)
    run_id = plan.get("run_id")

    async def _gen():
        last_seq = since_seq
        ctrl, queue = plan_build_service.subscribe(plan_id, run_id=run_id)
        try:
            missed = await plan_build_service.get_events_since(
                plan_id, since_seq=since_seq, run_id=run_id, db=db
            )
            for ev in missed:
                seq = int(ev.get("seq", 0))
                if seq <= last_seq:
                    continue
                last_seq = seq
                yield ServerSentEvent(
                    event=str(ev.get("event") or "log"),
                    id=str(seq),
                    data=json.dumps(ev),
                )
                if ev.get("event") == "run_done" and plan.get("run_state") in {
                    "completed", "completed_with_issues", "failed", "stopped", "paused"
                }:
                    return

            if plan.get("run_state") in {
                "completed", "completed_with_issues", "failed", "stopped", "paused"
            }:
                return

            while True:
                try:
                    ev = await asyncio.wait_for(queue.get(), timeout=15.0)
                except asyncio.TimeoutError:
                    yield ServerSentEvent(event="ping", data=json.dumps({"plan_id": plan_id}))
                    continue
                seq = int(ev.get("seq", 0))
                if seq <= last_seq:
                    continue
                last_seq = seq
                yield ServerSentEvent(
                    event=str(ev.get("event") or "log"),
                    id=str(seq),
                    data=json.dumps(ev),
                )
                if ev.get("event") == "run_done":
                    return
                if ev.get("event") == "run_done":
                    return
        finally:
            plan_build_service.unsubscribe(plan_id, queue)

    return EventSourceResponse(_gen())


@router.get("/{plan_id}/files")
async def get_plan_files(
    plan_id: str,
    current_user_id: str = Depends(get_current_user_id),
):
    """Return project file tree, badges, contents, and diffs."""
    db = await get_db()
    plan = await _get_owned_plan(db, plan_id, current_user_id)
    files = plan_build_service.list_project_files(plan_id, plan.get("files"))
    return {"plan_id": plan_id, "files": files}


@router.get("/{plan_id}/files/download")
async def download_plan_file(
    plan_id: str,
    path: str = Query(..., min_length=1),
    current_user_id: str = Depends(get_current_user_id),
):
    """Download a single project file (path-traversal protected)."""
    db = await get_db()
    await _get_owned_plan(db, plan_id, current_user_id)
    try:
        filename, content = plan_build_service.read_project_file(plan_id, path)
    except PermissionError as exc:
        raise HTTPException(status_code=403, detail=str(exc))
    except FileNotFoundError as exc:
        raise HTTPException(status_code=404, detail=str(exc))
    return Response(
        content=content.encode("utf-8"),
        media_type="text/plain; charset=utf-8",
        headers={"Content-Disposition": f'attachment; filename="{filename}"'},
    )


@router.get("/{plan_id}/files/zip")
async def download_plan_zip(
    plan_id: str,
    current_user_id: str = Depends(get_current_user_id),
):
    """Download the entire plan project workspace as a ZIP archive."""
    db = await get_db()
    plan = await _get_owned_plan(db, plan_id, current_user_id)
    zip_bytes = plan_build_service.build_project_zip(plan_id)
    safe_name = "".join(c if c.isalnum() or c in "-_" else "_" for c in str(plan.get("title") or plan_id))[:40]
    return Response(
        content=zip_bytes,
        media_type="application/zip",
        headers={"Content-Disposition": f'attachment; filename="{safe_name or plan_id}.zip"'},
    )


@router.post("/{plan_id}/steps/{step_id}/rollback")
async def rollback_plan_step(
    plan_id: str,
    step_id: str,
    current_user_id: str = Depends(get_current_user_id),
):
    """Rollback files modified by a specific plan step using its saved workspace checkpoint."""
    from app.services.agent_tools_service import agent_tools

    db = await get_db()
    await _get_owned_plan(db, plan_id, current_user_id)
    try:
        result = agent_tools.rollback_checkpoint(plan_id, step_id)
        return {"status": "rolled_back", "plan_id": plan_id, **result}
    except FileNotFoundError as exc:
        raise HTTPException(status_code=404, detail=str(exc))
    except PermissionError as exc:
        raise HTTPException(status_code=403, detail=str(exc))

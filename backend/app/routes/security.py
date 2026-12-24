import logging
from datetime import datetime, timezone
from fastapi import APIRouter, Depends, HTTPException, Request
from pydantic import BaseModel
from app.config import get_settings
from app.database import get_database
from app.routes.deps import get_current_user_id, get_current_token_hash
from app.services.redis_service import redis_service
from app.services.socket_manager import manager as socket_manager

logger = logging.getLogger(__name__)
router = APIRouter(prefix="/api/security", tags=["security"])


@router.get("/sessions")
async def get_active_sessions(
    request: Request,
    current_user_id: str = Depends(get_current_user_id),
    current_token_hash: str = Depends(get_current_token_hash),
):
    """Fetch all active, non-revoked sessions for the current user."""
    db = get_database()
    sessions_cursor = db.user_sessions.find({"user_id": current_user_id, "revoked": False})

    sessions = []
    async for s in sessions_cursor:
        sessions.append({
            "id": s["_id"],
            "device_name": s.get("device_name", "Unknown Device"),
            "browser": s.get("browser", "Unknown Browser"),
            "operating_system": s.get("operating_system", "Unknown OS"),
            "ip_address": s.get("ip_address", "Unknown IP"),
            "platform": s.get("platform", "Web"),
            "user_agent": s.get("user_agent", ""),
            "created_at": s["created_at"].isoformat() if isinstance(s.get("created_at"), datetime) else s.get("created_at"),
            "last_seen": s["last_seen"].isoformat() if isinstance(s.get("last_seen"), datetime) else s.get("last_seen"),
            "is_current": s["session_token_hash"] == current_token_hash,
            "is_active": s.get("is_active", True),
        })

    return {"status": "success", "sessions": sessions}


@router.delete("/sessions/revoke-all")
async def revoke_all_other_sessions(
    current_user_id: str = Depends(get_current_user_id),
    current_token_hash: str = Depends(get_current_token_hash),
):
    """Revoke all active sessions for the current user except the current active session."""
    db = get_database()
    sessions_cursor = db.user_sessions.find({
        "user_id": current_user_id,
        "session_token_hash": {"$ne": current_token_hash},
        "revoked": False,
    })

    revoked_hashes = []
    revoked_ids = []
    async for s in sessions_cursor:
        revoked_hashes.append(s["session_token_hash"])
        revoked_ids.append(s["_id"])

    if not revoked_ids:
        return {"status": "success", "message": "No other active sessions exist to revoke"}

    await db.user_sessions.update_many(
        {"_id": {"$in": revoked_ids}},
        {"$set": {
            "revoked": True,
            "is_active": False,
            "updated_at": datetime.now(timezone.utc),
        }},
    )

    for token_hash in revoked_hashes:
        await redis_service.set(f"revoked_token:{token_hash}", True, expire_seconds=86400)
        await socket_manager.disconnect_session(token_hash)

    await socket_manager.broadcast_to_user(
        current_user_id,
        {
            "type": "all_sessions_revoked_event",
            "timestamp": datetime.now(timezone.utc).isoformat(),
        },
    )
    try:
        from app.services.notification_dispatcher import emit_notification
        await emit_notification(
            db,
            current_user_id,
            title="Sessions revoked",
            message=f"Signed out of {len(revoked_ids)} other active session(s).",
            channel="security_alerts",
            severity="high",
        )
    except Exception as exc:
        logger.debug("Revoke-all notification skipped: %s", exc)

    logger.info(f"🔒 [SECURITY] User {current_user_id} revoked {len(revoked_ids)} other concurrent sessions")
    return {"status": "success", "message": f"Successfully revoked {len(revoked_ids)} other sessions"}


@router.delete("/sessions/{session_id}")
async def revoke_user_session(
    session_id: str,
    current_user_id: str = Depends(get_current_user_id),
):
    """Revoke a specific active session owned by the current user."""
    db = get_database()
    session = await db.user_sessions.find_one({"_id": session_id, "user_id": current_user_id})

    if not session:
        raise HTTPException(status_code=404, detail="Active session not found")

    token_hash = session["session_token_hash"]

    await db.user_sessions.update_one(
        {"_id": session_id},
        {"$set": {
            "revoked": True,
            "is_active": False,
            "updated_at": datetime.now(timezone.utc),
        }},
    )

    await redis_service.set(f"revoked_token:{token_hash}", True, expire_seconds=86400)
    await socket_manager.disconnect_session(token_hash)

    await socket_manager.broadcast_to_user(
        current_user_id,
        {
            "type": "session_revoked_event",
            "session_id": session_id,
            "timestamp": datetime.now(timezone.utc).isoformat(),
        },
    )
    try:
        from app.services.notification_dispatcher import emit_notification
        dev = session.get("device_name", "device")
        await emit_notification(
            db,
            current_user_id,
            title="Session revoked",
            message=f"Signed out session on {dev}.",
            channel="security_alerts",
            severity="info",
        )
    except Exception as exc:
        logger.debug("Session revoke notification skipped: %s", exc)

    logger.info(f"🔒 [SECURITY] Session {session_id} successfully revoked by user {current_user_id}")
    return {"status": "success", "message": "Session revoked and disconnected successfully"}


class SecuritySettingsUpdate(BaseModel):
    prompt_injection_protection: bool | None = None
    audit_trail_logging: bool | None = None


def _compute_posture(
    *,
    two_factor: bool,
    prompt_injection_protection: bool,
    audit_trail_logging: bool,
    active_sessions: int,
) -> tuple[str, str]:
    score = 0
    if prompt_injection_protection:
        score += 30
    if audit_trail_logging:
        score += 25
    if two_factor:
        score += 35
    if active_sessions <= 3:
        score += 10

    if score >= 95:
        return "A+", "2FA, prompt protection, and audit logging are active."
    if score >= 75:
        return "A", "Core protections active; review optional hardening."
    if score >= 55:
        return "B", "Enable 2FA to strengthen account protection."
    return "C", "Key security protections are turned off."


@router.get("/settings")
async def get_security_settings(
    current_user_id: str = Depends(get_current_user_id),
):
    """Fetch persisted security controls, true server capabilities, and computed posture grade."""
    db = get_database()
    user = await db.users.find_one({"_id": current_user_id})
    if not user:
        raise HTTPException(status_code=404, detail="User not found")

    sec = user.get("security_settings") or {}
    prompt_prot = bool(sec.get("prompt_injection_protection", True))
    audit_log = bool(sec.get("audit_trail_logging", True))
    two_factor = bool(user.get("two_factor", False))

    if hasattr(db.user_sessions, "count_documents"):
        active_sessions = await db.user_sessions.count_documents(
            {"user_id": current_user_id, "revoked": False}
        )
    else:
        active_sessions = 0
        async for _ in db.user_sessions.find({"user_id": current_user_id, "revoked": False}):
            active_sessions += 1

    grade, summary = _compute_posture(
        two_factor=two_factor,
        prompt_injection_protection=prompt_prot,
        audit_trail_logging=audit_log,
        active_sessions=active_sessions,
    )
    settings = get_settings()
    return {
        "status": "success",
        "security_settings": {
            "prompt_injection_protection": prompt_prot,
            "audit_trail_logging": audit_log,
            "sandboxed_execution": not settings.ALLOW_NATIVE_CODE_EXECUTION,
            "end_to_end_encryption": False,
        },
        "two_factor": two_factor,
        "active_session_count": active_sessions,
        "posture_grade": grade,
        "posture_summary": summary,
    }


@router.post("/settings")
async def update_security_settings(
    body: SecuritySettingsUpdate,
    current_user_id: str = Depends(get_current_user_id),
):
    """Persist per-user enforceable security settings."""
    db = get_database()
    user = await db.users.find_one({"_id": current_user_id})
    if not user:
        raise HTTPException(status_code=404, detail="User not found")

    current = user.get("security_settings") or {
        "prompt_injection_protection": True,
        "audit_trail_logging": True,
    }
    updates = {k: v for k, v in body.model_dump(exclude_unset=True).items() if v is not None}
    merged = {**current, **updates}

    await db.users.update_one(
        {"_id": current_user_id},
        {"$set": {"security_settings": merged, "updated_at": datetime.now(timezone.utc)}},
    )
    return {"status": "success", "security_settings": merged}

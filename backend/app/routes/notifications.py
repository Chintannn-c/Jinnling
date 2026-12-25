import logging
from datetime import datetime, timezone

from fastapi import APIRouter, Depends, HTTPException, Query, Request
from pydantic import BaseModel, Field

from app.database import get_db
from app.limiter import limiter
from app.routes.deps import get_current_user_id

logger = logging.getLogger(__name__)
router = APIRouter(prefix="/api/auth", tags=["notifications"])


class NotificationSettingsUpdateRequest(BaseModel):
    push: bool | None = None
    ai_alerts: bool | None = None
    security_alerts: bool | None = None
    model_failure: bool | None = None
    deployment: bool | None = None
    collaboration: bool | None = None
    email: bool | None = None
    sound: bool | None = None
    history_retention_days: int | None = None
    ai_alert_filtering: str | None = None
    quiet_hours_enabled: bool | None = None
    quiet_hours_start: str | None = None
    quiet_hours_end: str | None = None
    custom_webhook_url: str | None = None
    slack_webhook_url: str | None = None
    discord_webhook_url: str | None = None
    teams_webhook_url: str | None = None


@router.get("/notification-settings")
async def get_notification_settings(current_user_id: str = Depends(get_current_user_id)):
    """Fetch user's notification orchestration settings."""
    from app.services.notification_dispatcher import DEFAULT_NOTIFICATION_SETTINGS

    db = await get_db()
    user = await db.users.find_one({"_id": current_user_id})
    if not user:
        raise HTTPException(status_code=404, detail="User not found")

    settings = {**DEFAULT_NOTIFICATION_SETTINGS, **(user.get("notification_settings") or {})}
    return {"status": "success", "notification_settings": settings}


@router.post("/notification-settings/update")
async def update_notification_settings(
    request: NotificationSettingsUpdateRequest,
    current_user_id: str = Depends(get_current_user_id),
):
    """Update user's notification channels and webhook configurations globally."""
    from app.services.notification_dispatcher import (
        DEFAULT_NOTIFICATION_SETTINGS,
        WEBHOOK_FIELDS,
        validate_webhook_url_async,
    )
    from app.services.redis_service import redis_service
    from app.services.socket_manager import manager as socket_manager

    db = await get_db()
    user = await db.users.find_one({"_id": current_user_id})
    if not user:
        raise HTTPException(status_code=404, detail="User not found")

    current_settings = user.get("notification_settings") or {}
    updates = {}
    for field, val in request.model_dump(exclude_unset=True).items():
        if val is None:
            continue
        if field in WEBHOOK_FIELDS:
            try:
                updates[field] = await validate_webhook_url_async(str(val))
            except ValueError as exc:
                raise HTTPException(status_code=400, detail=f"{field}: {exc}")
        else:
            updates[field] = val

    merged = {**DEFAULT_NOTIFICATION_SETTINGS, **current_settings, **updates}

    await db.users.update_one(
        {"_id": current_user_id},
        {"$set": {"notification_settings": merged, "updated_at": datetime.now(timezone.utc)}},
    )

    ws_payload = {
        "type": "notification_settings_update",
        "notification_settings": merged,
        "timestamp": datetime.now(timezone.utc).isoformat(),
    }
    await socket_manager.broadcast_to_user(current_user_id, ws_payload)
    await redis_service.publish(f"notifications:user:{current_user_id}", ws_payload)

    return {
        "status": "success",
        "message": "Notification preferences synchronized",
        "notification_settings": merged,
    }


@router.get("/notifications")
async def list_notifications(
    limit: int = Query(default=20, ge=1, le=100),
    cursor: str | None = Query(default=None),
    current_user_id: str = Depends(get_current_user_id),
):
    """Prune expired alerts using retention window and return paginated recent notifications."""
    from app.services.notification_dispatcher import (
        DEFAULT_NOTIFICATION_SETTINGS,
        prune_expired_notifications,
    )

    db = await get_db()
    user = await db.users.find_one({"_id": current_user_id})
    if not user:
        raise HTTPException(status_code=404, detail="User not found")
    settings = {**DEFAULT_NOTIFICATION_SETTINGS, **(user.get("notification_settings") or {})}
    await prune_expired_notifications(db, current_user_id, settings.get("history_retention_days", 30))

    items = []
    next_cursor = None
    if hasattr(db, "notifications"):
        query: dict = {"user_id": current_user_id}
        if cursor:
            try:
                cursor_dt = datetime.fromisoformat(cursor.replace("Z", "+00:00"))
                query["created_at"] = {"$lt": cursor_dt}
            except ValueError:
                raise HTTPException(status_code=400, detail="Invalid cursor format.")

        db_cursor = db.notifications.find(query)
        if hasattr(db_cursor, "sort"):
            db_cursor = db_cursor.sort("created_at", -1)
        if hasattr(db_cursor, "limit"):
            db_cursor = db_cursor.limit(limit + 1)
        async for doc in db_cursor:
            created = doc.get("created_at")
            iso = created.isoformat() if isinstance(created, datetime) else str(created or "")
            items.append({
                "id": doc.get("id", ""),
                "title": doc.get("title", ""),
                "message": doc.get("message", ""),
                "channel": doc.get("channel", "ai_alerts"),
                "severity": doc.get("severity", "info"),
                "is_read": bool(doc.get("is_read", False)),
                "timestamp": iso,
            })
            if len(items) > limit:
                break
        if len(items) > limit:
            items = items[:limit]
            next_cursor = items[-1]["timestamp"]
    return {"status": "success", "notifications": items, "next_cursor": next_cursor}


@router.post("/notifications/test")
@limiter.limit("10/hour")
async def send_test_notification(
    request: Request,
    current_user_id: str = Depends(get_current_user_id),
):
    """Emit a real test notification through the user's configured channels and webhooks."""
    from app.services.notification_dispatcher import emit_notification

    db = await get_db()
    user = await db.users.find_one({"_id": current_user_id})
    if not user:
        raise HTTPException(status_code=404, detail="User not found")

    result = await emit_notification(
        db,
        current_user_id,
        title="Jinnling Test Alert",
        message="Real delivery check from your configured notification channels.",
        channel="ai_alerts",
        severity="info",
    )
    return {"status": "success", **result}


class FcmTokenRequest(BaseModel):
    token: str = Field(..., min_length=16, max_length=4096)


@router.post("/fcm-token")
async def register_fcm_token(
    body: FcmTokenRequest,
    current_user_id: str = Depends(get_current_user_id),
):
    """Register an FCM device token for the authenticated user (reassigned if previously on another account)."""
    db = await get_db()
    tok = body.token.strip()
    if not tok:
        raise HTTPException(status_code=400, detail="Empty FCM token.")
    # Prevent cross-account notification leakage on shared devices.
    await db.users.update_many(
        {"_id": {"$ne": current_user_id}, "fcm_tokens": tok},
        {"$pull": {"fcm_tokens": tok}},
    )
    await db.users.update_one(
        {"_id": current_user_id},
        {"$addToSet": {"fcm_tokens": tok}, "$set": {"updated_at": datetime.now(timezone.utc)}},
    )
    return {"status": "success"}


@router.delete("/fcm-token")
async def unregister_fcm_token(
    body: FcmTokenRequest,
    current_user_id: str = Depends(get_current_user_id),
):
    """Remove an FCM device token on logout."""
    db = await get_db()
    await db.users.update_one(
        {"_id": current_user_id},
        {"$pull": {"fcm_tokens": body.token.strip()}},
    )
    return {"status": "success"}

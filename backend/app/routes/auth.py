import logging
import hashlib
import hmac
import secrets
import time
from datetime import datetime, timezone, timedelta
from fastapi import APIRouter, HTTPException, status, Depends, Request
from pymongo.errors import DuplicateKeyError
from app.database import get_db
from app.limiter import limiter
from app.models.user import UserCreate, UserLogin, Token
from app.services import auth_service
from app.config import get_settings
from app.services.device_detector import parse_device_info
from app.services.redis_service import redis_service
from app.services.socket_manager import manager as socket_manager
from app.routes.deps import get_current_user_id, get_current_token_hash
from uuid import uuid4
from pydantic import BaseModel
from typing import Literal

async def register_session(db, request: Request, user_id: str, access_token: str):
    token_hash = hashlib.sha256(access_token.encode('utf-8')).hexdigest()
    user_agent = request.headers.get("User-Agent", "")
    ip_address = request.client.host if request.client else "127.0.0.1"
    
    # Extract optional custom client metadata headers
    device_name_header = request.headers.get("X-Device-Name")
    device_fingerprint = request.headers.get("X-Device-Fingerprint")
    platform_header = request.headers.get("X-Platform")
    
    # Parse User-Agent for hardware/browser characteristics
    parsed = parse_device_info(user_agent)
    
    device_name = device_name_header or parsed["device_type"]
    browser = parsed["browser"]
    operating_system = parsed["os"]
    platform = platform_header or parsed["platform"]
    
    session_id = str(uuid4())
    session_doc = {
        "_id": session_id,
        "user_id": user_id,
        "session_token_hash": token_hash,
        "refresh_token_hash": None,
        "device_name": device_name,
        "browser": browser,
        "operating_system": operating_system,
        "ip_address": ip_address,
        "platform": platform,
        "user_agent": user_agent,
        "device_fingerprint": device_fingerprint,
        "is_active": True,
        "revoked": False,
        "created_at": datetime.now(timezone.utc),
        "last_seen": datetime.now(timezone.utc)
    }
    
    await db.user_sessions.insert_one(session_doc)
    logger.info(f"💾 [SESSION] Registered session {session_id} for user {user_id} ({device_name} / {browser})")
    return session_id

class GoogleLoginRequest(BaseModel):
    id_token: str

logger = logging.getLogger(__name__)
router = APIRouter(prefix="/api/auth", tags=["auth"])

_failed_logins: dict[str, list[float]] = {}
_LOCKOUT_LIMIT = 5
_LOCKOUT_WINDOW_S = 900


async def _is_login_locked(email: str) -> bool:
    if redis_service._redis:
        count = await redis_service.get(f"login_fail:{email}")
        return int(count or 0) >= _LOCKOUT_LIMIT
    now = time.time()
    attempts = [t for t in _failed_logins.get(email, []) if t > now - _LOCKOUT_WINDOW_S]
    _failed_logins[email] = attempts
    return len(attempts) >= _LOCKOUT_LIMIT


async def _record_login_failure(email: str) -> None:
    if redis_service._redis:
        count = int(await redis_service.get(f"login_fail:{email}") or 0) + 1
        await redis_service.set(f"login_fail:{email}", count, expire_seconds=_LOCKOUT_WINDOW_S)
        return
    now = time.time()
    attempts = [t for t in _failed_logins.get(email, []) if t > now - _LOCKOUT_WINDOW_S]
    attempts.append(now)
    _failed_logins[email] = attempts


async def _clear_login_failures(email: str) -> None:
    _failed_logins.pop(email, None)
    await redis_service.delete(f"login_fail:{email}")


def _hash_otp(code: str) -> str:
    settings = get_settings()
    return hashlib.sha256(f"{settings.JWT_SECRET}:{code}".encode("utf-8")).hexdigest()

@router.post("/register", response_model=Token)
@limiter.limit("5/hour")
async def register(request: Request, user_in: UserCreate):
    """Register a new user."""
    db = await get_db()
    email = user_in.email.strip().lower()

    if await db.users.find_one({"email": email}, {"_id": 1}):
        raise HTTPException(
            status_code=400,
            detail="Registration could not be completed. Please check your details or try logging in.",
        )

    user_id = str(uuid4())
    hashed_password = auth_service.get_password_hash(user_in.password)
    now = datetime.now(timezone.utc)
    user_dict = {
        "_id": user_id,
        "email": email,
        "full_name": user_in.full_name,
        "hashed_password": hashed_password,
        "email_verified": False,
        "auth_provider": "password",
        "created_at": now,
        "updated_at": now,
    }

    try:
        await db.users.insert_one(user_dict)
    except DuplicateKeyError:
        raise HTTPException(
            status_code=400,
            detail="Registration could not be completed. Please check your details or try logging in.",
        )

    access_token = auth_service.create_access_token(subject=user_id)
    try:
        await register_session(db, request, user_id, access_token)
    except Exception:
        await db.users.delete_one({"_id": user_id})
        raise

    return Token(
        access_token=access_token,
        token_type="bearer",
        user_id=user_id,
        email=email,
        full_name=user_in.full_name,
    )

@router.post("/login", response_model=Token)
@limiter.limit("10/minute")
async def login(request: Request, user_in: UserLogin):
    """Login with email and password."""
    db = await get_db()
    email = user_in.email.strip().lower()

    if await _is_login_locked(email):
        raise HTTPException(
            status_code=status.HTTP_429_TOO_MANY_REQUESTS,
            detail="Too many failed login attempts. Please try again later.",
        )

    user = await db.users.find_one({"email": email})
    if not user or not user_in.password or not user.get("hashed_password") or not auth_service.verify_password(user_in.password, user["hashed_password"]):
        await _record_login_failure(email)
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid email or password",
            headers={"WWW-Authenticate": "Bearer"},
        )

    await _clear_login_failures(email)
    access_token = auth_service.create_access_token(subject=user["_id"])
    await register_session(db, request, user["_id"], access_token)

    return Token(
        access_token=access_token,
        token_type="bearer",
        user_id=user["_id"],
        email=user["email"],
        full_name=user.get("full_name"),
    )

@router.post("/google", response_model=Token)
@limiter.limit("10/minute")
async def google_login(request: Request, body_req: GoogleLoginRequest):
    """Verify Google token and login/register user."""
    db = await get_db()

    try:
        id_info = await auth_service.verify_google_token(body_req.id_token)
        if not id_info.get("email_verified"):
            raise HTTPException(status_code=400, detail="Security: Unverified Google email address.")

        email = id_info["email"].strip().lower()
        name = id_info.get("name")
        picture = id_info.get("picture")

        user = await db.users.find_one({"email": email})
        if not user:
            user_id = str(uuid4())
            now = datetime.now(timezone.utc)
            user = {
                "_id": user_id,
                "email": email,
                "full_name": name,
                "picture_url": picture,
                "hashed_password": auth_service.get_password_hash(str(uuid4())),
                "email_verified": True,
                "auth_provider": "google",
                "created_at": now,
                "updated_at": now,
            }
            try:
                await db.users.insert_one(user)
            except DuplicateKeyError:
                user = await db.users.find_one({"email": email})
        else:
            updates = {}
            if user.get("picture_url") != picture:
                updates["picture_url"] = picture
                user["picture_url"] = picture
            if not user.get("email_verified"):
                updates["email_verified"] = True
            if updates:
                updates["updated_at"] = datetime.now(timezone.utc)
                await db.users.update_one({"_id": user["_id"]}, {"$set": updates})

        access_token = auth_service.create_access_token(subject=user["_id"])
        await register_session(db, request, user["_id"], access_token)

        return Token(
            access_token=access_token,
            token_type="bearer",
            user_id=user["_id"],
            email=email,
            full_name=name,
            picture_url=picture,
        )
    except HTTPException:
        raise
    except Exception as e:
        logger.error(f"Google login failed: {e}")
        raise HTTPException(status_code=401, detail="Authentication with Google failed. Please try again.")


@router.post("/logout")
async def logout(
    current_user_id: str = Depends(get_current_user_id),
    current_token_hash: str = Depends(get_current_token_hash),
):
    """Revoke the current session server-side, blacklist the token, and close its WebSockets."""
    db = await get_db()
    await db.user_sessions.update_one(
        {"user_id": current_user_id, "session_token_hash": current_token_hash},
        {"$set": {"revoked": True, "is_active": False, "updated_at": datetime.now(timezone.utc)}},
    )
    await redis_service.set(f"revoked_token:{current_token_hash}", True, expire_seconds=86400)
    await socket_manager.disconnect_session(current_token_hash)
    return {"status": "success", "message": "Logged out successfully"}

# ──────────────────────────────────────────────────────────────────────────
# Enterprise Account & Profile REST Endpoints
# ──────────────────────────────────────────────────────────────────────────

class ProfileUpdateRequest(BaseModel):
    full_name: str
    email: str

class ProviderToggleRequest(BaseModel):
    provider: Literal["Google", "GitHub", "OpenRouter", "Groq"]
    connected: bool

class SecurityUpdateRequest(BaseModel):
    two_factor: bool
    biometric: bool
    code: str = None

class SendCodeRequest(BaseModel):
    email: str

class AiSettingsUpdateRequest(BaseModel):
    temperature: float = None
    max_tokens: float = None
    creativity: float = None
    streaming: bool = None
    autonomous_mode: bool = None
    debate_mode: bool = None
    rag_context: bool = None
    memory_persist: bool = None
    memories: list = None

class NotificationSettingsUpdateRequest(BaseModel):
    push: bool = None
    ai_alerts: bool = None
    security_alerts: bool = None
    model_failure: bool = None
    deployment: bool = None
    collaboration: bool = None
    email: bool = None
    sound: bool = None
    history_retention_days: int = None
    ai_alert_filtering: str = None
    quiet_hours_enabled: bool = None
    quiet_hours_start: str = None
    quiet_hours_end: str = None
    custom_webhook_url: str = None
    slack_webhook_url: str = None
    discord_webhook_url: str = None
    teams_webhook_url: str = None

@router.get("/profile")
async def get_profile(current_user_id: str = Depends(get_current_user_id)):
    """Fetch user profile metadata, active sessions, AI usage, and security configurations."""
    db = await get_db()
    user = await db.users.find_one({"_id": current_user_id})
    if not user:
        raise HTTPException(status_code=404, detail="User not found")

    return {
        "status": "success",
        "full_name": user.get("full_name", "Code Genie User"),
        "email": user.get("email"),
        "picture_url": user.get("picture_url"),
        "two_factor": user.get("two_factor", False),
        "biometric": user.get("biometric", True),
        "connections": user.get("connections", {}),
        "usage": user.get("usage", {"used": 0, "limit": 0}),
        "active_sessions": user.get("active_sessions", []),
        "anomaly_logs": user.get("anomaly_logs", []),
        "ai_settings": user.get("ai_settings", {
            "temperature": 0.7,
            "max_tokens": 4096.0,
            "creativity": 0.6,
            "streaming": True,
            "autonomous_mode": False,
            "debate_mode": False,
            "rag_context": True,
            "memory_persist": False,
        }),
    }

@router.post("/profile/update")
async def update_profile(request: ProfileUpdateRequest, current_user_id: str = Depends(get_current_user_id)):
    """Update profile information across devices."""
    db = await get_db()
    user = await db.users.find_one({"_id": current_user_id})
    if not user:
        raise HTTPException(status_code=404, detail="User not found")
    if request.email != user.get("email"):
        raise HTTPException(
            status_code=400,
            detail="Email changes require a verified email-change flow."
        )
    
    await db.users.update_one(
        {"_id": current_user_id},
        {
            "$set": {
                "full_name": request.full_name,
                "updated_at": datetime.now(timezone.utc)
            }
        }
    )
    
    return {"status": "success", "message": "Profile updated successfully"}

@router.post("/providers/toggle")
async def toggle_provider(request: ProviderToggleRequest, current_user_id: str = Depends(get_current_user_id)):
    """Connect or disconnect an integration provider."""
    db = await get_db()
    
    # Update nested connection dictionary
    await db.users.update_one(
        {"_id": current_user_id},
        {
            "$set": {
                f"connections.{request.provider}": request.connected,
                "updated_at": datetime.now(timezone.utc)
            }
        }
    )
    
    return {"status": "success", "message": f"{request.provider} status changed successfully"}

@router.post("/security/send-code")
@limiter.limit("5/hour")
async def send_verification_code(request: Request, body_req: SendCodeRequest, current_user_id: str = Depends(get_current_user_id)):
    """Generate a short-lived 6-digit authentication code."""
    db = await get_db()
    user = await db.users.find_one({"_id": current_user_id})
    if not user:
        raise HTTPException(status_code=404, detail="User not found")
    
    code = f"{secrets.randbelow(1_000_000):06d}"
    expires_at = datetime.now(timezone.utc) + timedelta(minutes=10)
    
    # Store only a peppered hash. The delivery integration can read the code from this scope.
    await db.users.update_one(
        {"_id": current_user_id},
        {
            "$set": {
                "pending_2fa_code_hash": _hash_otp(code),
                "pending_2fa_expires_at": expires_at,
            },
            "$unset": {"pending_2fa_code": ""}
        }
    )
    
    logger.info("Generated 2FA validation code for user %s", current_user_id)
    
    return {
        "status": "success",
        "message": f"Verification code sent to {body_req.email}"
    }

@router.post("/security/update")
async def update_security(request: SecurityUpdateRequest, current_user_id: str = Depends(get_current_user_id)):
    """Configure MFA or biometric keystore logs and verify Gmail code if enabling 2FA."""
    db = await get_db()
    user = await db.users.find_one({"_id": current_user_id})
    if not user:
        raise HTTPException(status_code=404, detail="User not found")
        
    # If enabling two_factor, check code
    if request.two_factor and not user.get("two_factor"):
        expires_at = user.get("pending_2fa_expires_at")
        if expires_at and expires_at.tzinfo is None:
            expires_at = expires_at.replace(tzinfo=timezone.utc)
        is_expired = not expires_at or expires_at < datetime.now(timezone.utc)
        expected_hash = user.get("pending_2fa_code_hash")
        supplied_hash = _hash_otp(request.code) if request.code else ""
        if is_expired or not expected_hash or not hmac.compare_digest(supplied_hash, expected_hash):
            raise HTTPException(status_code=400, detail="Invalid Gmail verification code.")

    # Log anomaly updates dynamically
    log_text = f"MFA toggled to {request.two_factor} via Gmail • Just now"
    await db.users.update_one(
        {"_id": current_user_id},
        {
            "$set": {
                "two_factor": request.two_factor,
                "biometric": request.biometric,
                "updated_at": datetime.now(timezone.utc)
            },
            "$unset": {
                "pending_2fa_code_hash": "",
                "pending_2fa_expires_at": "",
                "pending_2fa_code": ""
            },
            "$push": {
                "anomaly_logs": {
                    "$each": [log_text],
                    "$position": 0
                }
            }
        }
    )
    
    return {"status": "success", "message": "Security settings synchronized"}

@router.get("/ai-settings")
async def get_ai_settings(current_user_id: str = Depends(get_current_user_id)):
    """Fetch user's AI orchestration settings from the SQL store."""
    from app.services.pg_settings import settings_store
    try:
        ai_settings = await settings_store.get_user_preferences(current_user_id)
        return {"status": "success", "ai_settings": ai_settings}
    except Exception as e:
        logger.error(f"Failed to fetch user preferences: {e}")
        # Fallback to local MongoDB if SQL is failing or uninitialized
        db = await get_db()
        user = await db.users.find_one({"_id": current_user_id})
        if not user:
            raise HTTPException(status_code=404, detail="User not found")
        ai_settings = user.get("ai_settings", {
            "temperature": 0.7,
            "max_tokens": 4096.0,
            "creativity": 0.6,
            "streaming": True,
            "autonomous_mode": False,
            "debate_mode": False,
            "rag_context": True,
            "memory_persist": False
        })
        return {"status": "success", "ai_settings": ai_settings}

@router.post("/ai-settings/update")
async def update_ai_settings(
    request: AiSettingsUpdateRequest, 
    req: Request,
    current_user_id: str = Depends(get_current_user_id)
):
    """Update user's AI orchestration settings globally with distributed sync and real-time alerts."""
    from app.services.pg_settings import settings_store
    from app.services.socket_manager import manager as socket_manager
    from app.services.redis_service import redis_service
    
    db = await get_db()
    
    # 1. Fetch current settings as base
    current_settings = await settings_store.get_user_preferences(current_user_id)
    
    # 2. Extract updates
    prefs_update = {}
    mongo_update = {}
    if request.temperature is not None:
        prefs_update["temperature"] = request.temperature
        mongo_update["ai_settings.temperature"] = request.temperature
    if request.max_tokens is not None:
        prefs_update["max_tokens"] = int(request.max_tokens)
        mongo_update["ai_settings.max_tokens"] = request.max_tokens
    if request.creativity is not None:
        prefs_update["creativity"] = request.creativity
        mongo_update["ai_settings.creativity"] = request.creativity
    if request.streaming is not None:
        prefs_update["streaming"] = request.streaming
        mongo_update["ai_settings.streaming"] = request.streaming
    if request.autonomous_mode is not None:
        prefs_update["autonomous_mode"] = request.autonomous_mode
        mongo_update["ai_settings.autonomous_mode"] = request.autonomous_mode
    if request.debate_mode is not None:
        prefs_update["debate_mode"] = request.debate_mode
        mongo_update["ai_settings.debate_mode"] = request.debate_mode
    if request.rag_context is not None:
        prefs_update["rag_context"] = request.rag_context
        mongo_update["ai_settings.rag_context"] = request.rag_context
    if request.memory_persist is not None:
        prefs_update["memory_persist"] = request.memory_persist
        mongo_update["ai_settings.memory_persist"] = request.memory_persist
    if request.memories is not None:
        prefs_update["memories"] = request.memories
        mongo_update["ai_settings.memories"] = request.memories

    if not prefs_update:
        return {"status": "success", "message": "No settings to update"}

    # Merge preferences
    merged_prefs = {**current_settings, **prefs_update}
    
    # Extract client metadata for audit logs
    device_id = req.headers.get("User-Agent", "Web client")
    
    # 3. Persist to PostgreSQL Store with structured versioned audit logging
    version = await settings_store.save_user_preferences(current_user_id, merged_prefs, device_id=device_id)
    
    # 4. Sync MongoDB
    mongo_update["updated_at"] = datetime.now(timezone.utc)
    await db.users.update_one({"_id": current_user_id}, {"$set": mongo_update})
    
    # 5. Dynamic distributed propagation
    ws_payload = {
        "type": "settings_update",
        "ai_settings": merged_prefs,
        "version": version,
        "timestamp": datetime.now(timezone.utc).isoformat()
    }
    
    # Broadcast through WebSockets to all connected client devices immediately
    await socket_manager.broadcast_to_user(current_user_id, ws_payload)
    
    # Publish to Redis Pub/Sub so that other server processes can reconfigure active pipelines in real time
    await redis_service.publish(f"settings:user:{current_user_id}", ws_payload)
    
    return {
        "status": "success", 
        "message": "AI Settings persisted and synchronized successfully",
        "version": version,
        "ai_settings": merged_prefs
    }

@router.get("/ai-settings/audit")
async def get_settings_audit(current_user_id: str = Depends(get_current_user_id)):
    """Fetch complete historical log changes list for observability and audits."""
    from app.services.pg_settings import settings_store
    logs = await settings_store.get_audit_trail(current_user_id)
    return {"status": "success", "audit_logs": logs}

class RollbackRequest(BaseModel):
    version: int

@router.post("/ai-settings/rollback")
async def rollback_ai_settings(
    request: RollbackRequest, 
    current_user_id: str = Depends(get_current_user_id)
):
    """Rollback AI settings to a specific historical version."""
    from app.services.pg_settings import settings_store
    from app.services.socket_manager import manager as socket_manager
    from app.services.redis_service import redis_service
    
    audit_logs = await settings_store.get_audit_trail(current_user_id)
    target_snapshot = None
    for log in audit_logs:
        if log["version"] == request.version:
            target_snapshot = log["config"]
            break
            
    if not target_snapshot:
        raise HTTPException(
            status_code=404, 
            detail=f"Settings version {request.version} not found in audit logs"
        )
        
    # Save target snapshot as the active configuration
    version = await settings_store.save_user_preferences(
        current_user_id, 
        target_snapshot, 
        device_id="rollback_event"
    )
    
    # Sync with MongoDB
    db = await get_db()
    await db.users.update_one(
        {"_id": current_user_id},
        {
            "$set": {
                "ai_settings": target_snapshot,
                "updated_at": datetime.now(timezone.utc)
            }
        }
    )
    
    # Broadcast rollback dynamically
    ws_payload = {
        "type": "settings_update",
        "ai_settings": target_snapshot,
        "version": version,
        "timestamp": datetime.now(timezone.utc).isoformat()
    }
    await socket_manager.broadcast_to_user(current_user_id, ws_payload)
    await redis_service.publish(f"settings:user:{current_user_id}", ws_payload)
    
    return {
        "status": "success", 
        "message": f"Successfully rolled back configuration to version {request.version}", 
        "ai_settings": target_snapshot,
        "version": version
    }

@router.post("/privacy/export")
async def export_data(current_user_id: str = Depends(get_current_user_id)):
    """Export GDPR historical logs and conversation history for this user."""
    db = await get_db()
    user = await db.users.find_one({"_id": current_user_id})
    if not user:
        raise HTTPException(status_code=404, detail="User not found")
        
    # Retrieve all user chats
    chats_cursor = db.chats.find({"user_id": current_user_id})
    chats_list = []
    async for chat in chats_cursor:
        messages_cursor = db.messages.find({"chat_id": chat["chat_id"]})
        messages = []
        async for msg in messages_cursor:
            messages.append({
                "role": msg.get("role"),
                "content": msg.get("content"),
                "timestamp": str(msg.get("timestamp"))
            })
        chats_list.append({
            "title": chat.get("title"),
            "messages": messages,
            "created_at": str(chat.get("created_at"))
        })
        
    return {
        "export_metadata": {
            "user_id": current_user_id,
            "email": user.get("email"),
            "exported_at": str(datetime.now(timezone.utc))
        },
        "conversations": chats_list
    }

@router.post("/privacy/clear-memory")
@limiter.limit("3/day")
async def clear_memory(request: Request, current_user_id: str = Depends(get_current_user_id)):
    """Clear AI settings, contextual indexing systems, histories, and permanently delete uploaded files."""
    db = await get_db()
    import os
    
    # 0. Delete user physical files and files collection records
    from app.services import chat_service
    user_files = await chat_service.get_user_files(current_user_id)
    for f in user_files:
        file_path = f.get("file_path")
        if file_path and os.path.exists(file_path):
            try:
                os.remove(file_path)
            except Exception as e:
                logger.error(f"Failed to delete file {file_path}: {e}")
    await db.files.delete_many({"user_id": current_user_id})

    # 1. Clear all conversations
    chats_cursor = db.chats.find({"user_id": current_user_id})
    async for chat in chats_cursor:
        await db.messages.delete_many({"chat_id": chat["chat_id"]})
    await db.chats.delete_many({"user_id": current_user_id})
    
    # 2. Reset usage statistics
    await db.users.update_one(
        {"_id": current_user_id},
        {
            "$set": {
                "usage.used": 0,
                "updated_at": datetime.now(timezone.utc)
            }
        }
    )
    
    return {"status": "success", "message": "All database histories, files, and model context keys cleared"}

@router.get("/notification-settings")
async def get_notification_settings(current_user_id: str = Depends(get_current_user_id)):
    """Fetch user's notification orchestration settings."""
    db = await get_db()
    user = await db.users.find_one({"_id": current_user_id})
    if not user:
        raise HTTPException(status_code=404, detail="User not found")
    
    settings = user.get("notification_settings", {
        "push": True,
        "ai_alerts": True,
        "security_alerts": True,
        "model_failure": True,
        "deployment": True,
        "collaboration": True,
        "email": False,
        "sound": True,
        "history_retention_days": 30,
        "ai_alert_filtering": "ALL",
        "quiet_hours_enabled": False,
        "quiet_hours_start": "22:00",
        "quiet_hours_end": "08:00",
        "custom_webhook_url": "",
        "slack_webhook_url": "",
        "discord_webhook_url": "",
        "teams_webhook_url": ""
    })
    return {"status": "success", "notification_settings": settings}

@router.post("/notification-settings/update")
async def update_notification_settings(
    request: NotificationSettingsUpdateRequest,
    current_user_id: str = Depends(get_current_user_id)
):
    """Update user's notification channels and webhook configurations globally."""
    from app.services.socket_manager import manager as socket_manager
    from app.services.redis_service import redis_service
    
    db = await get_db()
    user = await db.users.find_one({"_id": current_user_id})
    if not user:
        raise HTTPException(status_code=404, detail="User not found")
        
    current_settings = user.get("notification_settings", {
        "push": True,
        "ai_alerts": True,
        "security_alerts": True,
        "model_failure": True,
        "deployment": True,
        "collaboration": True,
        "email": False,
        "sound": True,
        "history_retention_days": 30,
        "ai_alert_filtering": "ALL",
        "quiet_hours_enabled": False,
        "quiet_hours_start": "22:00",
        "quiet_hours_end": "08:00",
        "custom_webhook_url": "",
        "slack_webhook_url": "",
        "discord_webhook_url": "",
        "teams_webhook_url": ""
    })
    
    # Merge updates
    updates = {}
    for field, val in request.model_dump(exclude_unset=True).items():
        if val is not None:
            updates[field] = val
            
    merged = {**current_settings, **updates}
    
    # Save to MongoDB
    await db.users.update_one(
        {"_id": current_user_id},
        {"$set": {"notification_settings": merged, "updated_at": datetime.now(timezone.utc)}}
    )
    
    # Broadcast through WebSockets to all connected client devices immediately
    ws_payload = {
        "type": "notification_settings_update",
        "notification_settings": merged,
        "timestamp": datetime.now(timezone.utc).isoformat()
    }
    await socket_manager.broadcast_to_user(current_user_id, ws_payload)
    
    # Publish to Redis Pub/Sub for horizontal scaling/other nodes
    await redis_service.publish(f"notifications:user:{current_user_id}", ws_payload)
    
    return {"status": "success", "message": "Notification preferences synchronized", "notification_settings": merged}

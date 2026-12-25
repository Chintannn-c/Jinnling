import asyncio
import logging
import hashlib
import hmac
import os
import secrets
import smtplib
import time
from email.message import EmailMessage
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
from pydantic import BaseModel, EmailStr, field_validator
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
    otp_code: str | None = None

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
    # ponytail: cap in-memory lockout map to prevent unbounded growth; Redis handles prod.
    if len(_failed_logins) > 5000:
        stale = [k for k, ts in _failed_logins.items() if not ts or ts[-1] <= now - _LOCKOUT_WINDOW_S]
        for k in stale:
            _failed_logins.pop(k, None)
    attempts = [t for t in _failed_logins.get(email, []) if t > now - _LOCKOUT_WINDOW_S]
    attempts.append(now)
    _failed_logins[email] = attempts


async def _clear_login_failures(email: str) -> None:
    _failed_logins.pop(email, None)
    await redis_service.delete(f"login_fail:{email}")


def _hash_otp(code: str) -> str:
    settings = get_settings()
    return hashlib.sha256(f"{settings.JWT_SECRET}:{code}".encode("utf-8")).hexdigest()


def _send_smtp_sync(to_email: str, code: str) -> None:
    settings = get_settings()
    msg = EmailMessage()
    msg["Subject"] = "Your Jinnling verification code"
    msg["From"] = settings.SMTP_FROM_EMAIL or settings.SMTP_USERNAME
    msg["To"] = to_email
    msg.set_content(
        f"Your Jinnling 2FA verification code is: {code}\n\n"
        "This code expires in 10 minutes. If you did not request it, ignore this email."
    )
    with smtplib.SMTP(settings.SMTP_HOST, settings.SMTP_PORT, timeout=10) as smtp:
        if settings.SMTP_USE_TLS:
            smtp.starttls()
        if settings.SMTP_USERNAME and settings.SMTP_PASSWORD:
            smtp.login(settings.SMTP_USERNAME, settings.SMTP_PASSWORD)
        smtp.send_message(msg)


async def _send_otp_email(to_email: str, code: str) -> None:
    settings = get_settings()
    if not settings.SMTP_HOST:
        if settings.is_production:
            raise HTTPException(
                status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
                detail="Email delivery is not configured on the server.",
            )
        logger.warning(
            "[DEV 2FA] SMTP_HOST not set. Verification code for %s: %s",
            to_email,
            code,
        )
        return
    try:
        await asyncio.to_thread(_send_smtp_sync, to_email, code)
    except Exception as e:
        logger.error("Failed to send 2FA email to %s: %s", to_email, e)
        raise HTTPException(
            status_code=status.HTTP_502_BAD_GATEWAY,
            detail="Failed to send verification email. Please try again later.",
        )


def _is_otp_valid(user: dict, supplied_code: str | None) -> bool:
    if not supplied_code:
        return False
    expires_at = user.get("pending_2fa_expires_at")
    if not expires_at:
        return False
    if isinstance(expires_at, str):
        return False
    if expires_at.tzinfo is None:
        expires_at = expires_at.replace(tzinfo=timezone.utc)
    if expires_at < datetime.now(timezone.utc):
        return False
    expected_hash = user.get("pending_2fa_code_hash")
    if not expected_hash:
        return False
    return hmac.compare_digest(_hash_otp(supplied_code.strip()), expected_hash)


async def _issue_2fa_otp(db, user: dict) -> None:
    code = f"{secrets.randbelow(1_000_000):06d}"
    expires_at = datetime.now(timezone.utc) + timedelta(minutes=10)
    await db.users.update_one(
        {"_id": user["_id"]},
        {
            "$set": {
                "pending_2fa_code_hash": _hash_otp(code),
                "pending_2fa_expires_at": expires_at,
            },
            "$unset": {"pending_2fa_code": ""},
        },
    )
    await _send_otp_email(user["email"], code)

class CheckEmailRequest(BaseModel):
    email: EmailStr

    @field_validator("email", mode="before")
    @classmethod
    def _normalize_email(cls, value: str) -> str:
        return value.strip().lower() if isinstance(value, str) else value


@router.post("/check-email")
@limiter.limit("10/minute")
async def check_email(request: Request, body_req: CheckEmailRequest):
    """Check whether an email address is already registered."""
    db = await get_db()
    email = body_req.email.strip().lower()
    existing = await db.users.find_one({"email": email}, {"_id": 1})
    return {"exists": existing is not None}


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
    hashed_password = await asyncio.to_thread(auth_service.get_password_hash, user_in.password)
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
    pw_ok = bool(
        user
        and user_in.password
        and user.get("hashed_password")
        and await asyncio.to_thread(auth_service.verify_password, user_in.password, user["hashed_password"])
    )
    if not pw_ok:
        await _record_login_failure(email)
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid email or password",
            headers={"WWW-Authenticate": "Bearer"},
        )

    await _clear_login_failures(email)

    await _enforce_2fa_if_enabled(db, user, user_in.otp_code, email)

    access_token = auth_service.create_access_token(subject=user["_id"])
    await register_session(db, request, user["_id"], access_token)
    try:
        from app.services.notification_dispatcher import emit_notification
        device = request.headers.get("X-Device-Name") or "new device"
        await emit_notification(
            db,
            user["_id"],
            title="New sign-in",
            message=f"Signed in with password from {device}.",
            channel="security_alerts",
            severity="info",
        )
    except Exception as exc:
        logger.debug("Sign-in notification skipped: %s", exc)

    return Token(
        access_token=access_token,
        token_type="bearer",
        user_id=user["_id"],
        email=user["email"],
        full_name=user.get("full_name"),
    )

async def _enforce_2fa_if_enabled(db, user: dict, otp_code: str | None, email: str) -> None:
    """Shared 2FA OTP gate for password and OAuth logins."""
    if not user.get("two_factor"):
        return
    if not otp_code:
        await _issue_2fa_otp(db, user)
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="2FA_REQUIRED",
        )
    if not _is_otp_valid(user, otp_code):
        await _record_login_failure(email)
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid or expired verification code.",
        )
    await db.users.update_one(
        {"_id": user["_id"]},
        {
            "$unset": {
                "pending_2fa_code_hash": "",
                "pending_2fa_expires_at": "",
                "pending_2fa_code": "",
            }
        },
    )


async def _upsert_oauth_user_and_issue_token(
    db,
    request: Request,
    *,
    email: str,
    name: str | None,
    picture: str | None,
    email_verified: bool,
    provider: str,
    otp_code: str | None = None,
) -> Token:
    """Create or update a verified OAuth user and issue a revocable JWT session."""
    if not email_verified:
        raise HTTPException(status_code=400, detail=f"Security: Unverified {provider} email address.")

    normalized_email = email.strip().lower()
    user = await db.users.find_one({"email": normalized_email})
    if not user:
        user_id = str(uuid4())
        now = datetime.now(timezone.utc)
        user = {
            "_id": user_id,
            "email": normalized_email,
            "full_name": name,
            "picture_url": picture,
            "hashed_password": auth_service.get_password_hash(str(uuid4())),
            "email_verified": True,
            "auth_provider": provider,
            "created_at": now,
            "updated_at": now,
        }
        try:
            await db.users.insert_one(user)
        except DuplicateKeyError:
            user = await db.users.find_one({"email": normalized_email})
    else:
        updates = {}
        if picture and user.get("picture_url") != picture:
            updates["picture_url"] = picture
            user["picture_url"] = picture
        if not user.get("email_verified"):
            updates["email_verified"] = True
        if updates:
            updates["updated_at"] = datetime.now(timezone.utc)
            await db.users.update_one({"_id": user["_id"]}, {"$set": updates})

    await _enforce_2fa_if_enabled(db, user, otp_code, normalized_email)

    access_token = auth_service.create_access_token(subject=user["_id"])
    await register_session(db, request, user["_id"], access_token)
    try:
        from app.services.notification_dispatcher import emit_notification
        device = request.headers.get("X-Device-Name") or "new device"
        await emit_notification(
            db,
            user["_id"],
            title="New sign-in",
            message=f"Signed in with {provider.title()} from {device}.",
            channel="security_alerts",
            severity="info",
        )
    except Exception as exc:
        logger.debug("OAuth sign-in notification skipped: %s", exc)

    return Token(
        access_token=access_token,
        token_type="bearer",
        user_id=user["_id"],
        email=normalized_email,
        full_name=name or user.get("full_name"),
        picture_url=picture or user.get("picture_url"),
    )


@router.post("/google", response_model=Token)
@limiter.limit("10/minute")
async def google_login(request: Request, body_req: GoogleLoginRequest):
    """Verify Google token and login/register user."""
    db = await get_db()

    try:
        id_info = await auth_service.verify_google_token(body_req.id_token)
        return await _upsert_oauth_user_and_issue_token(
            db,
            request,
            email=id_info["email"],
            name=id_info.get("name"),
            picture=id_info.get("picture"),
            email_verified=bool(id_info.get("email_verified")),
            provider="google",
            otp_code=body_req.otp_code,
        )
    except HTTPException:
        raise
    except Exception as e:
        logger.error(f"Google login failed: {e}")
        raise HTTPException(status_code=401, detail="Authentication with Google failed. Please try again.")


@router.post("/firebase", response_model=Token)
@limiter.limit("10/minute")
async def firebase_login(request: Request, body_req: GoogleLoginRequest):
    """Verify a Firebase Auth ID token (Google on web/Android) and issue a JWT session."""
    from app.services.firebase_service import verify_firebase_id_token

    db = await get_db()
    try:
        claims = await verify_firebase_id_token(body_req.id_token)
        email = claims.get("email")
        if not email:
            raise HTTPException(status_code=400, detail="Firebase account did not provide an email address.")
        fb_meta = claims.get("firebase") or {}
        provider = str(fb_meta.get("sign_in_provider") or "firebase")
        return await _upsert_oauth_user_and_issue_token(
            db,
            request,
            email=email,
            name=claims.get("name"),
            picture=claims.get("picture"),
            email_verified=bool(claims.get("email_verified")),
            provider=provider,
            otp_code=body_req.otp_code,
        )
    except HTTPException:
        raise
    except Exception as e:
        logger.error(f"Firebase login failed: {e}")
        raise HTTPException(status_code=401, detail="Firebase authentication failed. Please try again.")


class LogoutRequest(BaseModel):
    refresh_token: str | None = None


@router.post("/logout")
async def logout(
    request: Request,
    body: LogoutRequest | None = None,
):
    """Idempotent sign-out: revoke access and/or refresh token; safe to call twice."""
    db = await get_db()
    now = datetime.now(timezone.utc)
    auth_header = request.headers.get("Authorization") or ""
    bearer_token = auth_header[7:].strip() if auth_header.startswith("Bearer ") else ""
    refresh_token = (body.refresh_token or "").strip() if body else ""

    revoked_any = False

    if bearer_token:
        token_hash = hashlib.sha256(bearer_token.encode("utf-8")).hexdigest()
        res = await db.user_sessions.update_one(
            {"session_token_hash": token_hash},
            {"$set": {"revoked": True, "is_active": False, "refresh_token_hash": None, "updated_at": now}},
        )
        if getattr(res, "matched_count", 0) > 0:
            revoked_any = True
        try:
            await redis_service.set(f"revoked_token:{token_hash}", True, expire_seconds=86400)
        except Exception:
            pass
        try:
            await socket_manager.disconnect_session(token_hash)
        except Exception:
            pass

    if refresh_token:
        rt_hash = hashlib.sha256(refresh_token.encode("utf-8")).hexdigest()
        session = await db.user_sessions.find_one({"refresh_token_hash": rt_hash})
        if session:
            revoked_any = True
            await db.user_sessions.update_one(
                {"_id": session["_id"]},
                {"$set": {"revoked": True, "is_active": False, "refresh_token_hash": None, "updated_at": now}},
            )
            sess_tok_hash = session.get("session_token_hash")
            if sess_tok_hash:
                try:
                    await redis_service.set(f"revoked_token:{sess_tok_hash}", True, expire_seconds=86400)
                except Exception:
                    pass
                try:
                    await socket_manager.disconnect_session(sess_tok_hash)
                except Exception:
                    pass
        try:
            await redis_service.set(f"revoked_refresh:{rt_hash}", True, expire_seconds=86400 * 30)
        except Exception:
            pass

    return {
        "status": "success",
        "message": "Logged out successfully",
        "already_invalid": not revoked_any,
    }

# ──────────────────────────────────────────────────────────────────────────
# Enterprise Account & Profile REST Endpoints
# ──────────────────────────────────────────────────────────────────────────

class ProfileUpdateRequest(BaseModel):
    full_name: str
    email: str

class ProviderToggleRequest(BaseModel):
    provider: Literal["Google", "Groq"]
    connected: bool

class SecurityUpdateRequest(BaseModel):
    two_factor: bool
    biometric: bool
    code: str = None

class SendCodeRequest(BaseModel):
    email: str

@router.get("/profile")
async def get_profile(current_user_id: str = Depends(get_current_user_id)):
    """Fetch user profile metadata, active sessions, AI usage, and security configurations."""
    db = await get_db()
    user = await db.users.find_one({"_id": current_user_id})
    if not user:
        raise HTTPException(status_code=404, detail="User not found")

    return {
        "status": "success",
        "full_name": user.get("full_name", "Jinnling User"),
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
    
    await _issue_2fa_otp(db, user)
    logger.info("Sent 2FA validation code for user %s", current_user_id)

    return {
        "status": "success",
        "message": f"Verification code sent to {user['email']}"
    }

@router.post("/security/update")
async def update_security(request: SecurityUpdateRequest, current_user_id: str = Depends(get_current_user_id)):
    """Configure MFA or biometric keystore logs and verify email code if enabling 2FA."""
    db = await get_db()
    user = await db.users.find_one({"_id": current_user_id})
    if not user:
        raise HTTPException(status_code=404, detail="User not found")
        
    # Require a fresh verification code when enabling OR disabling 2FA.
    if request.two_factor != bool(user.get("two_factor")):
        if not _is_otp_valid(user, request.code):
            raise HTTPException(status_code=400, detail="Invalid or expired verification code.")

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

@router.post("/privacy/export")
async def export_data(current_user_id: str = Depends(get_current_user_id)):
    """Export GDPR historical logs and conversation history for this user."""
    db = await get_db()
    user = await db.users.find_one({"_id": current_user_id})
    if not user:
        raise HTTPException(status_code=404, detail="User not found")
        
    # Retrieve all user chats and batch-fetch messages (avoid N+1)
    chats_docs = []
    chat_ids: list[str] = []
    async for chat in db.chats.find({"user_id": current_user_id}):
        chats_docs.append(chat)
        if chat.get("chat_id"):
            chat_ids.append(chat["chat_id"])

    messages_by_chat: dict[str, list[dict]] = {}
    if chat_ids and hasattr(db, "messages"):
        for start in range(0, len(chat_ids), 200):
            batch_ids = chat_ids[start : start + 200]
            async for msg in db.messages.find({"chat_id": {"$in": batch_ids}, "deleted": {"$ne": True}}):
                cid = msg.get("chat_id")
                if cid:
                    messages_by_chat.setdefault(cid, []).append({
                        "role": msg.get("role"),
                        "content": msg.get("content"),
                        "timestamp": str(msg.get("timestamp")),
                    })

    chats_list = [
        {
            "title": chat.get("title"),
            "messages": messages_by_chat.get(chat.get("chat_id", ""), []),
            "created_at": str(chat.get("created_at")),
        }
        for chat in chats_docs
    ]
        
    return {
        "export_metadata": {
            "user_id": current_user_id,
            "email": user.get("email"),
            "full_name": user.get("full_name"),
            "created_at": str(user.get("created_at", "")),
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
    
    # 0. Delete user physical files, remote S3 objects, and files collection records
    from app.services import chat_service
    from app.services.object_storage import object_storage
    user_files = await chat_service.get_user_files(current_user_id)
    for f in user_files:
        file_path = f.get("file_path")
        if file_path and await asyncio.to_thread(os.path.exists, file_path):
            try:
                await asyncio.to_thread(os.remove, file_path)
            except Exception as e:
                logger.error(f"Failed to delete file {file_path}: {e}")
        storage_key = f.get("storage_key")
        if storage_key and object_storage.is_remote_enabled:
            try:
                await object_storage.delete_object(storage_key)
            except Exception as e:
                logger.warning("Failed to delete remote object %s: %s", storage_key, e)
    await db.files.delete_many({"user_id": current_user_id})

    # 1. Clear all conversations and collect chat_ids for batched deletion + vector cleanup
    chat_ids: list[str] = []
    async for chat in db.chats.find({"user_id": current_user_id}, {"chat_id": 1}):
        if chat.get("chat_id"):
            chat_ids.append(chat["chat_id"])
    for start in range(0, len(chat_ids), 200):
        await db.messages.delete_many({"chat_id": {"$in": chat_ids[start : start + 200]}})
    await db.chats.delete_many({"user_id": current_user_id})

    # 1b. Purge ChromaDB vectors and response cache for user's files and conversations
    try:
        from app.services.indexer_service import indexer
        from app.services.vector_service import vector_service
        from app.services import semantic_cache
        await indexer.delete_user_file_vectors(current_user_id)
        await vector_service.delete_user_vectors(chat_ids)
        await semantic_cache.delete_user_entries(current_user_id)
    except Exception as exc:
        logger.warning("Vector/cache cleanup failed during clear-memory for %s: %s", current_user_id, exc)
    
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


@router.delete("/account")
@limiter.limit("3/hour")
async def delete_account(
    request: Request,
    current_user_id: str = Depends(get_current_user_id),
    current_token_hash: str = Depends(get_current_token_hash),
):
    """Permanently delete the authenticated user's account and all associated data."""
    from app.services.object_storage import object_storage

    db = await get_db()
    user = await db.users.find_one({"_id": current_user_id})
    if not user:
        raise HTTPException(status_code=404, detail="User not found")

    # 1. Remove uploaded files from local disk, remote S3/R2, and DB
    if hasattr(db, "files"):
        async for f in db.files.find({"user_id": current_user_id}):
            file_path = f.get("file_path")
            if file_path and await asyncio.to_thread(os.path.exists, file_path):
                try:
                    await asyncio.to_thread(os.remove, file_path)
                except Exception as e:
                    logger.error(f"Failed to delete file {file_path}: {e}")
            storage_key = f.get("storage_key")
            if storage_key and object_storage.is_remote_enabled:
                try:
                    await object_storage.delete_object(storage_key)
                except Exception as e:
                    logger.warning("Failed to delete remote object %s: %s", storage_key, e)
        await db.files.delete_many({"user_id": current_user_id})

    # 2. Delete chats and their messages in batches (avoid N+1)
    deleted_chat_ids: list[str] = []
    if hasattr(db, "chats"):
        async for chat in db.chats.find({"user_id": current_user_id}, {"chat_id": 1}):
            if chat.get("chat_id"):
                deleted_chat_ids.append(chat["chat_id"])
        if hasattr(db, "messages"):
            for start in range(0, len(deleted_chat_ids), 200):
                await db.messages.delete_many({"chat_id": {"$in": deleted_chat_ids[start : start + 200]}})
        await db.chats.delete_many({"user_id": current_user_id})

    # 2b. Purge ChromaDB vectors and response cache for user's files and conversations
    try:
        from app.services.indexer_service import indexer
        from app.services.vector_service import vector_service
        from app.services import semantic_cache
        await indexer.delete_user_file_vectors(current_user_id)
        await vector_service.delete_user_vectors(deleted_chat_ids)
        await semantic_cache.delete_user_entries(current_user_id)
    except Exception as exc:
        logger.warning("Vector/cache cleanup failed during delete-account for %s: %s", current_user_id, exc)

    # 3. Delete all user-owned collections (sessions, plans, notifications, subscriptions, tickets, approvals)
    for col_name in (
        "user_sessions",
        "plans",
        "notifications",
        "subscription_history",
        "support_tickets",
        "collections",
        "approvals",
    ):
        if hasattr(db, col_name):
            await getattr(db, col_name).delete_many({"user_id": current_user_id})
    if hasattr(db, "subscriptions"):
        await db.subscriptions.delete_one({"_id": current_user_id})

    # 4. Best-effort cleanup of SQL-backed settings and token quota tables
    try:
        from app.services.pg_settings import settings_store
        from app.services.provider_limits import agent_quota_store
        await settings_store.delete_user_data(current_user_id)
        await asyncio.to_thread(agent_quota_store.delete_user_data, current_user_id)
    except Exception as e:
        logger.warning("SQL settings/quota cleanup failed for %s: %s", current_user_id, e)

    # 5. Revoke caller's JWT and disconnect active WebSockets before deleting user
    try:
        await redis_service.set(f"revoked_token:{current_token_hash}", True, expire_seconds=86400)
        await socket_manager.disconnect_session(current_token_hash)
    except Exception as e:
        logger.warning("Token/WS revocation warning during delete-account for %s: %s", current_user_id, e)

    # 6. Delete user document
    await db.users.delete_one({"_id": current_user_id})

    return {"status": "success", "message": "Account permanently deleted"}

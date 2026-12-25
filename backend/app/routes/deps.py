import asyncio
import hashlib
import logging
from datetime import datetime, timedelta, timezone
from fastapi import Depends, HTTPException, status
from fastapi.security import OAuth2PasswordBearer
from jose import jwt, JWTError

from app.config import get_settings
from app.database import get_database
from app.services.redis_service import redis_service

logger = logging.getLogger(__name__)
_background_tasks: set[asyncio.Task] = set()

oauth2_scheme = OAuth2PasswordBearer(tokenUrl="/api/auth/login")


def hash_token(token: str) -> str:
    """Return SHA-256 hex digest for a raw bearer JWT."""
    return hashlib.sha256(token.encode("utf-8")).hexdigest()


async def get_current_token_hash(token: str = Depends(oauth2_scheme)) -> str:
    """Dependency returning the SHA-256 hash of the bearer token."""
    return hash_token(token)


async def get_current_user_id(token: str = Depends(oauth2_scheme)) -> str:
    """Verify JWT signature, expiry, and active non-revoked session; return user_id."""
    credentials_exception = HTTPException(
        status_code=status.HTTP_401_UNAUTHORIZED,
        detail="Could not validate credentials",
        headers={"WWW-Authenticate": "Bearer"},
    )
    try:
        settings = get_settings()
        payload = jwt.decode(
            token, settings.JWT_SECRET, algorithms=[settings.JWT_ALGORITHM]
        )
        user_id: str | None = payload.get("sub")
        if user_id is None:
            raise credentials_exception

        token_hash = hash_token(token)

        # 1. Fast Redis Blacklist check
        if await redis_service.get(f"revoked_token:{token_hash}"):
            logger.warning("🔒 [SECURITY] Rejected blacklisted token hash %s", token_hash[:12])
            raise credentials_exception

        # 2. Require an existing, non-revoked MongoDB session
        db = get_database()
        session = await db.user_sessions.find_one({"session_token_hash": token_hash})
        if not session or session.get("revoked"):
            await redis_service.set(f"revoked_token:{token_hash}", True, expire_seconds=3600)
            logger.warning("🔒 [SECURITY] Rejected missing/revoked session for user %s", user_id)
            raise credentials_exception

        # Throttle last_seen DB writes to once per minute per session
        now = datetime.now(timezone.utc)
        last_seen = session.get("last_seen")
        if isinstance(last_seen, datetime) and last_seen.tzinfo is None:
            last_seen = last_seen.replace(tzinfo=timezone.utc)
        if not isinstance(last_seen, datetime) or (now - last_seen) > timedelta(seconds=60):
            async def _touch_last_seen():
                try:
                    await db.user_sessions.update_one(
                        {"_id": session["_id"]},
                        {"$set": {"last_seen": now}},
                    )
                except Exception as ex:
                    logger.error("Failed to update session last_seen: %s", ex)

            task = asyncio.create_task(_touch_last_seen())
            _background_tasks.add(task)
            task.add_done_callback(_background_tasks.discard)

        return user_id
    except JWTError as e:
        logger.error(f"JWT Verification Error: {e}")
        raise credentials_exception


async def require_admin(current_user_id: str = Depends(get_current_user_id)) -> str:
    """Restrict admin/staff endpoints to admin/support/staff roles or SUPPORT_ADMIN_EMAILS."""
    db = get_database()
    user = await db.users.find_one({"_id": current_user_id}, {"email": 1, "role": 1})
    role = str((user or {}).get("role") or "").strip().lower()
    email = str((user or {}).get("email") or "").strip().lower()
    admin_emails = {
        e.strip().lower()
        for e in (get_settings().SUPPORT_ADMIN_EMAILS or "").split(",")
        if e.strip()
    }
    if role not in {"admin", "support", "staff"} and (not email or email not in admin_emails):
        raise HTTPException(status_code=403, detail="Admin access required.")
    return current_user_id

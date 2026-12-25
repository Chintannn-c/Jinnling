"""Optional Firebase Admin SDK wrapper (Auth token verification + FCM push)."""

import asyncio
import logging
from pathlib import Path
from typing import Optional

from app.config import get_settings

logger = logging.getLogger(__name__)

_initialized = False


def init_firebase() -> bool:
    """Initialize Firebase Admin lazily from FIREBASE_SERVICE_ACCOUNT_PATH.

    Returns True when Firebase Admin is ready, False if unconfigured or missing.
    """
    global _initialized
    if _initialized:
        return True

    cred_path_raw = (get_settings().FIREBASE_SERVICE_ACCOUNT_PATH or "").strip()
    if not cred_path_raw:
        return False

    cred_path = Path(cred_path_raw)
    if not cred_path.is_absolute():
        # Resolve relative to backend/ directory
        cred_path = Path(__file__).resolve().parent.parent.parent / cred_path_raw

    if not cred_path.is_file():
        logger.warning("Firebase service account file not found at configured path: %s", cred_path.name)
        return False

    try:
        import firebase_admin
        from firebase_admin import credentials

        if not firebase_admin._apps:
            cred = credentials.Certificate(str(cred_path))
            firebase_admin.initialize_app(cred)
        _initialized = True
        logger.info("Firebase Admin initialized successfully.")
        return True
    except Exception as exc:
        logger.warning("Firebase Admin initialization failed: %s", exc)
        return False


async def verify_firebase_id_token(id_token: str) -> dict:
    """Verify a Firebase Auth ID token using Firebase Admin."""
    if not init_firebase():
        raise ValueError("Firebase Admin is not configured on the backend.")
    from firebase_admin import auth as fb_auth

    return await asyncio.to_thread(
        fb_auth.verify_id_token,
        id_token,
        clock_skew_seconds=60,
    )


FCM_UNREGISTERED = "__FCM_UNREGISTERED__"


async def send_fcm_notification(
    token: str,
    title: str,
    body: str,
    data: Optional[dict[str, str]] = None,
    *,
    channel_id: str = "main_channel",
) -> Optional[str]:
    """Send a single FCM push notification.

    Returns message ID, FCM_UNREGISTERED if the token is dead, or None on transient failure.
    """
    if not token or not init_firebase():
        return None
    from firebase_admin import messaging

    message = messaging.Message(
        notification=messaging.Notification(title=title, body=body),
        data={k: str(v) for k, v in (data or {}).items()},
        android=messaging.AndroidConfig(
            priority="high",
            notification=messaging.AndroidNotification(channel_id=channel_id),
        ),
        token=token,
    )
    try:
        return await asyncio.to_thread(messaging.send, message)
    except (messaging.UnregisteredError, messaging.SenderIdMismatchError):
        logger.info("FCM token unregistered; flagging for removal.")
        return FCM_UNREGISTERED
    except Exception as exc:
        logger.warning("FCM send failed: %s", exc)
        return None

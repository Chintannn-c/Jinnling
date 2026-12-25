"""Real notification delivery helper with channel filtering, quiet hours, retention pruning, and SSRF-safe webhooks."""

from __future__ import annotations

import asyncio
import ipaddress
import logging
import socket
from datetime import datetime, timedelta, timezone
from typing import Any
from urllib.parse import urlparse
from uuid import uuid4

import httpx

logger = logging.getLogger(__name__)

WEBHOOK_FIELDS = (
    "slack_webhook_url",
    "discord_webhook_url",
    "teams_webhook_url",
    "custom_webhook_url",
)

CHANNEL_KEYS = {
    "push",
    "ai_alerts",
    "security_alerts",
    "model_failure",
    "deployment",
    "collaboration",
    "email",
}

DEFAULT_NOTIFICATION_SETTINGS: dict[str, Any] = {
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
    "teams_webhook_url": "",
}


def _is_forbidden_ip(ip_str: str) -> bool:
    ip = ipaddress.ip_address(ip_str)
    return (
        ip.is_private
        or ip.is_loopback
        or ip.is_link_local
        or ip.is_reserved
        or ip.is_multicast
        or ip.is_unspecified
    )


def validate_webhook_url(url: str, *, resolve_dns: bool = True) -> str:
    """Validate that a webhook URL uses HTTPS and does not target localhost/private IPs."""
    cleaned = (url or "").strip()
    if not cleaned:
        return ""

    parsed = urlparse(cleaned)
    if parsed.scheme.lower() != "https":
        raise ValueError("Webhook URL must use https://")
    host = (parsed.hostname or "").strip().lower()
    if not host:
        raise ValueError("Webhook URL must include a hostname")
    if host == "localhost" or host.endswith(".localhost") or host.endswith(".local"):
        raise ValueError("Webhook URL cannot target localhost or local domains")

    # Direct IP literal check
    try:
        if _is_forbidden_ip(host):
            raise ValueError("Webhook URL cannot target private or loopback IP addresses")
        return cleaned
    except ValueError as e:
        if "Webhook URL" in str(e):
            raise

    # Optional DNS resolution check to prevent DNS rebinding/private hostnames
    if resolve_dns:
        try:
            infos = socket.getaddrinfo(host, parsed.port or 443, type=socket.SOCK_STREAM)
            for info in infos:
                addr = info[4][0]
                if _is_forbidden_ip(addr):
                    raise ValueError("Webhook hostname resolves to a forbidden private/loopback IP")
        except socket.gaierror as exc:
            raise ValueError(f"Webhook hostname could not be resolved: {host}") from exc

    return cleaned


async def validate_webhook_url_async(url: str, *, resolve_dns: bool = True) -> str:
    """Non-blocking wrapper around validate_webhook_url so DNS lookup never stalls the event loop."""
    return await asyncio.to_thread(validate_webhook_url, url, resolve_dns=resolve_dns)


def _parse_hhmm(value: str) -> int:
    try:
        parts = value.strip().split(":")
        h = max(0, min(23, int(parts[0])))
        m = max(0, min(59, int(parts[1]))) if len(parts) > 1 else 0
        return h * 60 + m
    except Exception:
        return 0


def is_in_quiet_hours(settings: dict[str, Any], now_utc: datetime | None = None) -> bool:
    """Return True when quiet hours are enabled and now falls inside [start, end)."""
    if not settings.get("quiet_hours_enabled"):
        return False
    now = now_utc or datetime.now(timezone.utc)
    current_min = now.hour * 60 + now.minute
    start_min = _parse_hhmm(str(settings.get("quiet_hours_start", "22:00")))
    end_min = _parse_hhmm(str(settings.get("quiet_hours_end", "08:00")))

    if start_min == end_min:
        return False
    if start_min < end_min:
        return start_min <= current_min < end_min
    # Overnight wrap-around (e.g., 22:00 -> 08:00)
    return current_min >= start_min or current_min < end_min


def should_deliver(
    settings: dict[str, Any],
    channel: str,
    severity: str = "info",
    now_utc: datetime | None = None,
) -> bool:
    """Determine if a notification should be delivered given user preferences."""
    sev = severity.lower()
    if channel in CHANNEL_KEYS and not settings.get(channel, True):
        return False

    if channel == "ai_alerts":
        filt = str(settings.get("ai_alert_filtering", "ALL")).upper()
        if filt == "CRITICAL_ONLY" and sev != "critical":
            return False
        if filt == "HIGH_AND_CRITICAL" and sev not in {"high", "critical"}:
            return False

    if is_in_quiet_hours(settings, now_utc=now_utc) and sev != "critical":
        return False

    return True


async def prune_expired_notifications(db, user_id: str, retention_days: int) -> None:
    """Delete notifications older than retention_days for a user."""
    if not hasattr(db, "notifications"):
        return
    days = max(1, int(retention_days or 30))
    cutoff = datetime.now(timezone.utc) - timedelta(days=days)
    await db.notifications.delete_many({
        "user_id": user_id,
        "created_at": {"$lt": cutoff},
    })


async def dispatch_webhooks(
    settings: dict[str, Any],
    payload: dict[str, Any],
    *,
    client: httpx.AsyncClient | None = None,
) -> dict[str, bool]:
    """Send JSON payload to every configured, SSRF-validated webhook URL."""
    results: dict[str, bool] = {}
    targets: list[tuple[str, str]] = []
    for field in WEBHOOK_FIELDS:
        raw_url = str(settings.get(field) or "").strip()
        if not raw_url:
            continue
        try:
            safe_url = await validate_webhook_url_async(raw_url)
            targets.append((field, safe_url))
        except ValueError as e:
            logger.warning("Skipping unsafe webhook %s: %s", field, e)
            results[field] = False

    if not targets:
        return results

    owns_client = client is None
    http_client = client or httpx.AsyncClient(timeout=5.0, follow_redirects=False)
    try:
        for field, url in targets:
            try:
                body = (
                    {"text": f"[{payload['title']}] {payload['message']}"}
                    if field in {"slack_webhook_url", "teams_webhook_url"}
                    else (
                        {"content": f"**{payload['title']}**\n{payload['message']}"}
                        if field == "discord_webhook_url"
                        else payload
                    )
                )
                resp = await http_client.post(url, json=body)
                results[field] = 200 <= resp.status_code < 300
            except Exception as e:
                logger.warning("Webhook delivery failed for %s: %s", field, e)
                results[field] = False
    finally:
        if owns_client:
            await http_client.aclose()

    return results


async def emit_notification(
    db,
    user_id: str,
    title: str,
    message: str,
    channel: str = "ai_alerts",
    severity: str = "info",
    *,
    bypass_filters: bool = False,
    http_client: httpx.AsyncClient | None = None,
) -> dict[str, Any]:
    """Persist, broadcast over WebSocket, and dispatch webhooks for a notification."""
    user = await db.users.find_one({"_id": user_id}) or {}
    settings = {**DEFAULT_NOTIFICATION_SETTINGS, **(user.get("notification_settings") or {})}

    await prune_expired_notifications(db, user_id, settings.get("history_retention_days", 30))

    if not bypass_filters and not should_deliver(settings, channel=channel, severity=severity):
        return {"delivered": False, "reason": "suppressed_by_settings", "webhooks": {}}

    now = datetime.now(timezone.utc)
    doc = {
        "id": str(uuid4()),
        "user_id": user_id,
        "title": title,
        "message": message,
        "channel": channel,
        "severity": severity,
        "is_read": False,
        "created_at": now,
    }

    if hasattr(db, "notifications"):
        await db.notifications.insert_one(doc)

    serialized = {
        **doc,
        "timestamp": now.isoformat(),
        "created_at": now.isoformat(),
    }

    try:
        from app.services.socket_manager import manager as socket_manager
        await socket_manager.broadcast_to_user(
            user_id,
            {"type": "notification", "notification": serialized},
        )
    except Exception as e:
        logger.debug("WebSocket broadcast skipped: %s", e)

    fcm_sent = 0
    if settings.get("push", True):
        fcm_tokens = [t for t in (user.get("fcm_tokens") or []) if isinstance(t, str) and t]
        if fcm_tokens:
            from app.services.firebase_service import FCM_UNREGISTERED, send_fcm_notification
            channel_id = "main_channel" if settings.get("sound", True) else "silent_channel"
            fcm_data = {
                "id": serialized["id"],
                "channel": channel,
                "severity": severity,
                "timestamp": serialized["timestamp"],
            }
            dead_tokens: list[str] = []
            for tok in fcm_tokens:
                res = await send_fcm_notification(tok, title, message, fcm_data, channel_id=channel_id)
                if res == FCM_UNREGISTERED:
                    dead_tokens.append(tok)
                elif res:
                    fcm_sent += 1
            if dead_tokens:
                await db.users.update_one(
                    {"_id": user_id},
                    {"$pull": {"fcm_tokens": {"$in": dead_tokens}}},
                )

    webhook_results = await dispatch_webhooks(settings, serialized, client=http_client)
    return {"delivered": True, "notification": serialized, "webhooks": webhook_results, "fcm_sent": fcm_sent}

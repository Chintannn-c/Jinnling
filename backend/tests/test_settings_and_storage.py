from datetime import datetime, timedelta, timezone

import pytest

from app.routes import auth as auth_route
from app.routes import deps as deps_route
from app.routes import security as security_route
from app.services.notification_dispatcher import (
    is_in_quiet_hours,
    should_deliver,
    validate_webhook_url,
)
from test_auth_and_db import _FakeCollection, _FakeDB


class _FakeNotificationCollection(_FakeCollection):
    async def delete_many(self, query):
        kept = []
        for d in self.docs:
            matched = True
            for k, v in query.items():
                if isinstance(v, dict) and "$lt" in v:
                    val = d.get(k)
                    if not (val is not None and val < v["$lt"]):
                        matched = False
                elif d.get(k) != v:
                    matched = False
            if not matched:
                kept.append(d)
        self.docs = kept


class _FakeDBWithNotifications(_FakeDB):
    def __init__(self):
        super().__init__()
        self.notifications = _FakeNotificationCollection()


@pytest.fixture
def isolated_client(make_isolated_client):
    fake_db = _FakeDBWithNotifications()
    with make_isolated_client(fake_db) as client:
        yield client, fake_db


def test_validate_webhook_url_ssrf_guards():
    assert validate_webhook_url("", resolve_dns=False) == ""
    assert validate_webhook_url("https://hooks.slack.com/services/a/b/c", resolve_dns=False).startswith("https://")

    for bad in (
        "http://hooks.slack.com/services/a/b/c",
        "https://localhost/hook",
        "https://127.0.0.1/hook",
        "https://10.0.0.5/hook",
        "https://169.254.169.254/latest/meta-data",
        "https://192.168.1.10/hook",
    ):
        with pytest.raises(ValueError):
            validate_webhook_url(bad, resolve_dns=False)


def test_quiet_hours_and_should_deliver():
    settings = {
        "ai_alerts": True,
        "ai_alert_filtering": "HIGH_AND_CRITICAL",
        "quiet_hours_enabled": True,
        "quiet_hours_start": "22:00",
        "quiet_hours_end": "08:00",
    }
    assert is_in_quiet_hours(settings, now_utc=datetime(2026, 1, 1, 23, 30, tzinfo=timezone.utc)) is True
    assert is_in_quiet_hours(settings, now_utc=datetime(2026, 1, 1, 7, 15, tzinfo=timezone.utc)) is True
    assert is_in_quiet_hours(settings, now_utc=datetime(2026, 1, 1, 12, 0, tzinfo=timezone.utc)) is False

    # Low severity suppressed by alert filter
    assert should_deliver(settings, "ai_alerts", "info", now_utc=datetime(2026, 1, 1, 12, 0, tzinfo=timezone.utc)) is False
    # High severity suppressed during quiet hours
    assert should_deliver(settings, "ai_alerts", "high", now_utc=datetime(2026, 1, 1, 23, 0, tzinfo=timezone.utc)) is False
    # Critical bypasses quiet hours
    assert should_deliver(settings, "ai_alerts", "critical", now_utc=datetime(2026, 1, 1, 23, 0, tzinfo=timezone.utc)) is True


def test_notification_endpoints_and_retention(isolated_client):
    client, fake_db = isolated_client
    reg = client.post("/api/auth/register", json={"email": "n@example.com", "password": "StrongPass1!"})
    user_id = reg.json()["user_id"]
    headers = {"Authorization": f"Bearer {reg.json()['access_token']}"}

    # Unsafe webhook rejected with 400
    bad = client.post(
        "/api/auth/notification-settings/update",
        json={"custom_webhook_url": "http://127.0.0.1:9999/steal"},
        headers=headers,
    )
    assert bad.status_code == 400

    # Real test alert persists and appears in GET /api/auth/notifications
    sent = client.post("/api/auth/notifications/test", headers=headers)
    assert sent.status_code == 200
    assert sent.json()["delivered"] is True

    # Insert an expired notification (> 30 days) and confirm GET /api/auth/notifications prunes it
    fake_db.notifications.docs.append({
        "id": "old-1",
        "user_id": user_id,
        "title": "Expired Alert",
        "message": "Old",
        "channel": "ai_alerts",
        "severity": "info",
        "is_read": False,
        "created_at": datetime.now(timezone.utc) - timedelta(days=45),
    })
    listed = client.get("/api/auth/notifications", headers=headers)
    assert listed.status_code == 200
    assert len(listed.json()["notifications"]) == 1
    assert listed.json()["notifications"][0]["title"] == "Jinnling Test Alert"
    assert len(fake_db.notifications.docs) == 1


def test_storage_usage_and_upload_deletion(isolated_client):
    client, fake_db = isolated_client
    reg = client.post("/api/auth/register", json={"email": "s@example.com", "password": "StrongPass1!"})
    user_id = reg.json()["user_id"]
    headers = {"Authorization": f"Bearer {reg.json()['access_token']}"}

    fake_db.files.docs.append({"user_id": user_id, "file_path": "", "size_bytes": 2048})
    fake_db.chats.docs.append({"chat_id": "chat-1", "user_id": user_id, "title": "test"})
    fake_db.messages.docs.append({"chat_id": "chat-1", "role": "user", "content": "hello world"})

    usage = client.get("/api/auth/storage/usage", headers=headers)
    assert usage.status_code == 200
    body = usage.json()
    assert body["uploads_bytes"] == 2048
    assert body["uploads_count"] == 1
    assert body["chats_count"] == 1
    assert body["messages_count"] == 1
    assert body["conversations_bytes"] == len(b"hello world")

    deleted = client.delete("/api/auth/storage/uploads", headers=headers)
    assert deleted.status_code == 200
    assert deleted.json()["deleted_count"] == 1
    assert fake_db.files.docs == []
    assert len(fake_db.chats.docs) == 1  # Chats preserved


def test_security_settings_and_posture_grade(isolated_client):
    client, fake_db = isolated_client
    reg = client.post("/api/auth/register", json={"email": "sec@example.com", "password": "StrongPass1!"})
    user_id = reg.json()["user_id"]
    headers = {"Authorization": f"Bearer {reg.json()['access_token']}"}

    # Without 2FA: grade should be B (30+25+10=65)
    g1 = client.get("/api/security/settings", headers=headers)
    assert g1.status_code == 200
    assert g1.json()["posture_grade"] == "B"
    assert g1.json()["security_settings"]["end_to_end_encryption"] is False

    # Enable 2FA -> grade jumps to A+ (30+25+35+10=100)
    fake_db.users.docs[0]["two_factor"] = True
    g2 = client.get("/api/security/settings", headers=headers)
    assert g2.json()["posture_grade"] == "A+"

    # Turn off both controllable flags -> grade drops to C (35+10=45)
    upd = client.post(
        "/api/security/settings",
        json={"prompt_injection_protection": False, "audit_trail_logging": False},
        headers=headers,
    )
    assert upd.status_code == 200
    g3 = client.get("/api/security/settings", headers=headers)
    assert g3.json()["posture_grade"] == "C"

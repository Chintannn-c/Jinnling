"""Minimal checks for AI response reporting and unregistered FCM token pruning."""

import asyncio
from unittest.mock import AsyncMock

from app.routes import support as support_route
from app.services import firebase_service, notification_dispatcher


class _Col:
    def __init__(self, docs=None):
        self.docs = list(docs or [])
        self.updates = []

    async def find_one(self, query, projection=None):
        for d in self.docs:
            if all(d.get(k) == v for k, v in query.items()):
                return d
        return None

    async def insert_one(self, doc):
        self.docs.append(doc)

    async def update_one(self, query, update):
        self.updates.append((query, update))
        for d in self.docs:
            if d.get("_id") == query.get("_id"):
                pull = (update.get("$pull") or {}).get("fcm_tokens") or {}
                bad = set(pull.get("$in") or [])
                if bad:
                    d["fcm_tokens"] = [t for t in d.get("fcm_tokens", []) if t not in bad]


class _DB:
    def __init__(self):
        self.users = _Col([{"_id": "u1", "email": "u1@example.com", "fcm_tokens": ["dead-tok", "good-tok"]}])
        self.support_tickets = _Col()
        self.notifications = _Col()


def test_report_ai_creates_ai_quality_ticket(monkeypatch):
    db = _DB()

    async def _fake_get_db():
        return db

    monkeypatch.setattr(support_route, "get_db", _fake_get_db)

    from fastapi import FastAPI
    from fastapi.testclient import TestClient
    from app.routes.deps import get_current_user_id

    app = FastAPI()
    app.include_router(support_route.router)
    app.dependency_overrides[get_current_user_id] = lambda: "u1"

    client = TestClient(app)
    res = client.post(
        "/api/support/report-ai",
        json={"message_id": "m1", "reason": "unsafe", "note": "bad output"},
    )
    assert res.status_code == 201
    assert res.json()["status"] == "received"
    assert len(db.support_tickets.docs) == 1
    doc = db.support_tickets.docs[0]
    assert doc["category"] == "ai_quality"
    assert doc["priority"] == "high"
    assert doc["reported_message_id"] == "m1"


def test_dispatch_prunes_unregistered_fcm_tokens(monkeypatch):
    db = _DB()

    async def _fake_send(tok, title, body, data=None, *, channel_id="main_channel"):
        return firebase_service.FCM_UNREGISTERED if tok == "dead-tok" else "msg-1"

    monkeypatch.setattr(firebase_service, "send_fcm_notification", _fake_send)
    monkeypatch.setattr(notification_dispatcher, "dispatch_webhooks", AsyncMock(return_value={}))
    monkeypatch.setattr(notification_dispatcher, "resolve_user_notification_settings", lambda u: {"enabled": True, "push": True, "sound": True, "channels": {"ai_alerts": True}})

    res = asyncio.run(
        notification_dispatcher.dispatch_notification(
            db,
            user_id="u1",
            title="Hi",
            message="Test",
            channel="ai_alerts",
        )
    )
    assert res["fcm_sent"] == 1
    assert db.users.docs[0]["fcm_tokens"] == ["good-tok"]

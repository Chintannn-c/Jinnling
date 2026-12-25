import asyncio
from copy import deepcopy
from datetime import datetime, timedelta, timezone

import pytest
from fastapi.testclient import TestClient

from app import main as app_main
from app.routes import auth as auth_route
from app.routes import deps as deps_route
from app.routes import history as history_route
from app.services import chat_service
from app.services.llm_gateway import active_streams


def _matches_msg(doc, query):
    for k, v in query.items():
        if isinstance(v, dict):
            if "$ne" in v and doc.get(k) == v["$ne"]:
                return False
            if "$in" in v and doc.get(k) not in v["$in"]:
                return False
            if "$gt" in v and not (doc.get(k) is not None and doc.get(k) > v["$gt"]):
                return False
            if "$gte" in v and not (doc.get(k) is not None and doc.get(k) >= v["$gte"]):
                return False
        elif doc.get(k) != v:
            return False
    return True


class _Cursor:
    def __init__(self, docs):
        self._docs = list(docs)
        self._idx = 0

    def sort(self, key, direction=1):
        self._docs.sort(key=lambda d: d.get(key) or "", reverse=(direction == -1))
        return self

    def skip(self, n):
        self._docs = self._docs[n:]
        return self

    def limit(self, n):
        self._docs = self._docs[:n]
        return self

    def __aiter__(self):
        self._idx = 0
        return self

    async def __anext__(self):
        if self._idx >= len(self._docs):
            raise StopAsyncIteration
        doc = deepcopy(self._docs[self._idx])
        self._idx += 1
        return doc


class _Col:
    def __init__(self):
        self.docs = []

    async def find_one(self, query, projection=None):
        for d in self.docs:
            if _matches_msg(d, query):
                return deepcopy(d)
        return None

    def find(self, query=None, projection=None):
        query = query or {}
        return _Cursor([d for d in self.docs if _matches_msg(d, query)])

    async def count_documents(self, query):
        return sum(1 for d in self.docs if _matches_msg(d, query))

    async def insert_one(self, doc):
        self.docs.append(deepcopy(doc))

    async def update_one(self, query, update, upsert=False):
        class _Res:
            matched_count = 0
            modified_count = 0

        res = _Res()
        for d in self.docs:
            if _matches_msg(d, query):
                res.matched_count = 1
                res.modified_count = 1
                if "$set" in update:
                    d.update(deepcopy(update["$set"]))
                if "$unset" in update:
                    for key in update["$unset"]:
                        d.pop(key, None)
                return res
        return res

    async def update_many(self, query, update):
        class _Res:
            modified_count = 0

        res = _Res()
        for d in self.docs:
            if _matches_msg(d, query):
                res.modified_count += 1
                if "$set" in update:
                    d.update(deepcopy(update["$set"]))
        return res

    async def delete_one(self, query):
        for i, d in enumerate(self.docs):
            if _matches_msg(d, query):
                self.docs.pop(i)
                return


class _FakeChatDB:
    def __init__(self):
        self.users = _Col()
        self.user_sessions = _Col()
        self.chats = _Col()
        self.messages = _Col()

    async def command(self, cmd):
        return {"ok": 1.0}


@pytest.fixture
def chat_client(monkeypatch):
    fake_db = _FakeChatDB()
    auth_route._failed_logins.clear()
    app_main.limiter.reset()
    active_streams.clear()

    async def _fake_get_db():
        return fake_db

    async def _noop():
        return None

    monkeypatch.setattr(auth_route, "get_db", _fake_get_db)
    monkeypatch.setattr(deps_route, "get_database", lambda: fake_db)
    monkeypatch.setattr(chat_service, "get_database", lambda: fake_db)
    monkeypatch.setattr(app_main, "get_database", lambda: fake_db)
    monkeypatch.setattr(app_main, "connect_to_mongo", _noop)
    monkeypatch.setattr(app_main, "close_mongo_connection", _noop)
    monkeypatch.setattr(app_main.task_engine, "start", lambda num_workers=3: _noop())
    monkeypatch.setattr(app_main.task_engine, "stop", _noop)
    monkeypatch.setattr(app_main.socket_manager, "send_heartbeat", _noop)

    with TestClient(app_main.app) as client:
        r1 = client.post("/api/auth/register", json={"email": "u1@example.com", "password": "StrongPass1!"}).json()
        r2 = client.post("/api/auth/register", json={"email": "u2@example.com", "password": "StrongPass1!"}).json()
        h1 = {"Authorization": f"Bearer {r1['access_token']}"}
        h2 = {"Authorization": f"Bearer {r2['access_token']}"}

        t0 = datetime(2026, 1, 1, 10, 0, tzinfo=timezone.utc)
        fake_db.chats.docs.append({
            "chat_id": "c1",
            "user_id": r1["user_id"],
            "title": "Test chat",
            "message_count": 4,
            "summary": "Cached old summary",
            "created_at": t0,
            "updated_at": t0,
        })
        fake_db.messages.docs.extend([
            {"message_id": "u1", "chat_id": "c1", "role": "user", "content": "First Q", "timestamp": t0},
            {"message_id": "a1", "chat_id": "c1", "role": "ai", "content": "First A", "timestamp": t0 + timedelta(seconds=1)},
            {"message_id": "u2", "chat_id": "c1", "role": "user", "content": "Second Q", "timestamp": t0 + timedelta(seconds=2)},
            {"message_id": "a2", "chat_id": "c1", "role": "ai", "content": "Second A", "timestamp": t0 + timedelta(seconds=3)},
        ])
        yield client, fake_db, h1, h2


def test_edit_latest_message_and_unchanged_noop(chat_client):
    client, fake_db, h1, _ = chat_client

    # Unchanged text -> no-op
    noop = client.patch("/api/chats/c1/messages/u2", json={"content": "Second Q"}, headers=h1)
    assert noop.status_code == 200
    assert noop.json()["changed"] is False
    assert all(not d.get("deleted") for d in fake_db.messages.docs)

    # Edit latest user message -> marks edited & soft-deletes a2 only
    res = client.patch("/api/chats/c1/messages/u2", json={"content": "Edited Second Q"}, headers=h1)
    assert res.status_code == 200
    body = res.json()
    assert body["changed"] is True
    assert body["edited"] is True
    assert body["deleted_count"] == 1

    # Visible messages exclude soft-deleted a2
    msgs = client.get("/api/chats/c1/messages", headers=h1).json()["messages"]
    assert [m["message_id"] for m in msgs] == ["u1", "a1", "u2"]
    assert msgs[-1]["content"] == "Edited Second Q"
    assert msgs[-1]["edited"] is True
    assert "summary" not in fake_db.chats.docs[0]


def test_edit_older_message_truncates_later_and_cancels_stream(chat_client):
    client, fake_db, h1, _ = chat_client
    ev = asyncio.Event()
    active_streams["c1"] = ev

    res = client.patch("/api/chats/c1/messages/u1", json={"content": "Edited First Q"}, headers=h1)
    assert res.status_code == 200
    assert res.json()["deleted_count"] == 3  # a1, u2, a2 soft-deleted
    assert res.json()["cancelled_stream"] is True
    assert ev.is_set() is True

    msgs = client.get("/api/chats/c1/messages", headers=h1).json()["messages"]
    assert [m["message_id"] for m in msgs] == ["u1"]
    assert fake_db.chats.docs[0]["message_count"] == 1
    assert len(fake_db.messages.docs) == 4  # Soft-delete preserves rows in DB


def test_unsend_message_soft_deletes_and_cancels_stream(chat_client):
    client, fake_db, h1, _ = chat_client
    ev = asyncio.Event()
    active_streams["c1"] = ev

    res = client.delete("/api/chats/c1/messages/u2", headers=h1)
    assert res.status_code == 200
    assert res.json()["deleted_count"] == 2  # u2 + a2
    assert ev.is_set() is True

    msgs = client.get("/api/chats/c1/messages", headers=h1).json()["messages"]
    assert [m["message_id"] for m in msgs] == ["u1", "a1"]
    assert "summary" not in fake_db.chats.docs[0]


def test_unauthorized_edit_and_unsend_rejected(chat_client):
    client, _, _, h2 = chat_client
    assert client.patch("/api/chats/c1/messages/u1", json={"content": "Hacked"}, headers=h2).status_code == 403
    assert client.delete("/api/chats/c1/messages/u1", headers=h2).status_code == 403


def test_edit_and_unsend_handle_identical_timestamps(chat_client):
    client, fake_db, h1, _ = chat_client
    same_ts = datetime(2026, 1, 2, 10, 0, tzinfo=timezone.utc)
    fake_db.messages.docs = [
        {"message_id": "m1", "chat_id": "c1", "role": "user", "content": "Q1", "timestamp": same_ts},
        {"message_id": "m2", "chat_id": "c1", "role": "ai", "content": "A1", "timestamp": same_ts},
        {"message_id": "m3", "chat_id": "c1", "role": "user", "content": "Q2", "timestamp": same_ts},
    ]
    res = client.patch("/api/chats/c1/messages/m1", json={"content": "Q1 edited"}, headers=h1)
    assert res.status_code == 200
    assert res.json()["deleted_count"] == 2
    msgs = client.get("/api/chats/c1/messages", headers=h1).json()["messages"]
    assert [m["message_id"] for m in msgs] == ["m1"]


def test_cancelled_edit_or_unsend_discards_partial_and_counts_tokens(chat_client, monkeypatch):
    import json as _json
    from unittest.mock import AsyncMock, MagicMock
    from app.services import llm_gateway, provider_limits

    _, fake_db, _, _ = chat_client
    fake_db.messages.docs = []
    res_obj = provider_limits.QuotaReservation(user_id="u1", reserved_tokens=100, capped_max_tokens=512)
    fake_snap = {
        "limit_reached": False,
        "tokens_used": 10,
        "tokens_limit": 100000,
        "tokens_remaining": 99990,
        "tokens_ratio": 0.0001,
        "tokens_percent": 0,
        "monthly_tokens_used": 10,
        "monthly_tokens_limit": 1000000,
        "monthly_limit_reached": False,
        "window_hours": 5.0,
        "window_started_at": None,
        "reset_at": None,
        "retry_after_seconds": None,
        "deep_available": True,
        "deep_min_tokens": 8000,
    }
    fake_store = MagicMock()
    fake_store.settle.return_value = fake_snap
    fake_store.get_snapshot.return_value = fake_snap
    monkeypatch.setattr(llm_gateway, "agent_quota_store", fake_store)
    monkeypatch.setattr(llm_gateway, "get_user_subscription", AsyncMock(return_value={"plan": "free"}))
    monkeypatch.setattr("app.services.pg_settings.resolve_active_configuration", AsyncMock(return_value={}))
    monkeypatch.setattr("app.services.semantic_cache.is_cache_eligible", lambda **kw: False)

    async def _slow_stream(*a, **kw):
        yield "partial answer chunk "
        # Simulate unsend/edit cancel mid-stream
        await llm_gateway.cancel_stream("c1", discard_partial=True)
        yield "should not be saved"

    monkeypatch.setattr(llm_gateway.gemini_service, "stream_generate", _slow_stream)
    monkeypatch.setattr("app.services.redis_service.redis_service._redis", None)

    async def _run():
        events = []
        async for ev in llm_gateway.stream_with_failover(
            provider="gemini",
            model_name=None,
            prompt_text="hello world",
            history=[],
            current_user_id=fake_db.chats.docs[0]["user_id"],
            chat_id="c1",
            msg_type="generate",
            language="python",
            force_cloud=True,
            quota_reservation=res_obj,
            user_message_id="srv-u1",
        ):
            events.append(_json.loads(ev.data))
        return events

    events = asyncio.run(_run())
    # First SSE event returns server user_message_id so frontend syncs immediately
    assert events[0]["user_message_id"] == "srv-u1"
    # Discarded stream must NOT save "[Generation stopped by user]" into DB
    assert fake_db.messages.docs == []
    # Tokens already generated MUST still be counted
    assert fake_store.settle.called
    call_kw = fake_store.settle.call_args.kwargs
    assert call_kw["used_model"] is True
    assert call_kw["actual_tokens"] > 0


def test_stream_rejects_locked_model_without_saving_user_message(chat_client, monkeypatch):
    from unittest.mock import AsyncMock
    from app.routes import chat as chat_route

    client, fake_db, h1, _ = chat_client
    fake_db.messages.docs = []
    monkeypatch.setattr(chat_route, "get_user_subscription", AsyncMock(return_value={"plan": "free"}))
    monkeypatch.setattr(chat_route, "is_model_allowed_for_plan", lambda model, plan, s: False)
    monkeypatch.setattr(chat_route, "required_plan_for_model", lambda model, s: "pro")

    resp = client.post(
        "/api/stream",
        json={
            "user_id": fake_db.chats.docs[0]["user_id"],
            "chat_id": "c1",
            "prompt": "Locked test",
            "provider": "openrouter",
            "model_name": "locked-frontier-model",
            "skip_save_user_message": True,
        },
        headers=h1,
    )
    assert resp.status_code == 403
    assert resp.json()["locked"] is True
    assert fake_db.messages.docs == []


def test_old_stream_finally_does_not_evict_new_stream_cancel_event(chat_client, monkeypatch):
    from unittest.mock import AsyncMock, MagicMock
    from app.services import llm_gateway, provider_limits

    _, fake_db, _, _ = chat_client
    uid = fake_db.chats.docs[0]["user_id"]
    fake_snap = {
        "limit_reached": False,
        "tokens_used": 0,
        "tokens_limit": 100000,
        "tokens_remaining": 100000,
        "tokens_ratio": 0.0,
        "tokens_percent": 0,
        "monthly_tokens_used": 0,
        "monthly_tokens_limit": 1000000,
        "monthly_limit_reached": False,
        "window_hours": 5.0,
        "window_started_at": None,
        "reset_at": None,
        "retry_after_seconds": None,
        "deep_available": True,
        "deep_min_tokens": 8000,
    }
    fake_store = MagicMock()
    fake_store.settle.return_value = fake_snap
    fake_store.get_snapshot.return_value = fake_snap
    monkeypatch.setattr(llm_gateway, "agent_quota_store", fake_store)
    monkeypatch.setattr(llm_gateway, "get_user_subscription", AsyncMock(return_value={"plan": "free"}))
    monkeypatch.setattr("app.services.pg_settings.resolve_active_configuration", AsyncMock(return_value={}))
    monkeypatch.setattr("app.services.semantic_cache.is_cache_eligible", lambda **kw: False)

    new_ev = asyncio.Event()

    async def _replace_and_cancel(*a, **kw):
        # Simulate new stream registering before old stream finishes finally
        llm_gateway.active_streams["c1"] = new_ev
        yield "done"

    monkeypatch.setattr(llm_gateway.gemini_service, "stream_generate", _replace_and_cancel)

    async def _run():
        async for _ in llm_gateway.stream_with_failover(
            provider="gemini",
            model_name=None,
            prompt_text="hi",
            history=[],
            current_user_id=uid,
            chat_id="c1",
            msg_type="generate",
            language="python",
            force_cloud=True,
            quota_reservation=provider_limits.QuotaReservation(user_id=uid, reserved_tokens=10, capped_max_tokens=64),
        ):
            pass

    asyncio.run(_run())
    assert llm_gateway.active_streams.get("c1") is new_ev

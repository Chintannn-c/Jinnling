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

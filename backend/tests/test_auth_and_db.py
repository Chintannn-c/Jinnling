from copy import deepcopy
from datetime import datetime, timezone
from fastapi import HTTPException
from fastapi.testclient import TestClient
from pymongo.errors import DuplicateKeyError
import pytest

from app import main as app_main
from app.routes import auth as auth_route
from app.routes import deps as deps_route
from app.routes import planning as planning_route
from app.routes import security as security_route
from app.services import auth_service


class _FakeCursor:
    def __init__(self, docs):
        self._docs = list(docs)
        self._idx = 0

    def sort(self, key, direction=1):
        self._docs.sort(key=lambda d: d.get(key) or "", reverse=(direction == -1))
        return self

    async def to_list(self, length=None):
        return [deepcopy(d) for d in (self._docs[:length] if length else self._docs)]

    def __aiter__(self):
        self._idx = 0
        return self

    async def __anext__(self):
        if self._idx >= len(self._docs):
            raise StopAsyncIteration
        doc = deepcopy(self._docs[self._idx])
        self._idx += 1
        return doc


def _matches(doc, query):
    for k, v in query.items():
        if isinstance(v, dict):
            if "$ne" in v and doc.get(k) == v["$ne"]:
                return False
            if "$in" in v and doc.get(k) not in v["$in"]:
                return False
        elif doc.get(k) != v:
            return False
    return True


class _FakeCollection:
    def __init__(self, unique_field=None):
        self.docs = []
        self.unique_field = unique_field

    async def find_one(self, query, projection=None):
        for d in self.docs:
            if _matches(d, query):
                return deepcopy(d)
        return None

    def find(self, query=None):
        query = query or {}
        return _FakeCursor([d for d in self.docs if _matches(d, query)])

    async def insert_one(self, doc):
        if self.unique_field:
            val = doc.get(self.unique_field)
            if any(existing.get(self.unique_field) == val for existing in self.docs):
                raise DuplicateKeyError(f"Duplicate {self.unique_field}")
        self.docs.append(deepcopy(doc))

    async def update_one(self, query, update, upsert=False):
        for d in self.docs:
            if _matches(d, query):
                if "$set" in update:
                    d.update(deepcopy(update["$set"]))
                return
        if upsert:
            new_doc = dict(query)
            if "$set" in update:
                new_doc.update(deepcopy(update["$set"]))
            self.docs.append(new_doc)

    async def update_many(self, query, update):
        for d in self.docs:
            if _matches(d, query) and "$set" in update:
                d.update(deepcopy(update["$set"]))

    async def delete_one(self, query):
        for i, d in enumerate(self.docs):
            if _matches(d, query):
                self.docs.pop(i)
                return


class _FakeDB:
    def __init__(self):
        self.users = _FakeCollection(unique_field="email")
        self.user_sessions = _FakeCollection()
        self.plans = _FakeCollection()

    async def command(self, cmd):
        return {"ok": 1.0}


@pytest.fixture
def isolated_auth_client(monkeypatch):
    fake_db = _FakeDB()
    auth_route._failed_logins.clear()
    app_main.limiter.reset()

    async def _fake_get_db():
        return fake_db

    monkeypatch.setattr(auth_route, "get_db", _fake_get_db)
    monkeypatch.setattr(deps_route, "get_database", lambda: fake_db)
    monkeypatch.setattr(security_route, "get_database", lambda: fake_db)
    monkeypatch.setattr(planning_route, "get_db", _fake_get_db)
    monkeypatch.setattr(app_main, "get_database", lambda: fake_db)

    async def _noop():
        return None

    monkeypatch.setattr(app_main, "connect_to_mongo", _noop)
    monkeypatch.setattr(app_main, "close_mongo_connection", _noop)
    monkeypatch.setattr(app_main.task_engine, "start", lambda num_workers=3: _noop())
    monkeypatch.setattr(app_main.task_engine, "stop", _noop)
    monkeypatch.setattr(app_main.socket_manager, "send_heartbeat", _noop)

    with TestClient(app_main.app) as client:
        yield client, fake_db


def test_create_access_token_generates_unique_jti():
    t1 = auth_service.create_access_token("user-1")
    t2 = auth_service.create_access_token("user-1")
    assert t1 != t2


def test_signup_login_logout_and_session_revocation_flow(isolated_auth_client):
    client, _ = isolated_auth_client

    # Signup normalizes email case
    r = client.post(
        "/api/auth/register",
        json={"email": "  Alice@Example.com ", "password": "Password123!", "full_name": "Alice"},
    )
    assert r.status_code == 200
    data = r.json()
    assert data["email"] == "alice@example.com"
    token = data["access_token"]

    # Duplicate email with different case is rejected generically
    dup = client.post(
        "/api/auth/register",
        json={"email": "alice@example.com", "password": "Password123!", "full_name": "Alice 2"},
    )
    assert dup.status_code == 400

    # Protected route succeeds with valid session
    prof = client.get("/api/auth/profile", headers={"Authorization": f"Bearer {token}"})
    assert prof.status_code == 200

    # Logout revokes session server-side
    out = client.post("/api/auth/logout", headers={"Authorization": f"Bearer {token}"})
    assert out.status_code == 200

    # Same JWT is now rejected
    after = client.get("/api/auth/profile", headers={"Authorization": f"Bearer {token}"})
    assert after.status_code == 401

    # Valid JWT with missing session row in DB must also be rejected
    token_no_row = auth_service.create_access_token("missing-session-user")
    no_row = client.get("/api/auth/profile", headers={"Authorization": f"Bearer {token_no_row}"})
    assert no_row.status_code == 401


def test_login_lockout_after_five_failures(isolated_auth_client):
    client, _ = isolated_auth_client
    client.post(
        "/api/auth/register",
        json={"email": "bob@example.com", "password": "StrongPass1!", "full_name": "Bob"},
    )

    for _ in range(5):
        resp = client.post("/api/auth/login", json={"email": "bob@example.com", "password": "wrong"})
        assert resp.status_code == 401

    locked = client.post("/api/auth/login", json={"email": "bob@example.com", "password": "StrongPass1!"})
    assert locked.status_code == 429


def test_revoke_all_not_shadowed_and_protected_routes_enforced(isolated_auth_client):
    client, fake_db = isolated_auth_client

    # Unauthenticated orchestration endpoints must be rejected
    assert client.get("/api/orchestration/stats").status_code == 401
    assert client.get("/api/orchestration/audit").status_code == 401
    assert client.post("/api/orchestration/approvals/req-1").status_code == 401

    # Login twice as same user to create two distinct sessions
    client.post("/api/auth/register", json={"email": "carol@example.com", "password": "StrongPass1!"})
    l1 = client.post("/api/auth/login", json={"email": "carol@example.com", "password": "StrongPass1!"}).json()
    l2 = client.post("/api/auth/login", json={"email": "carol@example.com", "password": "StrongPass1!"}).json()

    t1, t2 = l1["access_token"], l2["access_token"]
    assert t1 != t2

    # Revoke-all must hit /sessions/revoke-all (not 404 from /sessions/{session_id})
    rev = client.delete("/api/security/sessions/revoke-all", headers={"Authorization": f"Bearer {t2}"})
    assert rev.status_code == 200

    # t1 is revoked, t2 remains active
    assert client.get("/api/auth/profile", headers={"Authorization": f"Bearer {t1}"}).status_code == 401
    assert client.get("/api/auth/profile", headers={"Authorization": f"Bearer {t2}"}).status_code == 200

    # Plan IDOR check: user 2 cannot fetch user 1's plan
    fake_db.plans.docs.append({"id": "plan-1", "user_id": "other-user", "title": "Secret"})
    assert client.get("/api/plan/plan-1", headers={"Authorization": f"Bearer {t2}"}).status_code == 403

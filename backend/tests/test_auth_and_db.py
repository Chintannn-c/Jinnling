from copy import deepcopy
from datetime import datetime, timezone
from fastapi import HTTPException
from fastapi.testclient import TestClient
from pymongo.errors import DuplicateKeyError
# pyrefly: ignore[missing-import]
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

    def find(self, query=None, projection=None):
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
                if "$unset" in update:
                    for key in update["$unset"]:
                        d.pop(key, None)
                if "$push" in update:
                    for key, val in update["$push"].items():
                        arr = d.setdefault(key, [])
                        if isinstance(val, dict) and "$each" in val:
                            pos = val.get("$position", len(arr))
                            for i, item in enumerate(val["$each"]):
                                arr.insert(pos + i, deepcopy(item))
                        else:
                            arr.append(deepcopy(val))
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

    async def delete_many(self, query):
        self.docs = [d for d in self.docs if not _matches(d, query)]


class _FakeDB:
    def __init__(self):
        self.users = _FakeCollection(unique_field="email")
        self.user_sessions = _FakeCollection()
        self.plans = _FakeCollection()
        self.files = _FakeCollection()
        self.chats = _FakeCollection()
        self.messages = _FakeCollection()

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
    monkeypatch.setattr(auth_route.redis_service, "connect", _noop)
    monkeypatch.setattr(auth_route.redis_service, "_redis", None)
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


def test_two_factor_enable_and_login_enforcement(isolated_auth_client, monkeypatch):
    client, _ = isolated_auth_client
    sent_codes = []

    async def _fake_send(to_email, code):
        sent_codes.append((to_email, code))

    monkeypatch.setattr(auth_route, "_send_otp_email", _fake_send)

    reg = client.post("/api/auth/register", json={"email": "dave@example.com", "password": "StrongPass1!"})
    assert reg.status_code == 200
    token = reg.json()["access_token"]
    headers = {"Authorization": f"Bearer {token}"}

    # Send OTP and reject bad code
    send = client.post("/api/auth/security/send-code", json={"email": "dave@example.com"}, headers=headers)
    assert send.status_code == 200
    assert len(sent_codes) == 1
    bad = client.post("/api/auth/security/update", json={"two_factor": True, "biometric": False, "code": "000000"}, headers=headers)
    assert bad.status_code == 400

    # Enable 2FA with valid OTP
    good = client.post(
        "/api/auth/security/update",
        json={"two_factor": True, "biometric": False, "code": sent_codes[-1][1]},
        headers=headers,
    )
    assert good.status_code == 200

    # Login without OTP -> 403 2FA_REQUIRED and sends a fresh OTP
    step1 = client.post("/api/auth/login", json={"email": "dave@example.com", "password": "StrongPass1!"})
    assert step1.status_code == 403
    assert step1.json()["detail"] == "2FA_REQUIRED"
    assert len(sent_codes) == 2

    # Wrong OTP -> 401
    wrong = client.post(
        "/api/auth/login",
        json={"email": "dave@example.com", "password": "StrongPass1!", "otp_code": "999999"},
    )
    assert wrong.status_code == 401

    # Valid OTP -> 200 with access token
    ok = client.post(
        "/api/auth/login",
        json={"email": "dave@example.com", "password": "StrongPass1!", "otp_code": sent_codes[-1][1]},
    )
    assert ok.status_code == 200
    assert ok.json()["access_token"]


def test_delete_account_removes_user_and_data(isolated_auth_client):
    client, fake_db = isolated_auth_client
    reg = client.post("/api/auth/register", json={"email": "eve@example.com", "password": "StrongPass1!"})
    assert reg.status_code == 200
    user_id = reg.json()["user_id"]
    token = reg.json()["access_token"]
    headers = {"Authorization": f"Bearer {token}"}

    fake_db.chats.docs.append({"chat_id": "c1", "user_id": user_id, "title": "hi"})
    fake_db.messages.docs.append({"chat_id": "c1", "role": "user", "content": "hello"})
    fake_db.files.docs.append({"user_id": user_id, "file_path": ""})
    fake_db.plans.docs.append({"id": "p1", "user_id": user_id})

    res = client.delete("/api/auth/account", headers=headers)
    assert res.status_code == 200
    assert fake_db.users.docs == []
    assert fake_db.chats.docs == []
    assert fake_db.messages.docs == []
    assert fake_db.files.docs == []
    assert fake_db.plans.docs == []
    assert fake_db.user_sessions.docs == []
    assert client.get("/api/auth/profile", headers=headers).status_code == 401


@pytest.mark.asyncio
async def test_user_sessions_ttl_index_reconciles_conflict_via_collmod():
    from pymongo.errors import OperationFailure
    from app.database import _ensure_user_sessions_ttl_index

    commands = []

    class _ConflictSessions:
        async def create_index(self, keys, expireAfterSeconds=None):
            raise OperationFailure("IndexOptionsConflict", code=85)

    class _ConflictDB:
        user_sessions = _ConflictSessions()

        async def command(self, cmd):
            commands.append(cmd)
            return {"ok": 1.0}

    await _ensure_user_sessions_ttl_index(_ConflictDB(), 2592000)
    assert commands == [
        {
            "collMod": "user_sessions",
            "index": {
                "keyPattern": {"created_at": 1},
                "expireAfterSeconds": 2592000,
            },
        }
    ]


def test_check_email_endpoint_and_validation(isolated_auth_client):
    client, _ = isolated_auth_client

    # Unknown email -> exists: false
    r1 = client.post("/api/auth/check-email", json={"email": "new@example.com"})
    assert r1.status_code == 200
    assert r1.json() == {"exists": False}

    # Register user, then check case-insensitively -> exists: true
    reg = client.post(
        "/api/auth/register",
        json={"email": "Found@Example.com", "password": "StrongPass1!", "full_name": "Found"},
    )
    assert reg.status_code == 200
    r2 = client.post("/api/auth/check-email", json={"email": "  found@example.com "})
    assert r2.status_code == 200
    assert r2.json() == {"exists": True}

    # Invalid email format -> 422
    r3 = client.post("/api/auth/check-email", json={"email": "not-an-email"})
    assert r3.status_code == 422


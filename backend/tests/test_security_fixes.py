import pytest

from app.config import get_settings
from app.routes import auth as auth_route
from app.routes import deps as deps_route
from app.routes import execution as exec_route
from app.routes import planning as plan_route
from app.routes import sync as sync_route
from test_auth_and_db import _FakeCollection, _FakeDB


class _SyncFakeDB(_FakeDB):
    def __init__(self):
        super().__init__()
        self.chats = _FakeCollection()
        self.messages = _FakeCollection()
        self.sync_logs = _FakeCollection()
        self.plans = _FakeCollection()


@pytest.fixture
def sec_client(make_isolated_client, monkeypatch):
    fake_db = _SyncFakeDB()

    async def _fake_get_db():
        return fake_db

    async def _noop(*args, **kwargs):
        return None

    monkeypatch.setattr(plan_route, "get_db", _fake_get_db)
    monkeypatch.setattr(sync_route, "get_database", lambda: fake_db)
    monkeypatch.setattr(plan_route.orchestrator, "run_autonomous_plan", _noop)

    with make_isolated_client(fake_db) as client:
        yield client, fake_db


def _register(client, email):
    res = client.post(
        "/api/auth/register",
        json={"email": email, "password": "Password123!", "full_name": "Tester"},
    )
    assert res.status_code == 200, res.text
    return res.json()["access_token"]


def test_sync_message_ownership_and_soft_delete(sec_client):
    client, db = sec_client
    alice_tok = _register(client, "alice_sync@example.com")
    bob_tok = _register(client, "bob_sync@example.com")
    alice_h = {"Authorization": f"Bearer {alice_tok}"}
    bob_h = {"Authorization": f"Bearer {bob_tok}"}

    # Alice creates a chat and a message
    r1 = client.post(
        "/api/sync/delta",
        headers=alice_h,
        json={
            "device_id": "d1",
            "last_sync_clock": 0,
            "pending_changes": [
                {"entity_type": "chats", "entity_id": "c1", "operation": "INSERT", "delta_payload": {"title": "Alice"}, "vector_clock": 1},
                {"entity_type": "messages", "entity_id": "m1", "operation": "INSERT", "delta_payload": {"chat_id": "c1", "content": "secret"}, "vector_clock": 2},
            ],
        },
    )
    assert r1.status_code == 200
    assert any(m["message_id"] == "m1" for m in db.messages.docs)

    # Bob tries to UPDATE & DELETE Alice's message omitting chat_id + INSERT into nonexistent chat
    r2 = client.post(
        "/api/sync/delta",
        headers=bob_h,
        json={
            "device_id": "d2",
            "last_sync_clock": 0,
            "pending_changes": [
                {"entity_type": "messages", "entity_id": "m1", "operation": "UPDATE", "delta_payload": {"content": "hacked"}, "vector_clock": 99},
                {"entity_type": "messages", "entity_id": "m1", "operation": "DELETE", "delta_payload": {}, "vector_clock": 100},
                {"entity_type": "messages", "entity_id": "m_orphan", "operation": "INSERT", "delta_payload": {"chat_id": "missing", "content": "orphan"}, "vector_clock": 101},
            ],
        },
    )
    assert r2.status_code == 200
    m1 = next(m for m in db.messages.docs if m["message_id"] == "m1")
    assert m1["content"] == "secret"
    assert not m1.get("deleted")
    assert not any(m["message_id"] == "m_orphan" for m in db.messages.docs)

    # Alice deletes her own message -> soft deleted, NOT hard removed
    r3 = client.post(
        "/api/sync/delta",
        headers=alice_h,
        json={
            "device_id": "d1",
            "last_sync_clock": 0,
            "pending_changes": [
                {"entity_type": "messages", "entity_id": "m1", "operation": "DELETE", "delta_payload": {"chat_id": "c1"}, "vector_clock": 5},
            ],
        },
    )
    assert r3.status_code == 200
    m1_after = next(m for m in db.messages.docs if m["message_id"] == "m1")
    assert m1_after["deleted"] is True


def test_execute_plan_validates_dag_and_ownership(sec_client):
    client, db = sec_client
    alice_tok = _register(client, "alice_plan@example.com")
    bob_tok = _register(client, "bob_plan@example.com")
    alice_h = {"Authorization": f"Bearer {alice_tok}"}
    bob_h = {"Authorization": f"Bearer {bob_tok}"}

    # Empty steps -> 422
    assert client.post("/api/plan/p1/execute", headers=alice_h, json={"goal": "x", "steps": []}).status_code == 422

    # Cycle -> 422
    cyclic = {
        "goal": "loop",
        "steps": [
            {"id": "a", "title": "A", "depends_on": ["b"]},
            {"id": "b", "title": "B", "depends_on": ["a"]},
        ],
    }
    assert client.post("/api/plan/p1/execute", headers=alice_h, json=cyclic).status_code == 422

    # Valid plan owned by Alice -> 200
    valid = {"goal": "build", "steps": [{"id": "s1", "title": "Step 1", "depends_on": []}]}
    assert client.post("/api/plan/p_alice/execute", headers=alice_h, json=valid).status_code == 200

    # Bob executing Alice's plan -> 403 (previously masked as 500)
    assert client.post("/api/plan/p_alice/execute", headers=bob_h, json=valid).status_code == 403


def test_critic_size_limit_and_piston_opt_in(sec_client, monkeypatch):
    client, _ = sec_client
    tok = _register(client, "alice_exec@example.com")
    headers = {"Authorization": f"Bearer {tok}"}

    # Oversized critic request -> rejected by Pydantic (422) or size guard (413)
    big_code = "x = 1\n" * 10000
    res = client.post("/api/critic", headers=headers, json={"code": big_code, "language": "python"})
    assert res.status_code in (413, 422)

    # Remote Piston disabled by default when Docker unavailable
    monkeypatch.setattr(exec_route, "docker_client", None)
    monkeypatch.setattr(exec_route.settings, "ALLOW_NATIVE_CODE_EXECUTION", False)
    monkeypatch.setattr(exec_route.settings, "ALLOW_REMOTE_PISTON_FALLBACK", False)
    exec_res = client.post("/api/execute", headers=headers, json={"code": "print(1)", "language": "python"})
    assert exec_res.status_code == 200
    assert "ALLOW_REMOTE_PISTON_FALLBACK" in (exec_res.json().get("error") or "")

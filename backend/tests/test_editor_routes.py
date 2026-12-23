import pytest
from fastapi.testclient import TestClient

from app import main as app_main
from app.routes import auth as auth_route
from app.routes import deps as deps_route
from app.routes import editor as editor_route
from app.services import gemini_service
from test_auth_and_db import _FakeDB


@pytest.fixture
def isolated_editor_client(monkeypatch):
    fake_db = _FakeDB()
    auth_route._failed_logins.clear()
    app_main.limiter.reset()

    async def _fake_get_db():
        return fake_db

    async def _noop():
        return None

    monkeypatch.setattr(auth_route, "get_db", _fake_get_db)
    monkeypatch.setattr(deps_route, "get_database", lambda: fake_db)
    monkeypatch.setattr(app_main, "get_database", lambda: fake_db)
    monkeypatch.setattr(app_main, "connect_to_mongo", _noop)
    monkeypatch.setattr(app_main, "close_mongo_connection", _noop)
    monkeypatch.setattr(app_main.task_engine, "start", lambda num_workers=3: _noop())
    monkeypatch.setattr(app_main.task_engine, "stop", _noop)
    monkeypatch.setattr(app_main.socket_manager, "send_heartbeat", _noop)

    with TestClient(app_main.app) as client:
        reg = client.post("/api/auth/register", json={"email": "ed@example.com", "password": "StrongPass1!"})
        headers = {"Authorization": f"Bearer {reg.json()['access_token']}"}
        yield client, headers


def test_editor_routes_require_auth(isolated_editor_client):
    client, _ = isolated_editor_client
    assert client.post("/api/editor/lint", json={"code": "x=1", "language": "python"}).status_code == 401
    assert client.post("/api/editor/format", json={"code": "x=1", "language": "python"}).status_code == 401
    assert client.post("/api/ai/complete", json={"prefix": "def ", "language": "python"}).status_code == 401


def test_lint_python_syntax_size_limit_and_unsupported(isolated_editor_client):
    client, headers = isolated_editor_client

    bad_py = client.post("/api/editor/lint", json={"code": "def broken(\n", "language": "python"}, headers=headers)
    assert bad_py.status_code == 200
    body = bad_py.json()
    assert body["supported"] is True
    assert body["provider"] == "backend"
    assert len(body["markers"]) >= 1
    assert body["markers"][0]["severity"] == "error"

    js = client.post("/api/editor/lint", json={"code": "const a = 1;", "language": "javascript"}, headers=headers)
    assert js.status_code == 200
    assert js.json()["provider"] == "monaco"

    unsupported = client.post("/api/editor/lint", json={"code": "echo hi", "language": "bash"}, headers=headers)
    assert unsupported.status_code == 200
    assert unsupported.json()["supported"] is False

    oversized = client.post(
        "/api/editor/lint",
        json={"code": "a" * (editor_route.MAX_CODE_BYTES + 10), "language": "python"},
        headers=headers,
    )
    assert oversized.status_code == 413


def test_format_json_python_and_unsupported(isolated_editor_client):
    client, headers = isolated_editor_client

    js = client.post(
        "/api/editor/format",
        json={"code": '{"a":1,"b":2}', "language": "json", "tab_size": 4},
        headers=headers,
    )
    assert js.status_code == 200
    assert js.json()["formatted"] == '{\n    "a": 1,\n    "b": 2\n}\n'

    py = client.post(
        "/api/editor/format",
        json={"code": "def f():   \r\n\treturn 1  \r\n", "language": "python", "tab_size": 4},
        headers=headers,
    )
    assert py.status_code == 200
    assert py.json()["formatted"] == "def f():\n    return 1\n"

    bad = client.post(
        "/api/editor/format",
        json={"code": "echo hi", "language": "bash"},
        headers=headers,
    )
    assert bad.status_code == 200
    assert bad.json()["supported"] is False


def test_inline_complete_strips_fences_and_keeps_request_id(isolated_editor_client, monkeypatch):
    client, headers = isolated_editor_client

    async def _fake_generate(contents):
        return "```python\n    return a + b\n```"

    monkeypatch.setattr(gemini_service, "generate", _fake_generate)

    res = client.post(
        "/api/ai/complete",
        json={"prefix": "def add(a, b):\n", "suffix": "", "language": "python", "request_id": 7},
        headers=headers,
    )
    assert res.status_code == 200
    assert res.json() == {"completion": "    return a + b", "request_id": 7}

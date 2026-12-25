import pytest
from fastapi import HTTPException

from app import main as app_main
from app.routes import auth as auth_route
from app.services.agent_roles import AgentRole
from app.services.security_gateway import SecurityGateway
from app.services.tool_registry import build_default_tool_registry


@pytest.mark.asyncio
async def test_sec01_require_admin_blocks_regular_user_and_allows_admin(monkeypatch):
    class _UsersCol:
        def __init__(self, doc):
            self.doc = doc

        async def find_one(self, query, projection=None):
            return self.doc

    from app.routes import deps as deps_route

    monkeypatch.setattr(deps_route, "get_database", lambda: type("DB", (), {"users": _UsersCol({"_id": "u1", "email": "user@example.com", "role": "user"})})())
    with pytest.raises(HTTPException) as exc_info:
        await app_main._require_admin(current_user_id="u1")
    assert exc_info.value.status_code == 403

    monkeypatch.setattr(deps_route, "get_database", lambda: type("DB", (), {"users": _UsersCol({"_id": "a1", "email": "admin@example.com", "role": "admin"})})())
    assert await app_main._require_admin(current_user_id="a1") == "a1"


@pytest.mark.asyncio
async def test_sec01_security_gateway_does_not_store_raw_prompt_in_audit_log():
    gw = SecurityGateway()
    res = await gw.scan_prompt("SECRET_USER_PROMPT_12345", user_id="alice")
    assert res["cleaned_prompt"] == "SECRET_USER_PROMPT_12345"
    stats = gw.get_stats()
    assert len(stats["recent_events"]) == 1
    assert "cleaned_prompt" not in stats["recent_events"][0]
    assert "SECRET_USER_PROMPT_12345" not in str(stats["recent_events"][0])


@pytest.mark.asyncio
async def test_sec02_disabling_2fa_requires_valid_code(monkeypatch):
    class _UsersCol:
        async def find_one(self, query):
            return {"_id": "u1", "two_factor": True, "pending_2fa_code_hash": "", "pending_2fa_expires_at": ""}

        async def update_one(self, *args, **kwargs):
            raise AssertionError("Should not disable 2FA without valid OTP")

    class _DB:
        users = _UsersCol()

    async def _fake_get_db():
        return _DB()

    monkeypatch.setattr(auth_route, "get_db", _fake_get_db)
    req = auth_route.SecurityUpdateRequest(two_factor=False, biometric=False, code="")
    with pytest.raises(HTTPException) as exc_info:
        await auth_route.update_security(req, current_user_id="u1")
    assert exc_info.value.status_code == 400


@pytest.mark.asyncio
async def test_tool_registry_default_handlers_are_awaited_not_coroutines(tmp_path, monkeypatch):
    from app.services import agent_tools_service

    monkeypatch.setattr(agent_tools_service.agent_tools, "workspace_root", str(tmp_path))
    reg = build_default_tool_registry()
    w = await reg.call(
        "write_file",
        {"relative_path": "hi.txt", "content": "hello"},
        agent_role=AgentRole.CODER,
    )
    assert w["ok"] is True
    assert isinstance(w["result"], dict)
    assert w["result"]["status"] == "success"

    r = await reg.call("read_file", {"relative_path": "hi.txt"}, agent_role=AgentRole.CODER)
    assert r["ok"] is True
    assert r["result"]["content"] == "hello"


def test_orchestration_stats_requires_admin_and_prod_rejects_empty_origins():
    from app.config import Settings
    import inspect

    sig = inspect.signature(app_main.orchestration_stats)
    assert sig.parameters["current_user_id"].default.dependency is app_main._require_admin

    s = Settings(
        _env_file=None,
        ENVIRONMENT="production",
        JWT_SECRET="S7x9!mQ2pL4vR8wZ1kN6bC3fH5jD0tY2aE4gU8iO",
        GENIE_AES_KEY="dGhpcy1pcy1hLXN5bnRoZXRpYy10ZXN0LWtleS0zMmI=",
        MONGO_URI="mongodb+srv://test.example.mongodb.net/testdb",
        ALLOWED_ORIGINS="",
        ENABLE_HOTPATCH=False,
        ALLOW_NATIVE_CODE_EXECUTION=False,
        ALLOW_EXECUTION_AUTO_INSTALL=False,
    )
    with pytest.raises(RuntimeError, match="ALLOWED_ORIGINS"):
        s.validate_production_safety()


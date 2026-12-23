import io
import json
import sys
import zipfile
from pathlib import Path

# pyrefly: ignore[missing-import]
import pytest
from fastapi import HTTPException
from starlette.datastructures import UploadFile
from starlette.requests import Request

from app.config import DEFAULT_JWT_SECRET, Settings
from app.services.pg_settings import SQLSettingsStore
from app.services.tracing_service import init_tracing, shutdown_tracing, trace_span


def test_production_safety_rejects_missing_aes_key(monkeypatch):
    monkeypatch.delenv("GENIE_AES_KEY", raising=False)
    s = Settings(
        ENVIRONMENT="production",
        JWT_SECRET="prod-test-secret-0123456789abcdef-XYZ!@#",
        ALLOWED_ORIGINS="https://jinnling.vercel.app",
        MONGO_URI="mongodb+srv://user:pass@cluster.mongodb.net/db",
        ALLOW_NATIVE_CODE_EXECUTION=False,
    )
    with pytest.raises(RuntimeError, match="GENIE_AES_KEY"):
        s.validate_production_safety()


def test_production_safety_passes_with_secure_config(monkeypatch):
    monkeypatch.setenv("GENIE_AES_KEY", "test-aes-key-placeholder-32-bytes==")
    s = Settings(
        ENVIRONMENT="production",
        JWT_SECRET="prod-test-secret-0123456789abcdef-XYZ!@#",
        ALLOWED_ORIGINS="https://jinnling.vercel.app",
        MONGO_URI="mongodb+srv://user:pass@cluster.mongodb.net/db",
        ALLOW_NATIVE_CODE_EXECUTION=False,
    )
    s.validate_production_safety()


def test_production_safety_rejects_low_entropy_jwt(monkeypatch):
    monkeypatch.setenv("GENIE_AES_KEY", "test-aes-key")
    s = Settings(
        ENVIRONMENT="production",
        JWT_SECRET="a" * 40,
        ALLOWED_ORIGINS="https://jinnling.vercel.app",
        MONGO_URI="mongodb+srv://user:pass@cluster.mongodb.net/db",
    )
    with pytest.raises(RuntimeError, match="JWT_SECRET"):
        s.validate_production_safety()


def test_production_safety_rejects_auto_install(monkeypatch):
    monkeypatch.setenv("GENIE_AES_KEY", "test-aes-key")
    s = Settings(
        ENVIRONMENT="production",
        JWT_SECRET="prod-test-secret-0123456789abcdef-XYZ!@#",
        ALLOWED_ORIGINS="https://jinnling.vercel.app",
        MONGO_URI="mongodb+srv://user:pass@cluster.mongodb.net/db",
        ALLOW_NATIVE_CODE_EXECUTION=False,
        ALLOW_EXECUTION_AUTO_INSTALL=True,
    )
    with pytest.raises(RuntimeError, match="ALLOW_EXECUTION_AUTO_INSTALL"):
        s.validate_production_safety()


def test_production_safety_rejects_default_jwt(monkeypatch):
    monkeypatch.setenv("GENIE_AES_KEY", "test-aes-key")
    s = Settings(
        ENVIRONMENT="production",
        JWT_SECRET=DEFAULT_JWT_SECRET,
        ALLOWED_ORIGINS="https://jinnling.vercel.app",
        MONGO_URI="mongodb+srv://user:pass@cluster.mongodb.net/db",
    )
    with pytest.raises(RuntimeError, match="JWT_SECRET"):
        s.validate_production_safety()


@pytest.mark.asyncio
async def test_sql_settings_store_persists_and_audits(tmp_path):
    store = SQLSettingsStore.__new__(SQLSettingsStore)
    store.is_postgres = False
    store.db_path = str(tmp_path / "settings.db")
    store._init_db()

    version = await store.save_user_preferences(
        "user_123", {"temperature": 0.25, "rag_context": False}, device_id="pytest"
    )
    assert version == 1

    prefs = await store.get_user_preferences("user_123")
    assert prefs["temperature"] == 0.25
    assert prefs["rag_context"] is False

    audit = await store.get_audit_trail("user_123")
    assert len(audit) == 1
    assert audit[0]["device"] == "pytest"


def test_tracing_noop_when_phoenix_disabled(monkeypatch):
    monkeypatch.setenv("PHOENIX_ENABLED", "false")
    shutdown_tracing()
    assert init_tracing() is False
    with trace_span("test.span", {"key": "value"}) as span:
        span.set_attribute("extra", 1)
    shutdown_tracing()


def test_promptfoo_offline_contract_provider():
    evals_dir = Path(__file__).resolve().parents[2] / "evals"
    sys.path.insert(0, str(evals_dir))
    # pyrefly: ignore[missing-import]
    import prompt_contract_provider

    res = prompt_contract_provider.call_api(
        "Explain binary search",
        {},
        {
            "vars": {
                "user_prompt": "Explain binary search",
                "language": "python",
                "difficulty": "intermediate",
                "intent": "explain",
                "code": "def bs(): pass",
                "error": "",
            }
        },
    )
    payload = json.loads(res["output"])
    assert "Language: python" in payload["rendered_prompt"]
    assert "Intent: explain" in payload["rendered_prompt"]
    assert "Do not use markdown heading syntax" in payload["system_instruction"]


@pytest.mark.asyncio
async def test_zip_bomb_entry_limit_enforced(tmp_path, monkeypatch):
    from app.routes import upload as upload_route
    from app.services import file_service

    monkeypatch.setattr(file_service, "UPLOAD_DIR", str(tmp_path))

    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", zipfile.ZIP_DEFLATED) as zf:
        for i in range(105):
            zf.writestr(f"f_{i}.txt", "hello")
    buf.seek(0)

    req = Request({"type": "http", "path": "/api/upload", "headers": [], "client": ("127.0.0.1", 12345)})

    class DummyBackgroundTasks:
        def add_task(self, *args, **kwargs):
            pass

    up = UploadFile(filename="too_many.zip", file=buf)
    with pytest.raises(HTTPException) as exc_info:
        await upload_route.upload_files(
            request=req,
            background_tasks=DummyBackgroundTasks(),
            files=[up],
            current_user_id="user_test",
        )
    assert exc_info.value.status_code == 400
    assert "too many files" in exc_info.value.detail.lower()


@pytest.mark.asyncio
async def test_zip_bomb_uncompressed_size_limit_enforced(tmp_path, monkeypatch):
    from app.routes import upload as upload_route
    from app.services import file_service

    monkeypatch.setattr(file_service, "UPLOAD_DIR", str(tmp_path))

    # Highly compressible 105MB zero-byte entry (~100KB compressed, well under 15MB upload cap)
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", zipfile.ZIP_DEFLATED) as zf:
        zf.writestr("bomb.txt", b"\x00" * (105 * 1024 * 1024))
    buf.seek(0)

    req = Request({"type": "http", "path": "/api/upload", "headers": [], "client": ("127.0.0.1", 12346)})

    class DummyBackgroundTasks:
        def add_task(self, *args, **kwargs):
            pass

    up = UploadFile(filename="bomb.zip", file=buf)
    with pytest.raises(HTTPException) as exc_info:
        await upload_route.upload_files(
            request=req,
            background_tasks=DummyBackgroundTasks(),
            files=[up],
            current_user_id="user_test",
        )
    assert exc_info.value.status_code == 400
    assert "100mb" in exc_info.value.detail.lower()


def test_agent_command_allowlist_and_metachar_blocking():
    from app.services.agent_tools_service import AgentToolsService

    svc = AgentToolsService()
    assert svc._sanitize_command("pytest -q") == ["pytest", "-q"]
    assert svc._sanitize_command("python script.py") == ["python", "script.py"]

    for bad in (
        "echo hi; whoami",
        "echo hi && ls",
        "echo hi | cat",
        "echo $(id)",
        "echo `id`",
        "cat file.txt > out.txt",
        "curl https://example.com",
        "python -c 'print(1)'",
        "node -e 'console.log(1)'",
    ):
        with pytest.raises(PermissionError):
            svc._sanitize_command(bad)


@pytest.mark.asyncio
async def test_plan_questions_rejects_foreign_chat_id(monkeypatch):
    from app.routes import planning as planning_route
    from app.services import chat_service

    async def _not_owner(chat_id: str, user_id: str) -> bool:
        return False

    monkeypatch.setattr(chat_service, "is_chat_owner", _not_owner)
    req = planning_route.PlanRequest(user_id="attacker", prompt="Make an app", chat_id="other_users_chat")
    with pytest.raises(HTTPException) as exc_info:
        await planning_route.get_clarifying_questions(req, current_user_id="attacker")
    assert exc_info.value.status_code == 403

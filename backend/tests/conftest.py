import sys
from pathlib import Path

import pytest

BACKEND_ROOT = Path(__file__).resolve().parent.parent
if str(BACKEND_ROOT) not in sys.path:
    sys.path.insert(0, str(BACKEND_ROOT))


async def _noop(*args, **kwargs):
    return None


@pytest.fixture(autouse=True)
def _isolate_agent_quota_store(monkeypatch, tmp_path):
    """Prevent unit tests from polluting backend/data/genie_settings.db."""
    from app.routes import agent as agent_route
    from app.services import llm_gateway, provider_limits

    isolated_quota = provider_limits.AgentQuotaStore(db_path=str(tmp_path / "test_quota.db"))
    monkeypatch.setattr(provider_limits, "agent_quota_store", isolated_quota)
    monkeypatch.setattr(llm_gateway, "agent_quota_store", isolated_quota)
    monkeypatch.setattr(agent_route, "agent_quota_store", isolated_quota)
    try:
        from app.routes import chat as chat_route
        monkeypatch.setattr(chat_route, "agent_quota_store", isolated_quota)
    except ImportError:
        pass
    return isolated_quota


@pytest.fixture
def make_isolated_client(monkeypatch):
    """Factory fixture creating a FastAPI TestClient wired to an isolated fake DB.

    Centralizes startup monkeypatches and dependency overrides so individual test
    modules stop duplicating `_noop` lifecycle stubs.
    """
    from fastapi.testclient import TestClient
    from app import main as app_main
    from app.database import get_db
    from app.routes import (
        auth as auth_route,
        deps as deps_route,
        notifications as notifications_route,
        security as security_route,
        storage as storage_route,
    )

    def _create(fake_db):
        auth_route._failed_logins.clear()
        app_main.limiter.reset()

        async def _fake_get_db():
            return fake_db

        # Override FastAPI dependencies where supported and patch module refs used directly
        app_main.app.dependency_overrides[get_db] = _fake_get_db
        monkeypatch.setattr(auth_route, "get_db", _fake_get_db)
        monkeypatch.setattr(notifications_route, "get_db", _fake_get_db)
        monkeypatch.setattr(storage_route, "get_db", _fake_get_db)
        monkeypatch.setattr(deps_route, "get_database", lambda: fake_db)
        monkeypatch.setattr(security_route, "get_database", lambda: fake_db)
        monkeypatch.setattr(app_main, "get_database", lambda: fake_db)
        monkeypatch.setattr(app_main, "connect_to_mongo", _noop)
        monkeypatch.setattr(app_main, "close_mongo_connection", _noop)
        monkeypatch.setattr(app_main.task_engine, "start", lambda num_workers=3: _noop())
        monkeypatch.setattr(app_main.task_engine, "stop", _noop)
        monkeypatch.setattr(app_main.socket_manager, "send_heartbeat", _noop)

        return TestClient(app_main.app)

    yield _create
    from app import main as app_main
    app_main.app.dependency_overrides.clear()

import inspect
import time
import pytest
from types import SimpleNamespace

from app.config import Settings, get_settings
from app.routes import execution as exec_route


def test_public_piston_removed_and_hardened_sandbox_flags():
    src = inspect.getsource(exec_route)
    assert "emkc.org" not in src
    assert "ALLOW_REMOTE_PISTON_FALLBACK" not in src
    assert "network_disabled=True" in src
    assert "pids_limit=64" in src
    assert 'user="nobody"' in src
    assert "read_only=True" in src
    assert "volumes=" not in src
    assert "mounts=" not in src
    assert "settings.EXECUTION_TIMEOUT" in src
    assert "150.0" not in src


def test_docker_sandbox_passes_resource_limits_and_removes_container():
    captured = {}

    class FakeContainer:
        removed = False

        def wait(self, timeout=None):
            captured["wait_timeout"] = timeout
            return {"StatusCode": 0}

        def logs(self, stdout=True, stderr=True):
            return b"sandbox ok\n"

        def kill(self):
            pass

        def remove(self, force=False):
            self.removed = True
            captured["removed_force"] = force

    fake_container = FakeContainer()

    class FakeContainers:
        def run(self, **kwargs):
            captured.update(kwargs)
            return fake_container

    fake_client = SimpleNamespace(containers=FakeContainers())
    res = exec_route._run_in_docker_sandbox(fake_client, "python", "print('ok')", 10.0, time.time(), "u1")
    assert res.output == "sandbox ok\n"
    assert res.error is None
    assert captured["image"] == "python:3.12-slim"
    assert captured["network_disabled"] is True
    assert captured["mem_limit"] == "128m"
    assert captured["cpu_quota"] == 50000
    assert captured["pids_limit"] == 64
    assert captured["user"] == "nobody"
    assert captured["read_only"] is True
    assert "volumes" not in captured and "mounts" not in captured
    assert captured["wait_timeout"] == 10.0
    assert fake_container.removed is True and captured["removed_force"] is True


def test_production_refuses_native_code_execution():
    s = Settings(
        ENVIRONMENT="production",
        JWT_SECRET="A1b2C3d4E5f6G7h8I9j0K1l2M3n4O5p6Q7r8",
        ALLOWED_ORIGINS="https://app.example.com",
        MONGO_URI="mongodb+srv://prod.example.com/db",
        ALLOW_NATIVE_CODE_EXECUTION=True,
        _env_file=None,
    )
    with pytest.raises(RuntimeError, match="ALLOW_NATIVE_CODE_EXECUTION"):
        s.validate_production_safety()


def test_allow_native_disabled_in_settings():
    assert get_settings().ALLOW_NATIVE_CODE_EXECUTION is False

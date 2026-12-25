import logging
from unittest.mock import AsyncMock

import httpx
import pytest

from app.config import get_settings
from app.services.local_inference_provider import LocalInferenceProvider


def test_local_model_defaults_match_served_and_timeout_1500():
    s = get_settings()
    assert s.LOCAL_LLM_HEALTH_TIMEOUT_MS == 1500
    assert s.LOCAL_LLM_MODEL == "qwen2.5-coder-1.5b-instruct-q4_k_m.gguf"
    assert s.MODEL_PROVIDERS[s.LOCAL_LLM_MODEL] == "local"
    assert s.MODEL_TIERS[s.LOCAL_LLM_MODEL] == "free"


@pytest.mark.asyncio
async def test_health_check_reuses_pooled_client_and_logs_failures(monkeypatch, caplog):
    calls = []

    class FakePooledClient:
        is_closed = False

        async def get(self, url, headers=None, timeout=None):
            calls.append((url, timeout))
            raise httpx.ConnectTimeout("timeout")

    fake = FakePooledClient()
    monkeypatch.setattr("app.services.http_client.get_http_client", lambda _t: fake)

    provider = LocalInferenceProvider()
    with caplog.at_level(logging.WARNING):
        ok, model = await provider.health_check(use_cache=False)

    assert ok is False and model is None
    assert len(calls) == 2
    assert all(t == 1.5 for _, t in calls)
    assert any("probe failed" in r.message for r in caplog.records)


@pytest.mark.asyncio
async def test_health_check_resolves_served_model_id_and_caches(monkeypatch):
    class FakePooledClient:
        is_closed = False

        async def get(self, url, headers=None, timeout=None):
            return httpx.Response(200, json={"data": [{"id": ".\\qwen2.5-coder-1.5b-instruct-q4_k_m.gguf"}]})

    monkeypatch.setattr("app.services.http_client.get_http_client", lambda _t: FakePooledClient())
    provider = LocalInferenceProvider()
    ok, resolved = await provider.health_check(use_cache=False)
    assert ok is True
    assert resolved == ".\\qwen2.5-coder-1.5b-instruct-q4_k_m.gguf"
    assert provider.is_cached_available() is True

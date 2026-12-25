import asyncio
import json
from types import SimpleNamespace

import httpx
import pytest

from app.config import get_settings
from app.prompts.templates import LOCAL_CODE_SYSTEM_INSTRUCTION
from app.services import llm_gateway
from app.services.local_inference_provider import LocalInferenceProvider, local_inference_provider
from app.services.provider_limits import AgentQuotaStore, build_agent_status


def test_local_config_defaults_use_small_apache_model():
    s = get_settings()
    assert s.LOCAL_LLM_MODEL == "qwen2.5-coder-1.5b-instruct-q4_k_m.gguf"
    assert s.LOCAL_LLM_HEALTH_TIMEOUT_MS == 1500
    assert s.LOCAL_LLM_MAX_TOKENS >= 1024
    assert s.LOCAL_LLM_TTFT_TIMEOUT_S >= 8.0
    assert s.MODEL_DISPLAY_NAMES["qwen2.5-coder-1.5b-instruct-q4_k_m.gguf"] == "Qwen 2.5 Coder 1.5B (Local)"
    assert s.MODEL_TIERS["qwen2.5-coder-1.5b-instruct-q4_k_m.gguf"] == "free"
    assert s.MODEL_PROVIDERS["qwen2.5-coder-1.5b-instruct-q4_k_m.gguf"] == "local"


@pytest.mark.asyncio
async def test_local_provider_serializes_requests_and_uses_code_prompt():
    active = 0
    max_active = 0
    seen_payloads = []

    async def handler(request: httpx.Request) -> httpx.Response:
        nonlocal active, max_active
        body = json.loads(request.content.decode("utf-8"))
        seen_payloads.append(body)
        active += 1
        max_active = max(max_active, active)
        await asyncio.sleep(0.03)
        active -= 1
        sse = (
            'data: {"choices":[{"delta":{"content":"```python\\nprint(1)\\n```"}}]}\n\n'
            "data: [DONE]\n\n"
        ).encode("utf-8")
        return httpx.Response(200, content=sse)

    provider = LocalInferenceProvider(base_url="http://127.0.0.1:8080/v1")
    client = httpx.AsyncClient(transport=httpx.MockTransport(handler))

    async def _call(idx: int):
        out = []
        async for ch in provider.stream_generate(
            [{"role": "user", "content": f"task {idx}"}],
            client=client,
        ):
            out.append(ch)
        return "".join(out)

    r1, r2 = await asyncio.gather(_call(1), _call(2))
    await client.aclose()

    assert "print(1)" in r1 and "print(1)" in r2
    assert max_active == 1  # Semaphore(1) queued second request cleanly
    assert seen_payloads[0]["temperature"] == 0.15
    assert seen_payloads[0]["messages"][0]["content"] == LOCAL_CODE_SYSTEM_INSTRUCTION


@pytest.mark.asyncio
async def test_health_cache_and_local_model_picker_visibility(tmp_path):
    calls = 0

    def handler(request: httpx.Request) -> httpx.Response:
        nonlocal calls
        calls += 1
        return httpx.Response(200, json={"data": [{"id": "qwen3-1.7b"}]})

    client = httpx.AsyncClient(transport=httpx.MockTransport(handler))
    local_inference_provider.reset_health_cache()
    try:
        ok1, mid1 = await local_inference_provider.health_check(client=client, use_cache=True)
        ok2, mid2 = await local_inference_provider.health_check(client=client, use_cache=True)
        assert ok1 and ok2 and mid1 == mid2
        assert calls == 1  # second call served from cache

        store = AgentQuotaStore(db_path=str(tmp_path / "q.db"))
        s = get_settings().model_copy(update={"LOCAL_LLM_ENABLED": True})
        snap_on = build_agent_status("u1", s, quota_store=store, plan="free")
        local_opt = next(o for o in snap_on["model_options"] if o["provider"] == "local")
        assert local_opt["display_name"] == "Qwen 2.5 Coder 1.5B (Local)"
        assert local_opt["available"] is True
        assert local_opt["locked"] is False

        # When health cache is reset/offline, Local is marked unavailable.
        local_inference_provider.reset_health_cache()
        snap_off = build_agent_status("u1", s, quota_store=store, plan="free")
        local_opt_off = next(o for o in snap_off["model_options"] if o["provider"] == "local")
        assert local_opt_off["available"] is False
    finally:
        local_inference_provider.reset_health_cache()
        await client.aclose()


@pytest.mark.asyncio
async def test_explicit_local_offline_reports_unavailable_without_cloud_switch(monkeypatch, tmp_path):
    monkeypatch.setattr(
        "app.services.pg_settings.resolve_active_configuration",
        lambda _u, _c: asyncio.sleep(0, result={}),
    )
    monkeypatch.setattr(llm_gateway, "agent_quota_store", AgentQuotaStore(db_path=str(tmp_path / "q2.db")))
    monkeypatch.setattr(llm_gateway.local_inference_provider, "health_check", lambda: asyncio.sleep(0, result=(False, None)))

    async def _fail_if_called(*a, **kw):
        raise AssertionError("Must not switch to cloud when user explicitly picked Local")
        yield ""  # pragma: no cover

    monkeypatch.setattr(llm_gateway.gemini_service, "stream_generate", _fail_if_called)

    events = [
        json.loads(ev.data)
        async for ev in llm_gateway.stream_with_failover(
            provider="local",
            model_name="qwen3-1.7b",
            prompt_text="Write hello world in Python",
            history=[],
            current_user_id="u1",
            chat_id="c-local",
            msg_type="generate",
            language="python",
        )
    ]
    assert any(e.get("model_unavailable") is True for e in events)

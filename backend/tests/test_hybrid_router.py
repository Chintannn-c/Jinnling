import asyncio
import json
import re
from types import SimpleNamespace

import httpx
import pytest

from app.services.local_inference_provider import LocalInferenceProvider
from app.services.routing.task_router import TaskRouter
from app.services import llm_gateway


def _parse_sse_events(events):
    parsed = []
    for ev in events:
        data = ev.data if hasattr(ev, "data") else str(ev)
        parsed.append(json.loads(data))
    return parsed


def test_task_router_routes_simple_prompts_locally():
    router = TaskRouter()
    for prompt in [
        "Hi there!",
        "Fix grammar: he go to store yesterday.",
        "Format this JSON nicely: {\"a\":1}",
        "Rename variable x to total_count in this snippet.",
    ]:
        decision = router.route(prompt)
        assert decision.target == "local"
        assert decision.reason == "simple_task"


def test_task_router_routes_complex_prompts_to_cloud():
    router = TaskRouter()

    assert router.route("Say hello", plan_mode=True).target == "cloud"
    assert router.route("Say hello", deep_mode=True).target == "cloud"
    assert router.route("Explain this file", file_ids=["file-1"]).target == "cloud"
    assert router.route("Explain bug", msg_type="debug").target == "cloud"
    assert (
        router.route("Design a microservice architecture with database schema").target
        == "cloud"
    )
    long_prompt = "code line\n" * 800  # > 1,500 estimated tokens
    decision = router.route(long_prompt)
    assert decision.target == "cloud"
    assert decision.reason == "token_threshold_exceeded"


def test_task_router_override_flags():
    router = TaskRouter()
    assert router.route("Hi", force_cloud=True).target == "cloud"
    assert (
        router.route(
            "Design a distributed Kubernetes architecture", force_local=True
        ).target
        == "local"
    )


@pytest.mark.asyncio
async def test_local_provider_health_and_sse_streaming():
    def handler(request: httpx.Request) -> httpx.Response:
        if request.url.path == "/v1/models":
            return httpx.Response(200, json={"data": [{"id": "qwen2.5-3b-instruct"}]})
        if request.url.path == "/v1/chat/completions":
            assert request.headers.get("ngrok-skip-browser-warning") == "true"
            sse = (
                'data: {"choices":[{"delta":{"content":"Hello "}}]}\n\n'
                'data: {"choices":[{"delta":{"content":"local!"}}],'
                '"usage":{"prompt_tokens":10,"completion_tokens":2,"total_tokens":12}}\n\n'
                "data: [DONE]\n\n"
            ).encode("utf-8")
            return httpx.Response(200, content=sse)
        return httpx.Response(404)

    transport = httpx.MockTransport(handler)
    client = httpx.AsyncClient(transport=transport)
    provider = LocalInferenceProvider(base_url="https://demo.ngrok-free.dev/v1")

    healthy, model_id = await provider.health_check(client=client)
    assert healthy is True
    assert model_id == "qwen2.5-3b-instruct"

    meta = {}
    chunks = []
    async for ch in provider.stream_generate(
        [{"role": "user", "content": "Hi"}],
        model=model_id,
        meta_out=meta,
        client=client,
    ):
        chunks.append(ch)
    await client.aclose()

    assert "".join(chunks) == "Hello local!"
    assert meta["provider"] == "local"
    assert meta["model"] == "qwen2.5-3b-instruct"
    assert meta["total_tokens"] == 12


@pytest.mark.asyncio
async def test_gateway_escalates_to_cloud_when_local_offline_or_slow(monkeypatch, tmp_path):
    async def stub_settings(_uid, _cid):
        return {}

    async def stub_save_message(**kwargs):
        return "msg-1"

    monkeypatch.setattr(
        "app.services.pg_settings.resolve_active_configuration", stub_settings
    )
    monkeypatch.setattr(llm_gateway.chat_service, "save_message", stub_save_message)
    from app.config import get_settings
    from app.services.provider_limits import AgentQuotaStore

    monkeypatch.setattr(
        llm_gateway,
        "agent_quota_store",
        AgentQuotaStore(db_path=str(tmp_path / "router_q.db")),
    )
    monkeypatch.setattr(
        llm_gateway,
        "get_settings",
        lambda: get_settings().model_copy(
            update={
                "GEMINI_API_KEY_1": "AIzaTestKeyForRouter0001",
                "GROQ_API_KEY": "gsk_TestKeyForRouter0001",
                "GEMINI_MODEL": "gemini-2.5-flash",
                "LOCAL_LLM_ENABLED": True,
                "LOCAL_LLM_BASE_URL": "http://127.0.0.1:8080/v1",
                "LOCAL_LLM_MODEL": "",
                "LOCAL_LLM_API_KEY": "local-no-key",
                "LOCAL_LLM_HEALTH_TIMEOUT_MS": 500,
                "LOCAL_LLM_TTFT_TIMEOUT_S": 0.05,
                "LOCAL_LLM_MAX_TOKENS": 512,
                "LOCAL_LLM_CONTEXT_LIMIT": 2048,
                "LOCAL_ROUTER_TOKEN_THRESHOLD": 1500,
                "CACHE_ENABLED": False,
            }
        ),
    )
    monkeypatch.setattr(
        llm_gateway,
        "get_user_subscription",
        lambda _uid, settings=None: asyncio.sleep(0, result={"plan": "free"}),
    )

    # Case A: Local offline -> escalate to Cloud (Gemini)
    async def offline_health():
        return False, None

    async def fake_gemini_stream(*args, **kwargs):
        if kwargs.get("meta_out") is not None:
            kwargs["meta_out"].update(
                {"provider": "gemini", "model": "gemini-2.5-flash", "total_tokens": 9}
            )
        yield "Cloud reply"

    monkeypatch.setattr(llm_gateway.local_inference_provider, "health_check", offline_health)
    monkeypatch.setattr(llm_gateway.gemini_service, "stream_generate", fake_gemini_stream)

    events = [
        ev
        async for ev in llm_gateway.stream_with_failover(
            provider="gemini",
            model_name=None,
            prompt_text="Hi there",
            history=[],
            current_user_id="u1",
            chat_id="c1",
            msg_type="generate",
            language="python",
        )
    ]
    payloads = _parse_sse_events(events)
    texts = "".join(p.get("text", "") for p in payloads)
    assert texts == "Cloud reply"
    assert any("escalating to Cloud API" in p.get("status", "") for p in payloads)

    # Case B: Local healthy but stalls past TTFT -> escalate to Cloud
    async def online_health():
        return True, "local-3b"

    async def hanging_local_stream(*args, **kwargs):
        await asyncio.sleep(0.5)
        yield "too late"

    monkeypatch.setattr(llm_gateway.local_inference_provider, "health_check", online_health)
    monkeypatch.setattr(
        llm_gateway.local_inference_provider, "stream_generate", hanging_local_stream
    )

    events_slow = [
        ev
        async for ev in llm_gateway.stream_with_failover(
            provider="gemini",
            model_name=None,
            prompt_text="Fix grammar: hello world",
            history=[],
            current_user_id="u1",
            chat_id="c2",
            msg_type="generate",
            language="python",
        )
    ]
    assert "".join(p.get("text", "") for p in _parse_sse_events(events_slow)) == "Cloud reply"

    # Case C: Both local and cloud unavailable -> exact fallback error
    async def failing_gemini(*args, **kwargs):
        if False:
            yield ""
        raise RuntimeError("Gemini down")

    async def failing_groq(*args, **kwargs):
        if False:
            yield ""
        raise RuntimeError("Groq down")

    monkeypatch.setattr(llm_gateway.local_inference_provider, "health_check", offline_health)
    monkeypatch.setattr(llm_gateway.gemini_service, "stream_generate", failing_gemini)
    monkeypatch.setattr(llm_gateway.groq_service, "stream_generate", failing_groq)

    events_err = [
        ev
        async for ev in llm_gateway.stream_with_failover(
            provider="gemini",
            model_name=None,
            prompt_text="Hi",
            history=[],
            current_user_id="u1",
            chat_id="c3",
            msg_type="generate",
            language="python",
        )
    ]
    payloads_err = _parse_sse_events(events_err)
    assert any(p.get("error") == "AI can't generate answer, please try later" for p in payloads_err)


def test_ngrok_cors_regex_allows_dev_tunnels():
    from app.main import cors_regex

    assert cors_regex is not None
    assert re.match(cors_regex, "https://unrecorded-unpretended-loretta.ngrok-free.dev")
    assert re.match(cors_regex, "https://demo-123.ngrok-free.app")
    assert re.match(cors_regex, "http://localhost:58631")
    assert not re.match(cors_regex, "https://evil.example.com")

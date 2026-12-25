"""Tests for StreamRequest mode rules and real web/deep SSE events."""

import json
from unittest.mock import AsyncMock, patch

# pyrefly: ignore[missing-import]
import pytest
from pydantic import ValidationError

from app.models.requests import StreamRequest
from app.services import llm_gateway


def test_stream_request_rejects_plan_with_deep_or_web():
    with pytest.raises(ValidationError):
        StreamRequest(user_id="u1", prompt="hi", plan_mode=True, deep_mode=True)

    with pytest.raises(ValidationError):
        StreamRequest(user_id="u1", prompt="hi", plan_mode=True, web_search=True)

    # Valid combinations
    assert StreamRequest(user_id="u1", prompt="hi").plan_mode is False
    assert StreamRequest(user_id="u1", prompt="hi", deep_mode=True, web_search=True).web_search is True
    assert StreamRequest(user_id="u1", prompt="hi", plan_mode=True).plan_mode is True


@pytest.mark.asyncio
async def test_web_search_sse_events_filter_unsafe_urls_and_report_count():
    fake_results = [
        {"title": "FastAPI Docs", "url": "https://fastapi.tiangolo.com", "snippet": "Fast framework"},
        {"title": "Bad Link", "url": "javascript:alert(1)", "snippet": "unsafe"},
    ]

    async def _fake_stream(*args, **kwargs):
        yield "Hello [1](https://fastapi.tiangolo.com)"

    with patch(
        "app.services.web_search_service.search_web",
        new=AsyncMock(return_value=fake_results),
    ), patch(
        "app.services.llm_gateway.gemini_service.stream_generate",
        side_effect=_fake_stream,
    ), patch(
        "app.services.llm_gateway.chat_service.save_message",
        new=AsyncMock(return_value="m1"),
    ):
        events = []
        async for ev in llm_gateway.stream_with_failover(
            provider="gemini",
            model_name="gemini-2.5-flash",
            prompt_text="latest fastapi",
            history=[],
            current_user_id="u1",
            chat_id="c1",
            msg_type="generate",
            language="python",
            web_search=True,
            web_search_query="latest fastapi",
            force_cloud=True,
        ):
            events.append(json.loads(ev.data))

    ws_events = [e for e in events if e.get("type") == "web_search"]
    assert ws_events[0]["state"] == "searching"
    assert ws_events[1]["state"] == "done"
    assert ws_events[1]["count"] == 1
    assert ws_events[1]["sources"][0]["url"] == "https://fastapi.tiangolo.com"
    assert ws_events[1]["not_verified"] is False


@pytest.mark.asyncio
async def test_web_search_empty_marks_not_verified():
    async def _fake_stream(*args, **kwargs):
        yield "General knowledge reply"

    with patch(
        "app.services.web_search_service.search_web",
        new=AsyncMock(return_value=[]),
    ), patch(
        "app.services.llm_gateway.gemini_service.stream_generate",
        side_effect=_fake_stream,
    ), patch(
        "app.services.llm_gateway.chat_service.save_message",
        new=AsyncMock(return_value="m2"),
    ):
        events = []
        async for ev in llm_gateway.stream_with_failover(
            provider="gemini",
            model_name="gemini-2.5-flash",
            prompt_text="obscure query",
            history=[],
            current_user_id="u1",
            chat_id="c2",
            msg_type="generate",
            language="python",
            web_search=True,
            web_search_query="obscure query",
            force_cloud=True,
        ):
            events.append(json.loads(ev.data))

    ws_events = [e for e in events if e.get("type") == "web_search"]
    assert ws_events[-1]["state"] == "empty"
    assert ws_events[-1]["not_verified"] is True


@pytest.mark.asyncio
async def test_web_search_failure_marks_not_verified():
    async def _fake_stream(*args, **kwargs):
        yield "Fallback without web verification"

    with patch(
        "app.services.web_search_service.search_web",
        new=AsyncMock(side_effect=RuntimeError("Tavily 503")),
    ), patch(
        "app.services.llm_gateway.gemini_service.stream_generate",
        side_effect=_fake_stream,
    ), patch(
        "app.services.llm_gateway.chat_service.save_message",
        new=AsyncMock(return_value="m3"),
    ):
        events = []
        async for ev in llm_gateway.stream_with_failover(
            provider="gemini",
            model_name="gemini-2.5-flash",
            prompt_text="check failure handling",
            history=[],
            current_user_id="u1",
            chat_id="c3",
            msg_type="generate",
            language="python",
            web_search=True,
            web_search_query="check failure handling",
            force_cloud=True,
        ):
            events.append(json.loads(ev.data))

    ws_events = [e for e in events if e.get("type") == "web_search"]
    assert ws_events[0]["state"] == "searching"
    assert ws_events[-1]["state"] == "error"
    assert ws_events[-1]["not_verified"] is True


@pytest.mark.asyncio
async def test_deep_mode_emits_role_statuses_and_names_failed_role():
    from app.services.orchestrator_service import AIOrchestrator

    orch = AIOrchestrator()
    emitted = []

    async def _on_event(evt):
        emitted.append(evt)

    async def _fake_exec(role, prompt, history, context, workflow_id, user_id=""):
        if role.value == "coder":
            return {"agent_name": "Coder", "role": "coder", "content": "def ok(): return 1", "model": "m", "latency": 0.1}
        return {"agent_name": "Auditor", "error": "timeout"}

    async def _fake_synth(*args, **kwargs):
        yield "Merged answer"

    with patch(
        "app.services.orchestrator_service.security_gateway.scan_prompt",
        new=AsyncMock(return_value={"verdict": "SAFE", "cleaned_prompt": "build x"}),
    ), patch(
        "app.services.orchestrator_service.task_analyzer.analyze",
        new=AsyncMock(return_value={"selected_agents": ["coder", "auditor"], "task_type": "code", "confidence": 0.9}),
    ), patch(
        "app.services.orchestrator_service.indexer.search_context",
        new=AsyncMock(return_value=[]),
    ), patch.object(
        orch, "_execute_agent", side_effect=_fake_exec
    ), patch(
        "app.services.orchestrator_service.synthesis_engine.stream_synthesize",
        side_effect=_fake_synth,
    ):
        chunks = [
            c async for c in orch.stream_collaborative_response(
                prompt="build x",
                history=[],
                user_id="u1",
                event_callback=_on_event,
            )
        ]

    states = {(e["role"], e["state"]) for e in emitted if e.get("type") == "agent_status"}
    assert ("security", "working") in states
    assert ("security", "done") in states
    assert ("analyzer", "done") in states
    assert ("context", "done") in states
    assert ("coder", "waiting") in states
    assert ("coder", "working") in states
    assert ("coder", "done") in states
    assert ("auditor", "failed") in states
    assert ("synthesizer", "working") in states
    assert ("synthesizer", "done") in states
    analyzer_done = next(
        e for e in emitted if e.get("role") == "analyzer" and e.get("state") == "done"
    )
    assert "code" in analyzer_done.get("detail", "").lower()
    coder_done = next(
        e for e in emitted if e.get("role") == "coder" and e.get("state") == "done"
    )
    assert "0.1s" in coder_done.get("detail", "")
    merged = "".join(chunks)
    assert "auditor" in merged.lower()
    assert "Merged answer" in merged


@pytest.mark.asyncio
async def test_deep_mode_sends_heartbeat_ping_during_slow_role():
    import asyncio

    async def _slow_deep(*args, **kwargs):
        cb = kwargs.get("event_callback")
        if cb:
            await cb({"type": "agent_status", "role": "coder", "state": "working", "detail": "Working"})
        await asyncio.sleep(5.2)
        if cb:
            await cb({"type": "agent_status", "role": "coder", "state": "done", "detail": "Done"})
        yield "Slow merged reply"

    with patch(
        "app.services.orchestrator_service.orchestrator.stream_collaborative_response",
        side_effect=_slow_deep,
    ), patch(
        "app.services.llm_gateway.chat_service.save_message",
        new=AsyncMock(return_value="m_slow"),
    ):
        events = []
        async for ev in llm_gateway.stream_with_failover(
            provider="gemini",
            model_name="gemini-2.5-flash",
            prompt_text="deep slow task",
            history=[],
            current_user_id="u1",
            chat_id="c_slow",
            msg_type="generate",
            language="python",
            deep_mode=True,
            force_cloud=True,
        ):
            events.append(json.loads(ev.data))

    types = [e.get("type") for e in events]
    assert "ping" in types
    assert any(e.get("text") == "Slow merged reply" for e in events)
    assert events[-1].get("done") is True

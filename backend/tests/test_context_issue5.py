import pytest
from unittest.mock import AsyncMock

from app.config import get_settings
from app.models.requests import GenerateRequest
from app.routes import chat as chat_route
from app.services.context_manager import ContextManager
from app.services.local_inference_provider import LocalInferenceProvider
from app.services.orchestrator_service import AIOrchestrator
from app.services.plan_build_service import PlanBuildService
from app.services.synthesis_engine import SynthesisEngine


def test_official_model_context_limits_configured():
    s = get_settings()
    assert s.MODEL_CONTEXT_LIMITS["qwen2.5-coder-1.5b-instruct-q4_k_m.gguf"] == 2_048
    assert s.MODEL_CONTEXT_LIMITS["gemini-2.5-flash"] == 1_048_576
    assert s.MODEL_CONTEXT_LIMITS["openai/gpt-oss-120b"] == 131_072
    assert s.MODEL_CONTEXT_LIMITS["qwen/qwen3.8-27b"] == 131_072
    assert s.MODEL_CONTEXT_LIMITS["deepseek/deepseek-chat"] == 163_840
    assert s.MODEL_CONTEXT_LIMITS["mistralai/codestral-2508"] == 256_000
    assert s.MODEL_CONTEXT_LIMITS["openai/gpt-5-mini"] == 400_000
    assert s.MODEL_CONTEXT_LIMITS["anthropic/claude-sonnet-5.6"] == 1_000_000


def test_trim_history_reserves_output_and_drops_oldest_first():
    history = [
        {"role": "user", "content": "OLD_" + "a" * 900},
        {"role": "ai", "content": "MID_" + "b" * 900},
        {"role": "user", "content": "NEW_" + "c" * 300},
    ]
    # context_limit=1000, reserve_output=500 -> 500 tokens * 3 chars = 1500 chars budget
    kept = ContextManager.trim_history_for_model(
        history,
        prompt_text="Q" * 100,
        system_prompt="S" * 100,
        context_limit=1000,
        reserve_output_tokens=500,
        chars_per_token=3,
    )
    assert [m["content"][:4] for m in kept] == ["MID_", "NEW_"]


def test_local_trim_messages_reserves_max_tokens():
    lip = LocalInferenceProvider()
    messages = [
        {"role": "user", "content": "A" * 2000},
        {"role": "ai", "content": "B" * 2000},
        {"role": "user", "content": "C" * 200},
    ]
    trimmed = lip._trim_messages(messages, context_limit=2048, reserve_output_tokens=1024)
    # Only system + latest fits within (2048-1024)*3 = 3072 chars
    assert trimmed[0]["role"] == "system"
    assert trimmed[-1]["content"] == "C" * 200
    assert not any(m["content"].startswith("A") for m in trimmed)


@pytest.mark.asyncio
async def test_plan_mode_includes_history_in_prompt(monkeypatch):
    captured = {}

    async def fake_gen(prompt):
        captured["prompt"] = prompt
        return '{"title":"T","goal":"G","success_criteria":["ok"],"steps":[{"id":"step_1","title":"S1","description":"D","role":"coder","depends_on":[],"expected_files":["a.py"]}]}'

    monkeypatch.setattr("app.services.plan_build_service.generate_with_failover", fake_gen)
    svc = PlanBuildService()
    await svc.generate_structured_plan(
        goal="Add caching",
        history=[{"role": "user", "content": "UNIQUE_PRIOR_CONTEXT_XYZ"}],
        chat_id="c1",
    )
    assert "UNIQUE_PRIOR_CONTEXT_XYZ" in captured["prompt"]


def test_synthesis_judge_contents_includes_history_mapped_roles():
    engine = SynthesisEngine()
    contents = engine._judge_contents(
        "SYNTH_INPUT",
        history=[
            {"role": "user", "content": "prev q"},
            {"role": "ai", "content": "prev a"},
        ],
    )
    roles = [c["role"] for c in contents]
    texts = [c["parts"][0]["text"] for c in contents]
    assert "prev q" in texts and "prev a" in texts
    assert "ai" not in roles
    assert roles.count("model") >= 2


@pytest.mark.asyncio
async def test_emergency_fallback_maps_ai_role_to_model(monkeypatch):
    captured = {}

    async def fake_gen(contents):
        captured["contents"] = contents
        return "recovered answer"

    monkeypatch.setattr("app.services.orchestrator_service.gemini_mod.generate", fake_gen)
    orch = AIOrchestrator()
    ans = await orch._emergency_fallback(
        "next question",
        history=[{"role": "user", "content": "u1"}, {"role": "ai", "content": "a1"}],
    )
    assert ans == "recovered answer"
    assert [c["role"] for c in captured["contents"]] == ["user", "model", "user"]


@pytest.mark.asyncio
async def test_generate_endpoint_loads_history_and_counts_in_quota(monkeypatch):
    captured = {}

    async def fake_ensure(_uid, cid, _title):
        return cid or "c1"

    async def fake_ctx(_cid, max_messages=10):
        return [{"role": "user", "content": "PRIOR_TURN_MARKER_999"}, {"role": "ai", "content": "PRIOR_AI_888"}]

    async def fake_reserve(_uid, prompt_text, _max_tok, **_kw):
        captured["quota_prompt"] = prompt_text
        from types import SimpleNamespace
        return SimpleNamespace(capped_max_tokens=512, settled=True), None

    async def fake_settle(_res, *, prompt_text, output_text, **_kw):
        captured["settle_prompt"] = prompt_text

    async def fake_gen(contents, **_kw):
        captured["contents"] = contents
        return "reply"

    async def fake_apply(p, _u, _c=None):
        return p, 0.7, 512

    monkeypatch.setattr(chat_route.chat_service, "ensure_chat", fake_ensure)
    monkeypatch.setattr(chat_route.chat_service, "get_chat_context", fake_ctx)
    monkeypatch.setattr(chat_route.chat_service, "save_message", AsyncMock(return_value="m1"))
    monkeypatch.setattr(chat_route, "_reserve_quota_or_429", fake_reserve)
    monkeypatch.setattr(chat_route, "_settle_quota", fake_settle)
    monkeypatch.setattr(chat_route, "_apply_user_settings", fake_apply)
    monkeypatch.setattr(chat_route.gemini_service, "generate", fake_gen)

    req = GenerateRequest(user_id="u1", chat_id="c1", prompt="follow up", language="python")
    resp = await chat_route.generate_code(req, current_user_id="u1")
    assert resp.content == "reply"
    assert len(captured["contents"]) == 3
    assert captured["contents"][1]["role"] == "model"
    assert "PRIOR_TURN_MARKER_999" in captured["quota_prompt"]
    assert "PRIOR_AI_888" in captured["settle_prompt"]

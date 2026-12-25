import asyncio
import json
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
from types import SimpleNamespace

import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient

from app.services import llm_gateway
from app.services.provider_limits import (
    AgentQuotaStore,
    ProviderRateLimitError,
    ProviderRequestError,
    build_agent_status,
    clear_unavailable_models,
    is_model_unavailable,
    parse_duration_seconds,
    sanitize_error_text,
)


@pytest.fixture(autouse=True)
def _reset_unavailable():
    clear_unavailable_models()
    yield
    clear_unavailable_models()


def _fake_settings(**overrides):
    base = dict(
        GEMINI_API_KEY_1="AIzaFakeServerKey0001",
        GEMINI_API_KEY_2="",
        GROQ_API_KEY="gsk_FakeServerGroqKey9999",
        GROQ_API_KEY_2="gsk_FakeServerGroqKey8888",
        OPENROUTER_API_KEY="sk-or-FakeServerORKey7777",
        OPENROUTER_API_KEY_1="",
        OPENROUTER_API_KEY_2="sk-or-FakeServerORKey6666",
        GEMINI_MODEL="gemini-2.5-flash",
        GROQ_MODEL="qwen/qwen3.8-27b",
        GROQ_MODEL_2="openai/gpt-oss-120b",
        OPENROUTER_MODEL="",
        OPENROUTER_MODEL_2="google/gemma-4-31b-it:free",
        AGENT_WINDOW_TOKEN_LIMIT=100_000,
        AGENT_WINDOW_HOURS=5.0,
        AGENT_DEEP_MIN_TOKENS=8_000,
        AGENT_DEEP_TOKEN_MULTIPLIER=3.0,
        PLAN_CATALOG={
            "free": {"id": "free", "name": "Free", "monthly_price_inr": 0, "annual_price_inr": 0, "limit_multiplier": 1, "monthly_weighted_limit": 1_000_000, "allowed_model_tiers": ["free"], "models_label": "Free models", "models": ["gemini-2.5-flash", "qwen/qwen3.8-27b", "google/gemma-4-31b-it:free"]},
            "pro": {"id": "pro", "name": "Pro", "monthly_price_inr": 299, "annual_price_inr": 2990, "limit_multiplier": 1, "monthly_weighted_limit": 5_000_000, "allowed_model_tiers": ["free", "standard"], "models_label": "Free + Standard", "models": ["openai/gpt-oss-120b", "qwen/qwen3-coder-next", "deepseek/deepseek-chat", "mistralai/codestral-2508"]},
            "max": {"id": "max", "name": "Max", "monthly_price_inr": 999, "annual_price_inr": 9990, "limit_multiplier": 2, "monthly_weighted_limit": 18_000_000, "allowed_model_tiers": ["free", "standard", "top-tier"], "models_label": "Pro + Top-tier", "models": ["openai/gpt-5-mini", "google/gemini-3-flash-preview", "google/gemini-3.8-flash"]},
            "ultra": {"id": "ultra", "name": "Ultra", "monthly_price_inr": 2499, "annual_price_inr": 24990, "limit_multiplier": 20, "monthly_weighted_limit": 45_000_000, "allowed_model_tiers": ["free", "standard", "top-tier", "frontier"], "models_label": "Max + Frontier", "models": ["google/gemini-helium", "anthropic/claude-sonnet-5.6", "openai/gpt-6.3-astra"]},
        },
        MODEL_TIERS={
            "gemini-2.5-flash": "free",
            "qwen/qwen3.8-27b": "free",
            "google/gemma-4-31b-it:free": "free",
            "openai/gpt-oss-120b": "standard",
            "qwen/qwen3-coder-next": "standard",
            "deepseek/deepseek-chat": "standard",
            "mistralai/codestral-2508": "standard",
            "openai/gpt-5-mini": "top-tier",
            "google/gemini-3-flash-preview": "top-tier",
            "google/gemini-3.8-flash": "top-tier",
            "google/gemini-helium": "frontier",
            "anthropic/claude-sonnet-5.6": "frontier",
            "openai/gpt-6.3-astra": "frontier",
        },
        MODEL_PROVIDERS={
            "gemini-2.5-flash": "gemini",
            "qwen/qwen3.8-27b": "groq",
            "google/gemma-4-31b-it:free": "openrouter",
            "openai/gpt-oss-120b": "groq",
            "qwen/qwen3-coder-next": "openrouter",
            "deepseek/deepseek-chat": "openrouter",
            "mistralai/codestral-2508": "openrouter",
            "openai/gpt-5-mini": "openrouter",
            "google/gemini-3-flash-preview": "openrouter",
            "google/gemini-3.8-flash": "openrouter",
            "google/gemini-helium": "openrouter",
            "anthropic/claude-sonnet-5.6": "openrouter",
            "openai/gpt-6.3-astra": "openrouter",
        },
        MODEL_WEIGHTS={
            "gemini-2.5-flash": 1.0,
            "qwen/qwen3.8-27b": 1.0,
            "google/gemma-4-31b-it:free": 1.0,
            "openai/gpt-oss-120b": 1.0,
            "qwen/qwen3-coder-next": 1.5,
            "deepseek/deepseek-chat": 2.0,
            "mistralai/codestral-2508": 2.0,
            "openai/gpt-5-mini": 3.0,
            "google/gemini-3-flash-preview": 5.0,
            "google/gemini-3.8-flash": 6.5,
            "google/gemini-helium": 12.5,
            "anthropic/claude-sonnet-5.6": 16.5,
            "openai/gpt-6.3-astra": 66.0,
        },
        LOCAL_LLM_ENABLED=False,
        CACHE_ENABLED=False,
        LOCAL_ROUTER_TOKEN_THRESHOLD=1500,
        LOCAL_LLM_TTFT_TIMEOUT_S=3.0,
        LOCAL_LLM_MODEL="",
    )
    base.update(overrides)
    ns = SimpleNamespace(**base)
    ns.gemini_keys = [k for k in (ns.GEMINI_API_KEY_1, ns.GEMINI_API_KEY_2) if k]
    ns.groq_keys = list(dict.fromkeys(k for k in (ns.GROQ_API_KEY, ns.GROQ_API_KEY_2) if k))
    ns.openrouter_key_1 = (ns.OPENROUTER_API_KEY_1 or ns.OPENROUTER_API_KEY or "").strip()
    ns.openrouter_keys = list(dict.fromkeys(k for k in (ns.openrouter_key_1, ns.OPENROUTER_API_KEY_2) if k))
    return ns


def _parse_sse(events):
    return [json.loads(ev.data if isinstance(ev.data, str) else str(ev.data)) for ev in events]


def test_parse_duration_and_sanitize():
    assert parse_duration_seconds("2m59.56s") == pytest.approx(179.56)
    assert parse_duration_seconds("500ms") == pytest.approx(0.5)
    assert parse_duration_seconds("") is None
    out = sanitize_error_text("Bad key AIzaSyAbCdEfGhIjKlMnOpQrStUv and gsk_1234567890abcdef and sk-or-v1-1234567890")
    assert "AIzaSy" not in out and "gsk_1234" not in out and "sk-or-v1" not in out and "[REDACTED]" in out


def test_5h_window_atomic_reserve_deep_gate_and_release(tmp_path):
    t0 = datetime(2026, 12, 24, 10, 0, 0, tzinfo=timezone.utc).timestamp()
    store = AgentQuotaStore(db_path=str(tmp_path / "quota.db"))

    pre = store.get_snapshot("u1", tok_limit=10_000, window_hours=5.0, deep_min_tokens=2_000, now_ts=t0)
    assert pre["reset_at"] is None and pre["tokens_used"] == 0 and pre["deep_available"] is True

    r1, snap1, err1 = store.reserve(
        "u1", estimated_input_tokens=100, requested_max_tokens=400,
        tok_limit=10_000, window_hours=5.0, deep_min_tokens=2_000, now_ts=t0,
    )
    assert err1 is None and r1.opened_window is True
    assert snap1["reset_at"] == datetime.fromtimestamp(t0 + 5 * 3600, tz=timezone.utc).isoformat()
    rel = store.settle(r1, actual_tokens=0, used_model=False, tok_limit=10_000, window_hours=5.0, deep_min_tokens=2_000, now_ts=t0)
    assert rel["tokens_used"] == 0 and rel["reset_at"] is None

    def _try(_):
        return store.reserve(
            "u-race", estimated_input_tokens=100, requested_max_tokens=300,
            tok_limit=1_000, window_hours=5.0, deep_min_tokens=500, now_ts=t0,
        )[0]

    with ThreadPoolExecutor(max_workers=8) as ex:
        ok = [r for r in ex.map(_try, range(8)) if r is not None]
    assert sum(r.reserved_tokens for r in ok) == 1_000

    store.settle(ok[0], actual_tokens=900, used_model=True, tok_limit=1_000, window_hours=5.0, deep_min_tokens=500, now_ts=t0)
    for extra in ok[1:]:
        store.settle(extra, actual_tokens=0, used_model=False, tok_limit=1_000, window_hours=5.0, deep_min_tokens=500, now_ts=t0)

    r_deep, _, err_deep = store.reserve(
        "u-race", estimated_input_tokens=50, requested_max_tokens=200,
        tok_limit=1_000, window_hours=5.0, deep_min_tokens=500, is_deep=True, now_ts=t0 + 60,
    )
    assert r_deep is None and err_deep == "deep_insufficient_tokens"
    r_single, snap_single, err_single = store.reserve(
        "u-race", estimated_input_tokens=20, requested_max_tokens=200,
        tok_limit=1_000, window_hours=5.0, deep_min_tokens=500, is_deep=False, now_ts=t0 + 60,
    )
    assert err_single is None and r_single is not None
    assert snap_single["reset_at"] == datetime.fromtimestamp(t0 + 5 * 3600, tz=timezone.utc).isoformat()


def test_agent_status_route_lists_real_models_and_locks(monkeypatch, tmp_path):
    from app.routes import agent as agent_route
    from app.routes.deps import get_current_user_id

    settings = _fake_settings()
    store = AgentQuotaStore(db_path=str(tmp_path / "status.db"))
    monkeypatch.setattr(agent_route, "get_settings", lambda: settings)
    monkeypatch.setattr(agent_route, "agent_quota_store", store)

    async def _free_sub(_uid, settings=None):
        return {"user_id": _uid, "plan": "free", "plan_name": "Free", "status": "free", "history": []}

    monkeypatch.setattr(agent_route, "get_user_subscription", _free_sub)

    app = FastAPI()
    app.include_router(agent_route.router)
    app.dependency_overrides[get_current_user_id] = lambda: "u-1"
    res = TestClient(app).get("/api/agent/status")
    assert res.status_code == 200
    body = res.json()
    # Free user receives ONLY their allowed Free models (paid models hidden from picker).
    assert body["models"] == [
        "gemini-2.5-flash",
        "qwen/qwen3.8-27b",
        "google/gemma-4-31b-it:free",
    ]
    by_id = {m["id"]: m for m in body["model_options"]}
    assert set(by_id.keys()) == {
        "gemini-2.5-flash",
        "qwen/qwen3.8-27b",
        "google/gemma-4-31b-it:free",
    }
    assert all(m["locked"] is False for m in by_id.values())
    assert "openai/gpt-oss-120b" not in by_id
    assert "deepseek/deepseek-chat" not in by_id
    assert "openai/gpt-6.3-astra" not in by_id
    assert "display_name" in by_id["gemini-2.5-flash"]
    raw = json.dumps(body)
    assert "mistral-large-latest" not in raw
    assert "z-ai/glm-5.3:free" not in raw
    assert "nvidia/nemotron-3-ultra-550b-a55b:free" not in raw
    assert "AIzaFakeServerKey0001" not in raw
    assert "gsk_FakeServerGroqKey9999" not in raw
    assert "gsk_FakeServerGroqKey8888" not in raw
    assert "sk-or-FakeServerORKey7777" not in raw
    assert "sk-or-FakeServerORKey6666" not in raw


@pytest.mark.asyncio
async def test_locked_model_rejected_for_free_user(monkeypatch, tmp_path):
    settings = _fake_settings()
    store = AgentQuotaStore(db_path=str(tmp_path / "lock.db"))
    monkeypatch.setattr(llm_gateway, "get_settings", lambda: settings)
    monkeypatch.setattr(llm_gateway, "agent_quota_store", store)

    async def _free(_uid, settings=None):
        return {"user_id": _uid, "plan": "free", "plan_name": "Free", "status": "free", "history": []}

    monkeypatch.setattr(llm_gateway, "get_user_subscription", _free)

    import app.services.pg_settings as pg_mod

    async def _empty_cfg(uid, cid):
        return {}

    monkeypatch.setattr(pg_mod, "resolve_active_configuration", _empty_cfg)

    called = False

    async def _should_not_call(*args, **kwargs):
        nonlocal called
        called = True
        yield "nope"

    monkeypatch.setattr(llm_gateway.groq_service, "stream_generate", _should_not_call)

    res, _, _ = store.reserve(
        "u1", estimated_input_tokens=10, requested_max_tokens=100,
        tok_limit=100_000, window_hours=5.0, deep_min_tokens=8_000,
    )
    events = [
        ev async for ev in llm_gateway.stream_with_failover(
            provider="groq",
            model_name="openai/gpt-oss-120b",
            prompt_text="hi",
            history=[],
            current_user_id="u1",
            chat_id="c1",
            msg_type="generate",
            language="python",
            quota_reservation=res,
        )
    ]
    done = _parse_sse(events)[-1]
    assert not called
    assert done["locked"] is True and done["model_unavailable"] is True
    assert store.get_snapshot("u1", tok_limit=100_000)["tokens_used"] == 0


@pytest.mark.asyncio
async def test_429_retries_once_then_switches_and_notifies(monkeypatch, tmp_path):
    settings = _fake_settings()
    store = AgentQuotaStore(db_path=str(tmp_path / "rl.db"))
    monkeypatch.setattr(llm_gateway, "get_settings", lambda: settings)
    monkeypatch.setattr(llm_gateway, "agent_quota_store", store)

    async def _free(_uid, settings=None):
        return {"user_id": _uid, "plan": "free", "plan_name": "Free", "status": "free", "history": []}

    monkeypatch.setattr(llm_gateway, "get_user_subscription", _free)

    slept = []

    async def _fake_sleep(secs):
        slept.append(secs)

    monkeypatch.setattr(asyncio, "sleep", _fake_sleep)

    import app.services.pg_settings as pg_mod

    async def _empty_cfg(uid, cid):
        return {}

    monkeypatch.setattr(pg_mod, "resolve_active_configuration", _empty_cfg)

    groq_calls = 0

    async def _rl_groq(*args, **kwargs):
        nonlocal groq_calls
        groq_calls += 1
        if False:
            yield ""
        raise ProviderRateLimitError("groq", "429", retry_after_seconds=2.0)

    async def _ok_gemini(*args, **kwargs):
        yield "fallback answer"

    monkeypatch.setattr(llm_gateway.groq_service, "stream_generate", _rl_groq)
    monkeypatch.setattr(llm_gateway.gemini_service, "stream_generate", _ok_gemini)

    res, _, _ = store.reserve(
        "u1", estimated_input_tokens=10, requested_max_tokens=100,
        tok_limit=100_000, window_hours=5.0, deep_min_tokens=8_000,
    )
    events = [
        ev async for ev in llm_gateway.stream_with_failover(
            provider="groq",
            model_name="qwen/qwen3.8-27b",
            prompt_text="hi",
            history=[],
            current_user_id="u1",
            chat_id="c1",
            msg_type="generate",
            language="python",
            quota_reservation=res,
        )
    ]
    parsed = _parse_sse(events)
    assert groq_calls == 2  # initial + 1 retry
    assert slept == [2.0]
    assert any("switching to another unlocked model" in str(p.get("status", "")).lower() for p in parsed)
    assert any(p.get("text") == "fallback answer" for p in parsed)


@pytest.mark.asyncio
async def test_404_marks_unavailable_and_does_not_retry(monkeypatch, tmp_path):
    settings = _fake_settings()
    store = AgentQuotaStore(db_path=str(tmp_path / "nf.db"))
    monkeypatch.setattr(llm_gateway, "get_settings", lambda: settings)
    monkeypatch.setattr(llm_gateway, "agent_quota_store", store)

    async def _paid(_uid, settings=None):
        return {"user_id": _uid, "plan": "ultra", "plan_name": "Ultra", "status": "active", "history": []}

    monkeypatch.setattr(llm_gateway, "get_user_subscription", _paid)

    import app.services.pg_settings as pg_mod

    async def _empty_cfg(uid, cid):
        return {}

    monkeypatch.setattr(pg_mod, "resolve_active_configuration", _empty_cfg)

    calls = 0

    async def _nf_or(*args, **kwargs):
        nonlocal calls
        calls += 1
        if False:
            yield ""
        raise ProviderRequestError("openrouter", "Not found", status_code=404)

    monkeypatch.setattr(llm_gateway.openrouter_service, "stream_generate", _nf_or)

    res, _, _ = store.reserve(
        "u1", estimated_input_tokens=10, requested_max_tokens=100,
        tok_limit=100_000, window_hours=5.0, deep_min_tokens=8_000,
    )
    events = [
        ev async for ev in llm_gateway.stream_with_failover(
            provider="openrouter",
            model_name="google/gemma-4-31b-it:free",
            prompt_text="hi",
            history=[],
            current_user_id="u1",
            chat_id="c1",
            msg_type="generate",
            language="python",
            quota_reservation=res,
        )
    ]
    done = _parse_sse(events)[-1]
    assert calls == 1
    assert done["model_unavailable"] is True
    assert is_model_unavailable("google/gemma-4-31b-it:free")


@pytest.mark.asyncio
async def test_explicit_model_unavailable_does_not_switch_silently(monkeypatch, tmp_path):
    settings = _fake_settings()
    store = AgentQuotaStore(db_path=str(tmp_path / "gw.db"))
    monkeypatch.setattr(llm_gateway, "get_settings", lambda: settings)
    monkeypatch.setattr(llm_gateway, "agent_quota_store", store)

    async def _free(_uid, settings=None):
        return {"user_id": _uid, "plan": "free", "plan_name": "Free", "status": "free", "history": []}

    monkeypatch.setattr(llm_gateway, "get_user_subscription", _free)

    import app.services.pg_settings as pg_mod

    async def _empty_cfg(uid, cid):
        return {}

    monkeypatch.setattr(pg_mod, "resolve_active_configuration", _empty_cfg)

    groq_called = False

    async def _fail_gemini(*args, **kwargs):
        if False:
            yield ""
        raise RuntimeError("Gemini down")

    async def _fake_groq(*args, **kwargs):
        nonlocal groq_called
        groq_called = True
        yield "Should not run"

    monkeypatch.setattr(llm_gateway.gemini_service, "stream_generate", _fail_gemini)
    monkeypatch.setattr(llm_gateway.groq_service, "stream_generate", _fake_groq)

    reservation, _, _ = store.reserve(
        "u1", estimated_input_tokens=10, requested_max_tokens=100,
        tok_limit=100_000, window_hours=5.0, deep_min_tokens=8_000,
    )
    events = [
        ev async for ev in llm_gateway.stream_with_failover(
            provider="gemini",
            model_name="gemini-2.5-flash",
            prompt_text="hi",
            history=[],
            current_user_id="u1",
            chat_id="c1",
            msg_type="generate",
            language="python",
            quota_reservation=reservation,
        )
    ]
    done = _parse_sse(events)[-1]
    assert not groq_called
    assert done["model_unavailable"] is True
    assert "gemini-2.5-flash" in done["error"]
    assert store.get_snapshot("u1", tok_limit=100_000)["tokens_used"] == 0


def test_build_agent_status_shape(tmp_path):
    from app.services.provider_limits import get_unlocked_model_options

    s = _fake_settings()
    store = AgentQuotaStore(db_path=str(tmp_path / "shape.db"))
    snap = build_agent_status("u2", s, quota_store=store, plan="ultra")
    assert snap["status"] == "available"
    assert snap["deep_available"] is True
    assert len(snap["model_options"]) == 13
    assert all(not m["locked"] for m in snap["model_options"])

    # Frontier models are excluded when include_frontier=False (auto-fallbacks / Deep)
    auto_ids = {m["id"] for m in get_unlocked_model_options(s, plan="ultra", include_frontier=False)}
    assert "google/gemini-helium" not in auto_ids
    assert "anthropic/claude-sonnet-5.6" not in auto_ids
    assert "openai/gpt-6.3-astra" not in auto_ids
    assert "openai/gpt-5-mini" in auto_ids


def test_monthly_weighted_cap_enforcement(tmp_path):
    t0 = datetime(2026, 12, 24, 10, 0, 0, tzinfo=timezone.utc).timestamp()
    store = AgentQuotaStore(db_path=str(tmp_path / "monthly.db"))

    # Reserve and settle 1,000 weighted tokens under a 1,000 monthly cap
    r1, _, err1 = store.reserve(
        "u-mo",
        estimated_input_tokens=200,
        requested_max_tokens=300,
        tok_limit=10_000,
        monthly_limit=1_000,
        now_ts=t0,
    )
    assert err1 is None and r1 is not None
    snap = store.settle(r1, actual_tokens=1_000, used_model=True, tok_limit=10_000, monthly_limit=1_000, now_ts=t0)
    assert snap["monthly_tokens_used"] == 1_000
    assert snap["monthly_limit_reached"] is True
    assert snap["limit_reached"] is True

    # Even after the 5h window expires (t0 + 6h), same UTC month stays blocked
    r2, snap2, err2 = store.reserve(
        "u-mo",
        estimated_input_tokens=10,
        requested_max_tokens=10,
        tok_limit=10_000,
        monthly_limit=1_000,
        now_ts=t0 + 6 * 3600,
    )
    assert r2 is None and err2 == "monthly_limit_reached"
    assert snap2["limit_reached"] is True
    assert snap2["reset_at"] == "2027-01-01T00:00:00+00:00"

    # Next UTC month resets monthly usage
    t_next_month = datetime(2027, 1, 1, 0, 1, 0, tzinfo=timezone.utc).timestamp()
    r3, snap3, err3 = store.reserve(
        "u-mo",
        estimated_input_tokens=10,
        requested_max_tokens=10,
        tok_limit=10_000,
        monthly_limit=1_000,
        now_ts=t_next_month,
    )
    assert r3 is not None and err3 is None and snap3["monthly_tokens_used"] == 20


def test_weighted_reservation_and_prefix_weight_match(tmp_path):
    from app.services.subscriptions import get_model_weight

    s = _fake_settings()
    assert get_model_weight("openai/gpt-6.3-astra-20261201", s) == 66.0
    assert get_model_weight("anthropic/claude-sonnet-5.6-latest", s) == 16.5

    t0 = datetime(2026, 12, 24, 10, 0, 0, tzinfo=timezone.utc).timestamp()
    store = AgentQuotaStore(db_path=str(tmp_path / "weighted.db"))
    res, snap, err = store.reserve(
        "u-w",
        estimated_input_tokens=100,
        requested_max_tokens=100,
        tok_limit=50_000,
        weight=66.0,
        now_ts=t0,
    )
    assert err is None and res is not None
    assert res.reserved_tokens == 13_200  # (100 + 100) * 66
    assert snap["tokens_used"] == 13_200
    # Remaining 36,800 cannot cover even a single 100-token reservation at 66x without capping output.
    res2, _, err2 = store.reserve(
        "u-w",
        estimated_input_tokens=10,
        requested_max_tokens=1_000,
        tok_limit=50_000,
        weight=66.0,
        now_ts=t0,
    )
    assert err2 is None and res2 is not None
    assert res2.reserved_tokens <= 36_800
    assert res2.capped_max_tokens == 36_800 // 66 - 10

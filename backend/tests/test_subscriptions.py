from datetime import datetime, timedelta, timezone

import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient

from app.config import Settings
from app.services.provider_limits import AgentQuotaStore, build_agent_status
from app.services.subscriptions import (
    add_billing_period,
    build_plans_payload,
    cancel_user_subscription,
    get_plan_token_limit,
    get_user_subscription,
    is_model_allowed_for_plan,
    set_user_subscription,
)


class _FakeCursor:
    def __init__(self, rows):
        self._rows = list(rows)

    def sort(self, key, direction):
        self._rows.sort(key=lambda r: r.get(key) or datetime.min.replace(tzinfo=timezone.utc), reverse=direction < 0)
        return self

    def limit(self, n):
        self._rows = self._rows[:n]
        return self

    async def to_list(self, n):
        return self._rows[:n]


class _FakeCollection:
    def __init__(self):
        self.docs: list[dict] = []

    async def find_one(self, query, projection=None):
        for d in self.docs:
            if all(d.get(k) == v for k, v in query.items()):
                return dict(d)
        return None

    def find(self, query):
        return _FakeCursor([dict(d) for d in self.docs if all(d.get(k) == v for k, v in query.items())])

    async def insert_one(self, doc):
        self.docs.append(dict(doc))

    async def update_one(self, query, update, upsert=False):
        for i, d in enumerate(self.docs):
            if all(d.get(k) == v for k, v in query.items()):
                updated = dict(d)
                updated.update(update.get("$set", {}))
                self.docs[i] = updated
                return
        if upsert:
            doc = dict(query)
            doc.update(update.get("$set", {}))
            self.docs.append(doc)


class _FakeDB:
    def __init__(self):
        self.subscriptions = _FakeCollection()
        self.subscription_history = _FakeCollection()
        self.users = _FakeCollection()


def _settings():
    return Settings(
        GEMINI_API_KEY_1="AIzaFake0001",
        GROQ_API_KEY="gsk_Fake0001",
        GROQ_API_KEY_2="gsk_Fake0002",
        OPENROUTER_API_KEY_1="sk-or-Fake0001",
        OPENROUTER_API_KEY_2="sk-or-Fake0002",
    )


def test_calendar_month_and_leap_year_expiry():
    # Month-end clamping (non-leap year 2027)
    assert add_billing_period(datetime(2027, 1, 31, 12, 0, tzinfo=timezone.utc), "monthly") == datetime(2027, 2, 28, 12, 0, tzinfo=timezone.utc)
    # Month-end clamping (leap year 2028)
    assert add_billing_period(datetime(2028, 1, 31, 12, 0, tzinfo=timezone.utc), "monthly") == datetime(2028, 2, 29, 12, 0, tzinfo=timezone.utc)
    # 31 -> 30 clamp
    assert add_billing_period(datetime(2027, 3, 31, 8, 30, tzinfo=timezone.utc), "monthly") == datetime(2027, 4, 30, 8, 30, tzinfo=timezone.utc)
    # Dec -> Jan rollover
    assert add_billing_period(datetime(2027, 12, 15, 0, 0, tzinfo=timezone.utc), "monthly") == datetime(2028, 1, 15, 0, 0, tzinfo=timezone.utc)
    # Leap-day annual expiry
    assert add_billing_period(datetime(2028, 2, 29, 9, 15, tzinfo=timezone.utc), "annual") == datetime(2029, 2, 28, 9, 15, tzinfo=timezone.utc)


def test_plan_catalog_prices_and_multipliers():
    s = _settings()
    payload = build_plans_payload(s)
    by_id = {p["id"]: p for p in payload["plans"]}
    assert by_id["pro"]["monthly_price_inr"] == 299 and by_id["pro"]["annual_price_inr"] == 2990 and by_id["pro"]["limit_multiplier"] == 1
    assert by_id["max"]["monthly_price_inr"] == 999 and by_id["max"]["annual_price_inr"] == 9990 and by_id["max"]["limit_multiplier"] == 2
    assert by_id["ultra"]["monthly_price_inr"] == 2499 and by_id["ultra"]["annual_price_inr"] == 24990 and by_id["ultra"]["limit_multiplier"] == 20
    assert by_id["free"]["monthly_weighted_limit"] == 1_000_000
    assert by_id["pro"]["monthly_weighted_limit"] == 5_000_000
    assert by_id["max"]["monthly_weighted_limit"] == 18_000_000
    assert by_id["ultra"]["monthly_weighted_limit"] == 45_000_000
    assert by_id["ultra"]["models"] == [
        "google/gemini-helium",
        "anthropic/claude-sonnet-5.6",
        "openai/gpt-6.3-astra",
    ]
    assert payload["model_weights"]["openai/gpt-6.3-astra"] == 66.0
    assert get_plan_token_limit("free", s) == 100_000
    assert get_plan_token_limit("pro", s) == 100_000
    assert get_plan_token_limit("max", s) == 200_000
    assert get_plan_token_limit("ultra", s) == 2_000_000


def test_model_tier_access_matrix():
    s = _settings()
    assert is_model_allowed_for_plan("gemini-2.5-flash", "free", s) is True
    assert is_model_allowed_for_plan("google/gemma-4-31b-it:free", "free", s) is True
    assert is_model_allowed_for_plan("openai/gpt-oss-120b", "free", s) is False
    assert is_model_allowed_for_plan("openai/gpt-oss-120b", "pro", s) is True
    assert is_model_allowed_for_plan("mistralai/codestral-2508", "pro", s) is True
    assert is_model_allowed_for_plan("openai/gpt-5-mini", "pro", s) is False
    assert is_model_allowed_for_plan("openai/gpt-5-mini", "max", s) is True
    assert is_model_allowed_for_plan("google/gemini-3.8-flash", "max", s) is True
    assert is_model_allowed_for_plan("google/gemini-helium", "max", s) is False
    assert is_model_allowed_for_plan("google/gemini-helium", "ultra", s) is True
    assert is_model_allowed_for_plan("anthropic/claude-sonnet-5.6", "ultra", s) is True
    assert is_model_allowed_for_plan("openai/gpt-6.3-astra", "ultra", s) is True


@pytest.mark.asyncio
async def test_subscription_lifecycle_auto_expiry_and_history():
    s = _settings()
    db = _FakeDB()
    t0 = datetime(2028, 1, 31, 10, 0, tzinfo=timezone.utc)

    # Activate Pro monthly -> expires Feb 29, 2028 (leap year)
    pro = await set_user_subscription("u1", "pro", "monthly", db=db, now=t0, actor_id="admin", settings=s)
    assert pro["plan"] == "pro" and pro["status"] == "active"
    assert pro["expires_at"] == "2028-02-29T10:00:00+00:00"

    # Upgrade to Max annual -> Pro archived as 'replaced'
    t1 = datetime(2028, 2, 10, 10, 0, tzinfo=timezone.utc)
    mx = await set_user_subscription("u1", "max", "annual", db=db, now=t1, actor_id="admin", settings=s)
    assert mx["plan"] == "max" and mx["token_limit"] == 200_000
    assert len(mx["history"]) == 1 and mx["history"][0]["plan"] == "pro" and mx["history"][0]["status"] == "replaced"

    # Auto-expire after Feb 10, 2029 -> returns to Free & archives Max as 'expired'
    t_after = datetime(2029, 2, 10, 10, 0, tzinfo=timezone.utc)
    expired = await get_user_subscription("u1", db=db, now=t_after, settings=s)
    assert expired["plan"] == "free" and expired["status"] == "expired"
    assert expired["history"][0]["plan"] == "max" and expired["history"][0]["status"] == "expired"

    # Cancel Ultra immediately -> returns to Free & archives as 'cancelled'
    t_cancel = t_after + timedelta(minutes=1)
    await set_user_subscription("u1", "ultra", "monthly", db=db, now=t_after, actor_id="admin", settings=s)
    cancelled = await cancel_user_subscription("u1", db=db, now=t_cancel, actor_id="admin", settings=s)
    assert cancelled["plan"] == "free" and cancelled["status"] == "cancelled"
    assert cancelled["history"][0]["plan"] == "ultra" and cancelled["history"][0]["status"] == "cancelled"


def test_plan_change_preserves_counted_window_usage(tmp_path):
    s = _settings()
    store = AgentQuotaStore(db_path=str(tmp_path / "quota.db"))
    t0 = datetime(2026, 12, 24, 10, 0, tzinfo=timezone.utc).timestamp()

    # On Ultra (2M limit), spend 120k tokens.
    res, _, err = store.reserve(
        "u1", estimated_input_tokens=119_000, requested_max_tokens=1_000,
        tok_limit=get_plan_token_limit("ultra", s), window_hours=5.0, deep_min_tokens=8_000, now_ts=t0,
    )
    assert err is None
    store.settle(
        res, actual_tokens=120_000, used_model=True,
        tok_limit=get_plan_token_limit("ultra", s), window_hours=5.0, deep_min_tokens=8_000, now_ts=t0,
    )
    ultra_snap = build_agent_status("u1", s, quota_store=store, now_ts=t0, plan="ultra")
    assert ultra_snap["window_limit"]["tokens_used"] == 120_000
    assert ultra_snap["window_limit"]["limit_reached"] is False

    # Downgrade to Free (100k limit) -> counted usage stays 120k, limit reached!
    free_snap = build_agent_status("u1", s, quota_store=store, now_ts=t0 + 60, plan="free")
    assert free_snap["window_limit"]["tokens_used"] == 120_000
    assert free_snap["window_limit"]["tokens_limit"] == 100_000
    assert free_snap["window_limit"]["monthly_tokens_used"] == 120_000
    assert free_snap["window_limit"]["limit_reached"] is True


def test_admin_only_subscription_routes(monkeypatch):
    from fastapi import HTTPException
    from app.routes import agent as agent_route
    from app.routes.deps import get_current_user_id, require_admin

    s = _settings()
    db = _FakeDB()
    monkeypatch.setattr(agent_route, "get_settings", lambda: s)

    async def _get_sub(uid, settings=None):
        return await get_user_subscription(uid, db=db, settings=s)

    async def _set_sub(uid, plan, period="monthly", actor_id="", settings=None):
        return await set_user_subscription(uid, plan, period, db=db, actor_id=actor_id, settings=s)

    async def _cancel_sub(uid, actor_id="", settings=None):
        return await cancel_user_subscription(uid, db=db, actor_id=actor_id, settings=s)

    monkeypatch.setattr(agent_route, "get_user_subscription", _get_sub)
    monkeypatch.setattr(agent_route, "set_user_subscription", _set_sub)
    monkeypatch.setattr(agent_route, "cancel_user_subscription", _cancel_sub)

    app = FastAPI()
    app.include_router(agent_route.plans_router)
    app.dependency_overrides[get_current_user_id] = lambda: "user-1"

    # Non-admin blocked with 403
    async def _deny_admin():
        raise HTTPException(status_code=403, detail="Admin access required.")

    app.dependency_overrides[require_admin] = _deny_admin
    client = TestClient(app)
    assert client.get("/api/plans").status_code == 200
    assert client.get("/api/subscription").json()["plan"] == "free"
    assert client.post("/api/admin/subscriptions/user-1", json={"plan": "pro", "billing_period": "monthly"}).status_code == 403
    assert client.post("/api/admin/subscriptions/user-1/cancel").status_code == 403

    # Admin succeeds
    app.dependency_overrides[require_admin] = lambda: "admin-1"
    up = client.post("/api/admin/subscriptions/user-1", json={"plan": "ultra", "billing_period": "annual"})
    assert up.status_code == 200 and up.json()["plan"] == "ultra" and up.json()["token_limit"] == 2_000_000
    canc = client.post("/api/admin/subscriptions/user-1/cancel")
    assert canc.status_code == 200 and canc.json()["plan"] == "free" and canc.json()["status"] == "cancelled"

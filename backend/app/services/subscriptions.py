"""Subscription plan catalog, tier access checks, and UTC billing-period logic."""

from __future__ import annotations

import calendar
from datetime import datetime, timezone
from typing import Any, Optional

from app.config import get_settings

PLAN_IDS = ("free", "pro", "max", "ultra")
MODEL_TIER_ORDER = ("free", "standard", "top-tier", "frontier")
MIN_PLAN_FOR_TIER = {
    "free": "free",
    "standard": "pro",
    "top-tier": "max",
    "frontier": "ultra",
}


def _utc_now(now: Optional[datetime] = None) -> datetime:
    if now is None:
        return datetime.now(timezone.utc)
    return now.replace(tzinfo=timezone.utc) if now.tzinfo is None else now.astimezone(timezone.utc)


def _to_iso_utc(dt: Optional[datetime]) -> Optional[str]:
    if dt is None:
        return None
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=timezone.utc)
    return dt.astimezone(timezone.utc).isoformat()


def add_billing_period(start: datetime, billing_period: str) -> datetime:
    """Add 1 calendar month or year in UTC, clamping to the target month's last day."""
    start_utc = _utc_now(start)
    if billing_period == "monthly":
        year = start_utc.year + (1 if start_utc.month == 12 else 0)
        month = 1 if start_utc.month == 12 else start_utc.month + 1
    elif billing_period == "annual":
        year = start_utc.year + 1
        month = start_utc.month
    else:
        raise ValueError(f"Unsupported billing_period: {billing_period}")
    day = min(start_utc.day, calendar.monthrange(year, month)[1])
    return start_utc.replace(year=year, month=month, day=day)


def get_plan_config(plan_id: Optional[str], settings: Any = None) -> dict[str, Any]:
    s = settings or get_settings()
    catalog = getattr(s, "PLAN_CATALOG", {}) or {}
    key = str(plan_id or "free").strip().lower()
    if key in catalog:
        return catalog[key]
    return catalog.get("free", {
        "id": "free",
        "name": "Free",
        "monthly_price_inr": 0,
        "annual_price_inr": 0,
        "limit_multiplier": 1,
        "allowed_model_tiers": ["free"],
        "models_label": "Free",
    })


def get_plan_token_limit(plan_id: Optional[str], settings: Any = None) -> int:
    s = settings or get_settings()
    plan_cfg = get_plan_config(plan_id, s)
    base = max(0, int(getattr(s, "AGENT_WINDOW_TOKEN_LIMIT", 100_000)))
    mult = max(1, int(plan_cfg.get("limit_multiplier", 1)))
    return base * mult


def get_plan_monthly_limit(plan_id: Optional[str], settings: Any = None) -> int:
    s = settings or get_settings()
    plan_cfg = get_plan_config(plan_id, s)
    return max(0, int(plan_cfg.get("monthly_weighted_limit", 1_000_000)))


def get_model_weight(model_id: Optional[str], settings: Any = None) -> float:
    s = settings or get_settings()
    weights = getattr(s, "MODEL_WEIGHTS", {}) or {}
    mid = (model_id or "").strip()
    raw = weights.get(mid)
    if raw is None and mid:
        # Match provider-returned dated/suffixed IDs (e.g. openai/gpt-6.3-astra-2026...)
        matches = [k for k in weights if mid.startswith(k)]
        if matches:
            raw = weights[max(matches, key=len)]
    try:
        return max(1.0, float(raw if raw is not None else 1.0))
    except (TypeError, ValueError):
        return 1.0


def get_model_display_name(model_id: Optional[str], settings: Any = None) -> str:
    s = settings or get_settings()
    names = getattr(s, "MODEL_DISPLAY_NAMES", {}) or {}
    mid = (model_id or "").strip()
    return str(names.get(mid) or mid)


def get_model_tier(model_id: str, settings: Any = None) -> str:
    s = settings or get_settings()
    tiers = getattr(s, "MODEL_TIERS", {}) or {}
    tier = str(tiers.get(model_id, "frontier")).strip().lower()
    return tier if tier in MODEL_TIER_ORDER else "frontier"


def is_model_allowed_for_plan(model_id: str, plan_id: Optional[str], settings: Any = None) -> bool:
    s = settings or get_settings()
    if not model_id:
        return False
    allowed = set(get_plan_config(plan_id, s).get("allowed_model_tiers") or ["free"])
    return get_model_tier(model_id, s) in allowed


def required_plan_for_model(model_id: str, settings: Any = None) -> str:
    return MIN_PLAN_FOR_TIER.get(get_model_tier(model_id, settings), "ultra")


def build_plans_payload(settings: Any = None) -> dict[str, Any]:
    s = settings or get_settings()
    base_limit = int(getattr(s, "AGENT_WINDOW_TOKEN_LIMIT", 100_000))
    plans = []
    for pid in PLAN_IDS:
        cfg = get_plan_config(pid, s)
        mult = int(cfg.get("limit_multiplier", 1))
        plans.append({
            **cfg,
            "token_limit": base_limit * mult,
            "limit_label": "Same as Free plan" if mult == 1 else f"{mult}x Free plan",
        })
    return {
        "currency": "INR",
        "base_token_limit": base_limit,
        "window_hours": float(getattr(s, "AGENT_WINDOW_HOURS", 5.0)),
        "plans": plans,
        "model_tiers": dict(getattr(s, "MODEL_TIERS", {}) or {}),
        "model_weights": dict(getattr(s, "MODEL_WEIGHTS", {}) or {}),
        "model_display_names": dict(getattr(s, "MODEL_DISPLAY_NAMES", {}) or {}),
    }


def _free_payload(user_id: str, settings: Any, *, history: list[dict[str, Any]], status: str = "free") -> dict[str, Any]:
    return {
        "user_id": user_id,
        "plan": "free",
        "plan_name": get_plan_config("free", settings)["name"],
        "billing_period": None,
        "started_at": None,
        "expires_at": None,
        "status": status,
        "limit_multiplier": 1,
        "token_limit": get_plan_token_limit("free", settings),
        "history": history,
    }


def _serialize_history_item(doc: dict[str, Any]) -> dict[str, Any]:
    return {
        "plan": doc.get("plan", "free"),
        "billing_period": doc.get("billing_period"),
        "started_at": _to_iso_utc(doc.get("started_at")),
        "expires_at": _to_iso_utc(doc.get("expires_at")),
        "ended_at": _to_iso_utc(doc.get("ended_at")),
        "status": doc.get("status", "ended"),
    }


async def _load_history(db: Any, user_id: str) -> list[dict[str, Any]]:
    try:
        col = db.subscription_history
        cursor = col.find({"user_id": user_id}).sort("ended_at", -1).limit(25)
        rows = await cursor.to_list(25)
        return [_serialize_history_item(r) for r in rows]
    except Exception:
        return []


def _get_db(db: Any = None) -> Any:
    if db is not None:
        return db
    from app.database import get_database
    return get_database()


async def get_user_subscription(
    user_id: str,
    *,
    db: Any = None,
    now: Optional[datetime] = None,
    settings: Any = None,
) -> dict[str, Any]:
    """Load user's effective subscription in UTC, auto-expiring past-due plans back to free."""
    s = settings or get_settings()
    ts = _utc_now(now)
    if not user_id or user_id == "anonymous":
        return _free_payload(user_id or "", s, history=[])
    try:
        target_db = _get_db(db)
        doc = await target_db.subscriptions.find_one({"_id": user_id})
    except Exception:
        return _free_payload(user_id, s, history=[])

    if not doc:
        return _free_payload(user_id, s, history=await _load_history(target_db, user_id))

    plan = str(doc.get("plan") or "free").lower()
    status = str(doc.get("status") or "free").lower()
    started_at = doc.get("started_at")
    expires_at = doc.get("expires_at")
    if isinstance(started_at, datetime) and started_at.tzinfo is None:
        started_at = started_at.replace(tzinfo=timezone.utc)
    if isinstance(expires_at, datetime) and expires_at.tzinfo is None:
        expires_at = expires_at.replace(tzinfo=timezone.utc)

    # Auto-expire active paid plans to free once expires_at <= now.
    if plan != "free" and status == "active" and isinstance(expires_at, datetime) and ts >= expires_at:
        await target_db.subscription_history.insert_one({
            "user_id": user_id,
            "plan": plan,
            "billing_period": doc.get("billing_period"),
            "started_at": started_at,
            "expires_at": expires_at,
            "ended_at": ts,
            "status": "expired",
        })
        await target_db.subscriptions.update_one(
            {"_id": user_id},
            {
                "$set": {
                    "plan": "free",
                    "billing_period": None,
                    "started_at": None,
                    "expires_at": None,
                    "status": "expired",
                    "updated_at": ts,
                }
            },
        )
        return _free_payload(user_id, s, history=await _load_history(target_db, user_id), status="expired")

    if plan == "free" or status != "active":
        return _free_payload(user_id, s, history=await _load_history(target_db, user_id), status=status)

    cfg = get_plan_config(plan, s)
    return {
        "user_id": user_id,
        "plan": cfg["id"],
        "plan_name": cfg["name"],
        "billing_period": doc.get("billing_period"),
        "started_at": _to_iso_utc(started_at),
        "expires_at": _to_iso_utc(expires_at),
        "status": "active",
        "limit_multiplier": int(cfg.get("limit_multiplier", 1)),
        "token_limit": get_plan_token_limit(cfg["id"], s),
        "history": await _load_history(target_db, user_id),
    }


async def set_user_subscription(
    user_id: str,
    plan: str,
    billing_period: Optional[str] = "monthly",
    *,
    db: Any = None,
    now: Optional[datetime] = None,
    actor_id: str = "",
    settings: Any = None,
) -> dict[str, Any]:
    """Admin-only: activate or change a user's plan without resetting counted usage."""
    s = settings or get_settings()
    ts = _utc_now(now)
    plan_key = str(plan or "").strip().lower()
    if plan_key not in PLAN_IDS:
        raise ValueError(f"Unknown plan: {plan}")

    target_db = _get_db(db)
    existing = await target_db.subscriptions.find_one({"_id": user_id})
    if existing and existing.get("plan") not in (None, "free") and existing.get("status") == "active":
        await target_db.subscription_history.insert_one({
            "user_id": user_id,
            "plan": existing.get("plan"),
            "billing_period": existing.get("billing_period"),
            "started_at": existing.get("started_at"),
            "expires_at": existing.get("expires_at"),
            "ended_at": ts,
            "status": "replaced",
            "changed_by": actor_id,
        })

    if plan_key == "free":
        await target_db.subscriptions.update_one(
            {"_id": user_id},
            {
                "$set": {
                    "plan": "free",
                    "billing_period": None,
                    "started_at": None,
                    "expires_at": None,
                    "status": "free",
                    "updated_at": ts,
                    "updated_by": actor_id,
                }
            },
            upsert=True,
        )
        return await get_user_subscription(user_id, db=target_db, now=ts, settings=s)

    if billing_period not in ("monthly", "annual"):
        raise ValueError("billing_period must be 'monthly' or 'annual' for paid plans")

    expires_at = add_billing_period(ts, billing_period)
    await target_db.subscriptions.update_one(
        {"_id": user_id},
        {
            "$set": {
                "plan": plan_key,
                "billing_period": billing_period,
                "started_at": ts,
                "expires_at": expires_at,
                "status": "active",
                "updated_at": ts,
                "updated_by": actor_id,
            }
        },
        upsert=True,
    )
    return await get_user_subscription(user_id, db=target_db, now=ts, settings=s)


async def cancel_user_subscription(
    user_id: str,
    *,
    db: Any = None,
    now: Optional[datetime] = None,
    actor_id: str = "",
    settings: Any = None,
) -> dict[str, Any]:
    """Admin-only: cancel a user's active paid plan and return them to free."""
    s = settings or get_settings()
    ts = _utc_now(now)
    target_db = _get_db(db)
    existing = await target_db.subscriptions.find_one({"_id": user_id})
    if existing and existing.get("plan") not in (None, "free") and existing.get("status") == "active":
        await target_db.subscription_history.insert_one({
            "user_id": user_id,
            "plan": existing.get("plan"),
            "billing_period": existing.get("billing_period"),
            "started_at": existing.get("started_at"),
            "expires_at": existing.get("expires_at"),
            "ended_at": ts,
            "status": "cancelled",
            "changed_by": actor_id,
        })
    await target_db.subscriptions.update_one(
        {"_id": user_id},
        {
            "$set": {
                "plan": "free",
                "billing_period": None,
                "started_at": None,
                "expires_at": None,
                "status": "cancelled",
                "updated_at": ts,
                "updated_by": actor_id,
            }
        },
        upsert=True,
    )
    return await get_user_subscription(user_id, db=target_db, now=ts, settings=s)

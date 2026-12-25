"""Jinnling Agent status, plans catalog, user subscription, and admin-only management routes."""

from typing import Literal, Optional

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel

from app.config import get_settings
from app.routes.deps import get_current_user_id, require_admin
from app.services.provider_limits import agent_quota_store, build_agent_status
from app.services.subscriptions import (
    build_plans_payload,
    cancel_user_subscription,
    get_user_subscription,
    set_user_subscription,
)

router = APIRouter(prefix="/api/agent", tags=["agent"])
plans_router = APIRouter(tags=["plans"])


class AdminSetSubscriptionRequest(BaseModel):
    plan: Literal["free", "pro", "max", "ultra"]
    billing_period: Optional[Literal["monthly", "annual"]] = "monthly"


@router.get("/status")
async def get_agent_status(current_user_id: str = Depends(get_current_user_id)):
    """Return real configured models, tier locks, Deep availability, and plan-scaled 5-hour window."""
    settings = get_settings()
    if getattr(settings, "LOCAL_LLM_ENABLED", False):
        from app.services.local_inference_provider import local_inference_provider
        await local_inference_provider.health_check(use_cache=True)
    sub = await get_user_subscription(current_user_id, settings=settings)
    from app.services.subscriptions import get_plan_monthly_limit, get_plan_token_limit
    window_snap = await agent_quota_store.aget_snapshot(
        current_user_id,
        tok_limit=get_plan_token_limit(sub["plan"], settings),
        window_hours=settings.AGENT_WINDOW_HOURS,
        deep_min_tokens=settings.AGENT_DEEP_MIN_TOKENS,
        monthly_limit=get_plan_monthly_limit(sub["plan"], settings),
    )
    return build_agent_status(
        current_user_id,
        settings,
        window_snapshot=window_snap,
        quota_store=agent_quota_store,
        plan=sub["plan"],
        subscription=sub,
    )


@plans_router.get("/api/plans")
async def get_plans():
    """Return plan prices (INR), billing periods, limit multipliers, and model tier map."""
    return build_plans_payload(get_settings())


@plans_router.get("/api/subscription")
async def get_my_subscription(current_user_id: str = Depends(get_current_user_id)):
    """Return the authenticated user's active subscription (auto-expired to free) and history."""
    return await get_user_subscription(current_user_id, settings=get_settings())


@plans_router.post("/api/admin/subscriptions/{user_id}")
async def admin_set_subscription(
    user_id: str,
    body: AdminSetSubscriptionRequest,
    admin_user_id: str = Depends(require_admin),
):
    """Admin-only: activate or change a user's plan without resetting counted usage."""
    try:
        return await set_user_subscription(
            user_id,
            body.plan,
            body.billing_period,
            actor_id=admin_user_id,
            settings=get_settings(),
        )
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc


@plans_router.post("/api/admin/subscriptions/{user_id}/cancel")
async def admin_cancel_subscription(
    user_id: str,
    admin_user_id: str = Depends(require_admin),
):
    """Admin-only: cancel a user's active plan and return them to free."""
    return await cancel_user_subscription(
        user_id,
        actor_id=admin_user_id,
        settings=get_settings(),
    )

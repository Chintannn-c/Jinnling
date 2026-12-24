"""HTTP endpoints for listing and resolving human-in-the-loop approval gates."""

from fastapi import APIRouter, Depends, HTTPException, Query

from app.routes.deps import get_current_user_id
from app.services.approval_gates import approval_gate_manager

router = APIRouter(prefix="/api/orchestration", tags=["approvals"])


@router.get("/approvals")
async def list_pending_approvals(current_user_id: str = Depends(get_current_user_id)):
    """Return pending approval requests owned by the signed-in user."""
    return {"pending": approval_gate_manager.get_pending(user_id=current_user_id)}


@router.post("/approvals/{request_id}")
async def resolve_approval(
    request_id: str,
    approved: bool = Query(...),
    current_user_id: str = Depends(get_current_user_id),
):
    """Approve or reject a pending approval request owned by the signed-in user."""
    pending = approval_gate_manager.get_pending(user_id=current_user_id)
    if not any(r.get("request_id") == request_id for r in pending):
        raise HTTPException(status_code=404, detail="Approval request not found.")
    result = approval_gate_manager.resolve(request_id, approved=approved)
    if result is None:
        raise HTTPException(status_code=404, detail="Approval request already resolved.")
    return {"status": "resolved", "approval": result}

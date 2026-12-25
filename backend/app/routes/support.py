"""MongoDB-backed support ticket queue for human handoff."""

import logging
from datetime import datetime, timezone
from typing import Literal
from uuid import uuid4

from fastapi import APIRouter, Depends, HTTPException, Query, Request
from pydantic import BaseModel, Field

from app.config import get_settings
from app.database import get_db
from app.limiter import limiter
from app.routes.deps import get_current_user_id
from app.services import chat_service

logger = logging.getLogger(__name__)
router = APIRouter(prefix="/api/support", tags=["support"])

TicketStatus = Literal["open", "in_progress", "resolved", "closed"]
TicketPriority = Literal["low", "normal", "high"]
TicketCategory = Literal["general", "bug", "account", "billing", "ai_quality"]


class CreateTicketRequest(BaseModel):
    subject: str = Field(..., min_length=3, max_length=140)
    description: str = Field(..., min_length=5, max_length=4000)
    category: TicketCategory = "general"
    priority: TicketPriority = "normal"
    chat_id: str | None = Field(None, max_length=100)


class ReplyTicketRequest(BaseModel):
    body: str = Field(..., min_length=1, max_length=4000)


class UpdateTicketStatusRequest(BaseModel):
    status: TicketStatus


class ReportAiRequest(BaseModel):
    message_id: str = Field(..., min_length=1, max_length=120)
    chat_id: str | None = Field(None, max_length=100)
    reason: Literal["inaccurate", "unsafe", "offensive", "other"] = "other"
    note: str = Field("", max_length=1000)


@router.post("/report-ai", status_code=201)
@limiter.limit("10/minute")
async def report_ai_response(
    request: Request,
    body: ReportAiRequest,
    current_user_id: str = Depends(get_current_user_id),
):
    """Report an AI response for moderation review (stored in support_tickets queue)."""
    db = await get_db()
    email, _ = await _get_caller_profile(db, current_user_id)

    if body.chat_id:
        is_owner = await chat_service.is_chat_owner(body.chat_id, current_user_id)
        if not is_owner:
            raise HTTPException(status_code=403, detail="Not authorized to report from this chat.")

    now = datetime.now(timezone.utc)
    ticket_id = f"rpt_{uuid4().hex[:12]}"
    detail = f"Reason: {body.reason}\nMessage ID: {body.message_id}"
    if body.note.strip():
        detail += f"\nNote: {body.note.strip()}"
    doc = {
        "ticket_id": ticket_id,
        "user_id": current_user_id,
        "user_email": email or None,
        "subject": f"AI response report ({body.reason})",
        "category": "ai_quality",
        "priority": "high" if body.reason == "unsafe" else "normal",
        "status": "open",
        "chat_id": body.chat_id,
        "reported_message_id": body.message_id,
        "messages": [
            {
                "message_id": f"tm_{uuid4().hex[:10]}",
                "sender_id": current_user_id,
                "sender_role": "user",
                "sender_email": email or None,
                "body": detail,
                "created_at": now,
            }
        ],
        "created_at": now,
        "updated_at": now,
    }
    await db.support_tickets.insert_one(doc)
    return {"report_id": ticket_id, "status": "received"}


async def _get_caller_profile(db, user_id: str) -> tuple[str, bool]:
    """Return (email, is_staff) for the authenticated caller."""
    user = await db.users.find_one({"_id": user_id}, {"email": 1, "role": 1})
    email = str((user or {}).get("email") or "").strip().lower()
    role = str((user or {}).get("role") or "").strip().lower()
    admin_emails = {
        e.strip().lower()
        for e in (get_settings().SUPPORT_ADMIN_EMAILS or "").split(",")
        if e.strip()
    }
    is_staff = role in {"admin", "support", "staff"} or (email != "" and email in admin_emails)
    return email, is_staff


def _serialize_ticket(doc: dict) -> dict:
    created = doc.get("created_at")
    updated = doc.get("updated_at")
    messages = []
    for m in doc.get("messages") or []:
        ts = m.get("created_at")
        messages.append(
            {
                "message_id": m.get("message_id"),
                "sender_role": m.get("sender_role", "user"),
                "sender_email": m.get("sender_email"),
                "body": m.get("body", ""),
                "created_at": ts.isoformat() if isinstance(ts, datetime) else ts,
            }
        )
    return {
        "ticket_id": doc.get("ticket_id"),
        "user_id": doc.get("user_id"),
        "user_email": doc.get("user_email"),
        "subject": doc.get("subject", ""),
        "category": doc.get("category", "general"),
        "priority": doc.get("priority", "normal"),
        "status": doc.get("status", "open"),
        "chat_id": doc.get("chat_id"),
        "messages": messages,
        "created_at": created.isoformat() if isinstance(created, datetime) else created,
        "updated_at": updated.isoformat() if isinstance(updated, datetime) else updated,
    }


@router.post("/tickets", status_code=201)
@limiter.limit("10/minute")
async def create_ticket(
    request: Request,
    body: CreateTicketRequest,
    current_user_id: str = Depends(get_current_user_id),
):
    """Create a human-support ticket tied to the authenticated user."""
    db = await get_db()
    email, _ = await _get_caller_profile(db, current_user_id)

    if body.chat_id:
        is_owner = await chat_service.is_chat_owner(body.chat_id, current_user_id)
        if not is_owner:
            raise HTTPException(status_code=403, detail="Not authorized to attach this chat.")

    now = datetime.now(timezone.utc)
    ticket_id = f"tkt_{uuid4().hex[:12]}"
    doc = {
        "ticket_id": ticket_id,
        "user_id": current_user_id,
        "user_email": email or None,
        "subject": body.subject.strip(),
        "category": body.category,
        "priority": body.priority,
        "status": "open",
        "chat_id": body.chat_id,
        "messages": [
            {
                "message_id": f"tm_{uuid4().hex[:10]}",
                "sender_id": current_user_id,
                "sender_role": "user",
                "sender_email": email or None,
                "body": body.description.strip(),
                "created_at": now,
            }
        ],
        "created_at": now,
        "updated_at": now,
    }
    await db.support_tickets.insert_one(doc)
    return _serialize_ticket(doc)


@router.get("/tickets")
async def list_tickets(
    scope: Literal["mine", "queue"] = Query("mine"),
    status: TicketStatus | None = Query(None),
    limit: int = Query(20, ge=1, le=100),
    skip: int = Query(0, ge=0),
    current_user_id: str = Depends(get_current_user_id),
):
    """List the caller's tickets, or the full staff queue when caller is support/admin."""
    db = await get_db()
    _, is_staff = await _get_caller_profile(db, current_user_id)

    query: dict = {}
    if scope == "queue":
        if not is_staff:
            raise HTTPException(status_code=403, detail="Staff access required for the support queue.")
    else:
        query["user_id"] = current_user_id

    if status:
        query["status"] = status

    cursor = (
        db.support_tickets.find(query)
        .sort("updated_at", -1)
        .skip(skip)
        .limit(limit + 1)
    )
    docs = await cursor.to_list(length=limit + 1)
    has_more = len(docs) > limit
    items = [_serialize_ticket(d) for d in docs[:limit]]
    return {"tickets": items, "has_more": has_more, "is_staff": is_staff}


@router.get("/tickets/{ticket_id}")
async def get_ticket(
    ticket_id: str,
    current_user_id: str = Depends(get_current_user_id),
):
    """Fetch a single ticket if owned by the caller or viewed by staff."""
    db = await get_db()
    doc = await db.support_tickets.find_one({"ticket_id": ticket_id})
    if not doc:
        raise HTTPException(status_code=404, detail="Ticket not found.")

    _, is_staff = await _get_caller_profile(db, current_user_id)
    if doc.get("user_id") != current_user_id and not is_staff:
        raise HTTPException(status_code=403, detail="Not authorized to view this ticket.")

    return {**_serialize_ticket(doc), "is_staff": is_staff}


@router.post("/tickets/{ticket_id}/messages")
@limiter.limit("30/minute")
async def reply_ticket(
    request: Request,
    ticket_id: str,
    body: ReplyTicketRequest,
    current_user_id: str = Depends(get_current_user_id),
):
    """Append a reply to an existing ticket."""
    db = await get_db()
    doc = await db.support_tickets.find_one({"ticket_id": ticket_id})
    if not doc:
        raise HTTPException(status_code=404, detail="Ticket not found.")

    email, is_staff = await _get_caller_profile(db, current_user_id)
    is_owner = doc.get("user_id") == current_user_id
    if not is_owner and not is_staff:
        raise HTTPException(status_code=403, detail="Not authorized to reply to this ticket.")

    now = datetime.now(timezone.utc)
    sender_role = "staff" if is_staff and not is_owner else "user"
    msg = {
        "message_id": f"tm_{uuid4().hex[:10]}",
        "sender_id": current_user_id,
        "sender_role": sender_role,
        "sender_email": email or None,
        "body": body.body.strip(),
        "created_at": now,
    }
    updates: dict = {"updated_at": now}
    if sender_role == "staff" and doc.get("status") == "open":
        updates["status"] = "in_progress"

    await db.support_tickets.update_one(
        {"ticket_id": ticket_id},
        {"$push": {"messages": msg}, "$set": updates},
    )
    updated = await db.support_tickets.find_one({"ticket_id": ticket_id})
    return _serialize_ticket(updated or {**doc, "messages": [*(doc.get("messages") or []), msg], **updates})


@router.patch("/tickets/{ticket_id}/status")
async def update_ticket_status(
    ticket_id: str,
    body: UpdateTicketStatusRequest,
    current_user_id: str = Depends(get_current_user_id),
):
    """Update ticket status. Staff may set any status; owners may only close or reopen."""
    db = await get_db()
    doc = await db.support_tickets.find_one({"ticket_id": ticket_id})
    if not doc:
        raise HTTPException(status_code=404, detail="Ticket not found.")

    _, is_staff = await _get_caller_profile(db, current_user_id)
    is_owner = doc.get("user_id") == current_user_id
    if not is_owner and not is_staff:
        raise HTTPException(status_code=403, detail="Not authorized to update this ticket.")

    if not is_staff and body.status not in {"closed", "open"}:
        raise HTTPException(
            status_code=403,
            detail="Only support staff can mark tickets as in_progress or resolved.",
        )

    now = datetime.now(timezone.utc)
    await db.support_tickets.update_one(
        {"ticket_id": ticket_id},
        {"$set": {"status": body.status, "updated_at": now}},
    )
    return {"ticket_id": ticket_id, "status": body.status, "updated_at": now.isoformat()}

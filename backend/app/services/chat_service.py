import logging
import re
from datetime import datetime, timezone
from uuid import uuid4
from app.database import get_database

logger = logging.getLogger(__name__)


def _now() -> datetime:
    return datetime.now(timezone.utc)


def _uuid() -> str:
    return str(uuid4())


async def create_chat(user_id: str, title: str) -> str:
    """Create a new chat session. Returns the chat_id."""
    db = get_database()
    chat_id = _uuid()
    await db.chats.insert_one({
        "chat_id": chat_id,
        "user_id": user_id,
        "title": title[:100],
        "message_count": 0,
        "created_at": _now(),
        "updated_at": _now(),
    })
    logger.info(f"Created chat {chat_id} for user {user_id}")
    return chat_id


async def ensure_chat(user_id: str, chat_id: str | None, first_message_title: str) -> str:
    """Single shared helper for EVERY mode (normal, web, deep, plan, upload).

    - Reuses an existing owned chat_id without changing its title.
    - Raises PermissionError if chat_id exists and belongs to another user.
    - Creates a new chat ONLY when chat_id is None/empty.
    """
    if chat_id:
        db = get_database()
        existing = await db.chats.find_one({"chat_id": chat_id}, {"user_id": 1})
        if existing:
            if existing.get("user_id") != user_id:
                raise PermissionError("Not authorized to access this chat")
            return chat_id
    title = (first_message_title or "").strip()[:50] or "New Chat"
    return await create_chat(user_id, title)


async def update_message_plan(
    message_id: str,
    plan_doc: dict,
    *,
    db=None,
) -> None:
    """Update an assistant message's embedded plan snapshot in place."""
    if not message_id:
        return
    target_db = db if db is not None else get_database()
    summary = str(plan_doc.get("summary") or f"Plan: {plan_doc.get('title') or plan_doc.get('goal') or 'Draft'}")
    await target_db.messages.update_one(
        {"message_id": message_id},
        {
            "$set": {
                "content": summary,
                "plan_id": plan_doc.get("id"),
                "plan": plan_doc,
                "updated_at": _now(),
            }
        },
    )


async def update_chat_timestamp(chat_id: str) -> None:
    """Update the chat's last activity timestamp."""
    db = get_database()
    await db.chats.update_one(
        {"chat_id": chat_id},
        {"$set": {"updated_at": _now()}}
    )


async def save_message(
    chat_id: str,
    role: str,
    content: str,
    current_user_id: str, # SECURITY FIX: Require current_user_id for ownership verification
    msg_type: str = "generate",
    language: str = "python",
    file_id: str | None = None,
    is_image: bool = False,
    model_name: str | None = None,
    skip_ownership_check: bool = False,
    usage: dict | None = None,
    modes: list[str] | None = None,
    sources: list[dict] | None = None,
    not_web_verified: bool = False,
    agent_statuses: list[dict] | None = None,
    plan_id: str | None = None,
    plan: dict | None = None,
) -> str:
    """Save a message to the database. Returns message_id."""
    db = get_database()
    
    if not skip_ownership_check:
        # SECURITY FIX: Verify ownership before saving to prevent IDOR attacks
        chat = await db.chats.find_one({"chat_id": chat_id}, {"user_id": 1})
        if not chat:
            logger.warning(f"Attempted to save message to non-existent chat: {chat_id}")
            return ""
        
        if chat["user_id"] != current_user_id:
            logger.error(f"IDOR ATTEMPT: User {current_user_id} tried to save message to chat {chat_id} owned by {chat['user_id']}")
            return ""

    message_id = _uuid()
    message_doc = {
        "message_id": message_id,
        "chat_id": chat_id,
        "role": role,
        "content": content,
        "type": msg_type,
        "language": language,
        "file_id": file_id,
        "is_image": is_image,
        "model_name": model_name,
        "feedback": 0,
        "timestamp": _now(),
    }
    if usage:
        message_doc["usage"] = usage
    if modes:
        message_doc["modes"] = list(modes)
    if sources:
        message_doc["sources"] = list(sources)
    if not_web_verified:
        message_doc["not_web_verified"] = True
    if agent_statuses:
        message_doc["agent_statuses"] = list(agent_statuses)
    if plan_id:
        message_doc["plan_id"] = plan_id
    if plan is not None:
        message_doc["plan"] = plan
    await db.messages.insert_one(message_doc)

    await db.chats.update_one(
        {"chat_id": chat_id},
        {
            "$inc": {"message_count": 1},
            "$set": {"updated_at": _now()}
        }
    )

    try:
        from app.services.socket_manager import manager as socket_manager
        await socket_manager.broadcast_to_user(current_user_id, {
            "type": "message_received",
            "chat_id": chat_id,
            "message_id": message_id
        })
    except Exception as e:
        logger.error(f"Broadcast error in save_message: {e}")

    return message_id


async def get_chats(user_id: str, page: int = 1, limit: int = 20) -> dict:
    """Get paginated list of chats for a user using aggregation for efficiency."""
    db = get_database()
    skip = (page - 1) * limit
    total = await db.chats.count_documents({"user_id": user_id})

    pipeline = [
        {"$match": {"user_id": user_id}},
        {"$sort": {"updated_at": -1}},
        {"$skip": skip},
        {"$limit": limit},
        {
            "$project": {
                "_id": 0,
                "chat_id": 1,
                "title": 1,
                "created_at": 1,
                "updated_at": 1,
                "message_count": 1,
                "folder": 1,
            }
        }
    ]

    cursor = db.chats.aggregate(pipeline)
    chats = [chat async for chat in cursor]

    return {
        "chats": chats,
        "total": total,
        "page": page,
        "limit": limit,
        "has_more": (skip + limit) < total,
    }


async def get_messages(chat_id: str, page: int = 1, limit: int = 50) -> dict:
    """Get paginated non-deleted messages for a chat."""
    db = get_database()
    skip = (page - 1) * limit
    query = {"chat_id": chat_id, "deleted": {"$ne": True}}
    total = await db.messages.count_documents(query)

    cursor = db.messages.find(
        query,
        {"_id": 0}
    ).sort("timestamp", 1).skip(skip).limit(limit)

    messages = []
    async for msg in cursor:
        messages.append({
            "message_id": msg["message_id"],
            "role": msg["role"],
            "content": msg["content"],
            "type": msg.get("type", "generate"),
            "language": msg.get("language", "python"),
            "file_id": msg.get("file_id"),
            "is_image": msg.get("is_image", False),
            "model_name": msg.get("model_name"),
            "edited": bool(msg.get("edited", False)),
            "edited_at": msg.get("edited_at"),
            "feedback": int(msg.get("feedback", 0) or 0),
            "usage": msg.get("usage"),
            "modes": msg.get("modes") or [],
            "sources": msg.get("sources") or [],
            "not_web_verified": bool(msg.get("not_web_verified", False)),
            "agent_statuses": msg.get("agent_statuses") or [],
            "plan_id": msg.get("plan_id"),
            "plan": msg.get("plan"),
            "timestamp": msg["timestamp"],
        })

    return {
        "messages": messages,
        "total": total,
        "page": page,
        "limit": limit,
        "has_more": (skip + limit) < total,
    }


async def delete_chat(chat_id: str) -> bool:
    """Delete a chat, soft-delete its messages (matching edit/unsend/sync), and purge its vectors."""
    db = get_database()
    chat_result = await db.chats.delete_one({"chat_id": chat_id})
    await db.messages.update_many(
        {"chat_id": chat_id, "deleted": {"$ne": True}},
        {"$set": {"deleted": True, "deleted_at": _now()}},
    )
    deleted = chat_result.deleted_count > 0
    if deleted:
        try:
            from app.services.vector_service import vector_service
            await vector_service.delete_chat_vectors(chat_id)
        except Exception as exc:
            logger.warning("Failed to delete ChromaDB vectors for chat %s: %s", chat_id, exc)
    return deleted


async def _run_in_tx_if_supported(db, op):
    """Run op(session) in a MongoDB multi-doc transaction when replica set supports it."""
    client = getattr(db, "client", None)
    if client is not None and hasattr(client, "start_session"):
        try:
            async with await client.start_session() as session:
                async with session.start_transaction():
                    return await op(session)
        except Exception as exc:
            # Standalone dev MongoDB raises OperationFailure on transactions.
            if "replica set" not in str(exc).lower() and "transaction" not in str(exc).lower():
                raise
            logger.warning("MongoDB transactions unavailable (%s); applying without transaction.", exc)
    return await op(None)


async def _cancel_active_stream(chat_id: str, *, discard_partial: bool = False) -> bool:
    try:
        from app.services.llm_gateway import cancel_stream
        return await cancel_stream(chat_id, discard_partial=discard_partial)
    except Exception:
        return False


async def _collect_ordered_tail_ids(db, chat_id: str, target_id: str, *, inclusive: bool) -> list[str]:
    """Return message_ids from target onward in chronological order (safe on timestamp ties)."""
    ordered = []
    async for doc in db.messages.find(
        {"chat_id": chat_id, "deleted": {"$ne": True}},
        {"message_id": 1, "timestamp": 1},
    ).sort("timestamp", 1):
        ordered.append(doc)
    idx = next((i for i, d in enumerate(ordered) if d.get("message_id") == target_id), -1)
    if idx == -1:
        return []
    start = idx if inclusive else idx + 1
    return [d["message_id"] for d in ordered[start:] if d.get("message_id")]


async def edit_and_truncate(
    chat_id: str,
    message_id: str,
    new_content: str,
    current_user_id: str,
) -> dict:
    """Edit a user message, cancel active stream, and soft-delete its reply + all later messages."""
    db = get_database()
    if not await is_chat_owner(chat_id, current_user_id):
        return {"error": "forbidden"}

    target = await db.messages.find_one(
        {"chat_id": chat_id, "message_id": message_id, "role": "user", "deleted": {"$ne": True}}
    )
    if not target:
        return {"error": "not_found"}

    trimmed = new_content.strip()
    if trimmed == (target.get("content") or "").strip():
        return {"changed": False, "deleted_count": 0, "message_id": message_id, "content": target["content"]}

    cancelled_stream = await _cancel_active_stream(chat_id, discard_partial=True)
    now = _now()

    tail_ids = await _collect_ordered_tail_ids(db, chat_id, message_id, inclusive=False)
    stale_ids: list[str] = [message_id, *tail_ids]

    async def _op(session):
        kw = {"session": session} if session is not None else {}
        await db.messages.update_one(
            {"chat_id": chat_id, "message_id": message_id},
            {"$set": {"content": trimmed, "edited": True, "edited_at": now}},
            **kw,
        )
        modified = 0
        if tail_ids:
            res = await db.messages.update_many(
                {
                    "chat_id": chat_id,
                    "message_id": {"$in": tail_ids},
                    "deleted": {"$ne": True},
                },
                {"$set": {"deleted": True, "deleted_at": now}},
                **kw,
            )
            modified = getattr(res, "modified_count", 0)
        remaining = await db.messages.count_documents(
            {"chat_id": chat_id, "deleted": {"$ne": True}}, **kw
        )
        await db.chats.update_one(
            {"chat_id": chat_id},
            {
                "$set": {"message_count": remaining, "updated_at": now},
                "$unset": {"summary": "", "summary_updated_at": ""},
            },
            **kw,
        )
        return modified

    deleted_count = await _run_in_tx_if_supported(db, _op)
    try:
        from app.services.vector_service import vector_service
        await vector_service.delete_message_vectors(chat_id, stale_ids)
    except Exception as exc:
        logger.warning("Failed to purge vectors after edit in chat %s: %s", chat_id, exc)
    return {
        "changed": True,
        "message_id": message_id,
        "content": trimmed,
        "edited": True,
        "edited_at": now,
        "deleted_count": deleted_count,
        "cancelled_stream": cancelled_stream,
    }


async def unsend_and_truncate(
    chat_id: str,
    message_id: str,
    current_user_id: str,
) -> dict:
    """Soft-delete a user message, its reply, and every later message; cancel active stream."""
    db = get_database()
    if not await is_chat_owner(chat_id, current_user_id):
        return {"error": "forbidden"}

    target = await db.messages.find_one(
        {"chat_id": chat_id, "message_id": message_id, "role": "user", "deleted": {"$ne": True}}
    )
    if not target:
        return {"error": "not_found"}

    cancelled_stream = await _cancel_active_stream(chat_id, discard_partial=True)
    now = _now()

    stale_ids = await _collect_ordered_tail_ids(db, chat_id, message_id, inclusive=True)

    async def _op(session):
        kw = {"session": session} if session is not None else {}
        modified = 0
        if stale_ids:
            res = await db.messages.update_many(
                {
                    "chat_id": chat_id,
                    "message_id": {"$in": stale_ids},
                    "deleted": {"$ne": True},
                },
                {"$set": {"deleted": True, "deleted_at": now}},
                **kw,
            )
            modified = getattr(res, "modified_count", 0)
        remaining = await db.messages.count_documents(
            {"chat_id": chat_id, "deleted": {"$ne": True}}, **kw
        )
        await db.chats.update_one(
            {"chat_id": chat_id},
            {
                "$set": {"message_count": remaining, "updated_at": now},
                "$unset": {"summary": "", "summary_updated_at": ""},
            },
            **kw,
        )
        return modified

    deleted_count = await _run_in_tx_if_supported(db, _op)
    try:
        from app.services.vector_service import vector_service
        await vector_service.delete_message_vectors(chat_id, stale_ids)
    except Exception as exc:
        logger.warning("Failed to purge vectors after unsend in chat %s: %s", chat_id, exc)
    return {
        "deleted": True,
        "message_id": message_id,
        "deleted_count": deleted_count,
        "cancelled_stream": cancelled_stream,
    }


async def set_message_feedback(
    chat_id: str,
    message_id: str,
    feedback: int,
    current_user_id: str,
) -> dict:
    """Persist thumbs up/down feedback (-1, 0, 1) for a message after ownership check."""
    db = get_database()
    if not await is_chat_owner(chat_id, current_user_id):
        return {"error": "forbidden"}
    res = await db.messages.update_one(
        {"chat_id": chat_id, "message_id": message_id, "deleted": {"$ne": True}},
        {"$set": {"feedback": feedback, "feedback_at": _now()}},
    )
    if getattr(res, "matched_count", 0) == 0:
        return {"error": "not_found"}
    return {"status": "saved", "message_id": message_id, "feedback": feedback}


async def set_chat_folder(
    chat_id: str,
    folder: str | None,
    current_user_id: str,
) -> dict:
    """Assign or clear a folder label on a user-owned chat."""
    db = get_database()
    if not await is_chat_owner(chat_id, current_user_id):
        return {"error": "forbidden"}
    cleaned = folder.strip()[:60] if isinstance(folder, str) and folder.strip() else None
    update_doc = {"$set": {"folder": cleaned, "updated_at": _now()}} if cleaned else {
        "$unset": {"folder": ""},
        "$set": {"updated_at": _now()},
    }
    await db.chats.update_one({"chat_id": chat_id}, update_doc)
    return {"status": "updated", "chat_id": chat_id, "folder": cleaned}


async def is_chat_owner(chat_id: str, user_id: str) -> bool:
    """Verify if a chat belongs to the specified user."""
    db = get_database()
    chat = await db.chats.find_one({"chat_id": chat_id}, {"user_id": 1})
    return chat is not None and chat["user_id"] == user_id


async def get_user_id_by_chat(chat_id: str) -> str | None:
    """Retrieve the user_id associated with a chat_id."""
    db = get_database()
    chat = await db.chats.find_one({"chat_id": chat_id}, {"user_id": 1})
    return chat["user_id"] if chat else None


async def get_chat_context(chat_id: str, max_messages: int = 10) -> list[dict]:
    """Get recent non-deleted messages for conversation context."""
    db = get_database()
    cursor = db.messages.find(
        {"chat_id": chat_id, "deleted": {"$ne": True}},
        {"_id": 0, "role": 1, "content": 1}
    ).sort("timestamp", -1).limit(max_messages)
    messages = []
    async for msg in cursor:
        messages.append(msg)
    messages.reverse()
    return messages


async def branch_chat(
    source_chat_id: str,
    from_message_id: str,
    current_user_id: str,
    *,
    title: str | None = None,
) -> dict:
    """Create a child conversation copying messages up to `from_message_id` (non-destructive fork)."""
    if not await is_chat_owner(source_chat_id, current_user_id):
        raise PermissionError("Not authorized to branch this chat.")

    db = get_database()
    source_chat = await db.chats.find_one({"chat_id": source_chat_id})
    if not source_chat:
        raise FileNotFoundError("Source chat not found.")

    copied_msgs = []
    found_target = False
    async for msg in db.messages.find(
        {"chat_id": source_chat_id, "deleted": {"$ne": True}}
    ).sort("timestamp", 1):
        copied_msgs.append(msg)
        if msg.get("message_id") == from_message_id:
            found_target = True
            break

    if not found_target:
        raise FileNotFoundError("Target message not found in source chat.")

    now = datetime.now(timezone.utc)
    new_chat_id = str(uuid4())
    parent_title = str(source_chat.get("title") or "Chat").strip()
    base_title = re.sub(r"^(?:↳\s*)+", "", parent_title).strip()
    base_title = re.sub(r"(?:\s*\(branch\))+$", "", base_title, flags=re.IGNORECASE).strip() or "Chat"
    new_title = (title or f"↳ {base_title}").strip()[:80]
    await db.chats.insert_one({
        "chat_id": new_chat_id,
        "user_id": current_user_id,
        "title": new_title,
        "message_count": len(copied_msgs),
        "parent_chat_id": source_chat_id,
        "branch_from_message_id": from_message_id,
        "created_at": now,
        "updated_at": now,
    })

    clones = []
    for msg in copied_msgs:
        cloned = {k: v for k, v in msg.items() if k != "_id"}
        cloned["chat_id"] = new_chat_id
        cloned["message_id"] = str(uuid4())
        cloned["branched_from_message_id"] = msg.get("message_id")
        clones.append(cloned)
    if clones:
        if hasattr(db.messages, "insert_many"):
            await db.messages.insert_many(clones)
        else:
            for cloned in clones:
                await db.messages.insert_one(cloned)

    return {
        "chat_id": new_chat_id,
        "title": new_title,
        "parent_chat_id": source_chat_id,
        "branch_from_message_id": from_message_id,
        "copied_messages": len(copied_msgs),
    }


async def ensure_indexes():
    """Create compound indexes for performance."""
    db = get_database()
    await db.chats.create_index(
        [("user_id", 1), ("updated_at", -1)],
        name="user_chats_sort_idx"
    )
    logger.info("✅ Database indexes verified.")


# --- File Metadata Operations ---

async def save_file_metadata(
    user_id: str,
    file_id: str,
    file_name: str,
    file_path: str,
    language: str,
    size: int,
    storage_key: str | None = None,
) -> None:
    """Save file metadata to MongoDB."""
    db = get_database()
    await db.files.insert_one({
        "file_id": file_id,
        "user_id": user_id,
        "file_name": file_name,
        "file_path": file_path,
        "storage_key": storage_key,
        "language": language,
        "size": size,
        "sha256": "",
        "status": "uploading",
        "risk_score": 0,
        "risk_level": "low",
        "quarantine_reason": None,
        "mime_type": "text/plain",
        "created_at": _now()
    })


async def update_file_security_status(
    file_id: str,
    status: str,
    sha256: str | None = None,
    risk_score: int | None = None,
    risk_level: str | None = None,
    quarantine_reason: str | None = None,
    mime_type: str | None = None,
    warnings: list[str] | None = None,
) -> None:
    """Update security scanning details and reputation states in MongoDB."""
    db = get_database()
    update_data = {"status": status}
    
    if sha256 is not None:
        update_data["sha256"] = sha256
    if risk_score is not None:
        update_data["risk_score"] = risk_score
    if risk_level is not None:
        update_data["risk_level"] = risk_level
    if quarantine_reason is not None:
        update_data["quarantine_reason"] = quarantine_reason
    if mime_type is not None:
        update_data["mime_type"] = mime_type
    if warnings is not None:
        update_data["warnings"] = list(warnings)

    await db.files.update_one(
        {"file_id": file_id},
        {"$set": update_data}
    )

    file_meta = await db.files.find_one({"file_id": file_id}, {"user_id": 1})
    if file_meta:
        user_id = file_meta["user_id"]
        try:
            from app.services.socket_manager import manager as socket_manager
            await socket_manager.broadcast_to_user(user_id, {
                "type": "file_status_updated",
                "file_id": file_id,
                "status": status,
                "risk_score": risk_score or 0,
                "risk_level": risk_level or "low",
                "quarantine_reason": quarantine_reason,
                "warnings": list(warnings) if warnings is not None else [],
            })
        except Exception as e:
            logger.error(f"Broadcast error in update_file_security_status: {e}")


async def get_file_metadata(file_id: str) -> dict | None:
    """Fetch file metadata by ID."""
    db = get_database()
    return await db.files.find_one({"file_id": file_id}, {"_id": 0})


async def get_user_files(user_id: str) -> list[dict]:
    """List all files uploaded by a user."""
    db = get_database()
    cursor = db.files.find({"user_id": user_id}, {"_id": 0}).sort("created_at", -1)
    return [f async for f in cursor]

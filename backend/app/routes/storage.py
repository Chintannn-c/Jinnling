import logging
import os

from fastapi import APIRouter, Depends, HTTPException

from app.database import get_db
from app.routes.deps import get_current_user_id

logger = logging.getLogger(__name__)
router = APIRouter(prefix="/api/auth", tags=["storage"])


@router.get("/storage/usage")
async def get_storage_usage(current_user_id: str = Depends(get_current_user_id)):
    """Return real server-side storage usage for the authenticated user (cached 60s)."""
    cache_key = f"storage:{current_user_id}"
    try:
        from app.services.redis_service import redis_service
        cached = await redis_service.get(cache_key)
        if isinstance(cached, dict):
            return cached
    except Exception:
        pass

    db = await get_db()
    user = await db.users.find_one({"_id": current_user_id}, {"_id": 1})
    if not user:
        raise HTTPException(status_code=404, detail="User not found")

    uploads_bytes = 0
    uploads_count = 0
    if hasattr(db, "files"):
        if hasattr(db.files, "aggregate"):
            agg = db.files.aggregate([
                {"$match": {"user_id": current_user_id}},
                {"$group": {
                    "_id": None,
                    "count": {"$sum": 1},
                    "bytes": {"$sum": {"$ifNull": ["$size_bytes", {"$ifNull": ["$size", 0]}]}},
                }},
            ])
            async for row in agg:
                uploads_count = int(row.get("count", 0))
                uploads_bytes = int(row.get("bytes", 0))
        else:
            async for f in db.files.find({"user_id": current_user_id}):
                uploads_count += 1
                fp = f.get("file_path")
                if fp and os.path.exists(fp):
                    try:
                        uploads_bytes += os.path.getsize(fp)
                    except OSError:
                        pass
                elif isinstance(f.get("size_bytes"), int):
                    uploads_bytes += f["size_bytes"]

    chats_count = 0
    messages_count = 0
    conversations_bytes = 0
    if hasattr(db, "chats"):
        if hasattr(db.chats, "count_documents") and hasattr(db, "messages") and hasattr(db.messages, "aggregate"):
            chats_count = await db.chats.count_documents({"user_id": current_user_id})
            chat_ids = []
            async for chat in db.chats.find({"user_id": current_user_id}, {"chat_id": 1}):
                if chat.get("chat_id"):
                    chat_ids.append(chat["chat_id"])
            if chat_ids:
                for start in range(0, len(chat_ids), 200):
                    batch_ids = chat_ids[start : start + 200]
                    msg_agg = db.messages.aggregate([
                        {"$match": {"chat_id": {"$in": batch_ids}, "deleted": {"$ne": True}}},
                        {"$group": {
                            "_id": None,
                            "count": {"$sum": 1},
                            "bytes": {"$sum": {"$strLenBytes": {"$ifNull": ["$content", ""]}}},
                        }},
                    ])
                    async for row in msg_agg:
                        messages_count += int(row.get("count", 0))
                        conversations_bytes += int(row.get("bytes", 0))
        else:
            async for chat in db.chats.find({"user_id": current_user_id}):
                chats_count += 1
                if hasattr(db, "messages"):
                    async for msg in db.messages.find({"chat_id": chat["chat_id"], "deleted": {"$ne": True}}):
                        messages_count += 1
                        content = msg.get("content") or ""
                        if isinstance(content, str):
                            conversations_bytes += len(content.encode("utf-8"))

    total_bytes = uploads_bytes + conversations_bytes
    quota_bytes = 5 * 1024 * 1024 * 1024  # 5 GB
    result = {
        "status": "success",
        "uploads_bytes": uploads_bytes,
        "uploads_count": uploads_count,
        "conversations_bytes": conversations_bytes,
        "chats_count": chats_count,
        "messages_count": messages_count,
        "total_bytes": total_bytes,
        "quota_bytes": quota_bytes,
    }
    try:
        from app.services.redis_service import redis_service
        await redis_service.set(cache_key, result, expire_seconds=60)
    except Exception:
        pass
    return result


@router.delete("/storage/uploads")
async def delete_user_uploads(current_user_id: str = Depends(get_current_user_id)):
    """Delete only the authenticated user's uploaded files (disk + S3/R2 + db.files)."""
    import asyncio
    from app.services.object_storage import object_storage

    db = await get_db()
    user = await db.users.find_one({"_id": current_user_id})
    if not user:
        raise HTTPException(status_code=404, detail="User not found")

    deleted_count = 0
    if hasattr(db, "files"):
        async for f in db.files.find({"user_id": current_user_id}):
            deleted_count += 1
            fp = f.get("file_path")
            if fp and await asyncio.to_thread(os.path.exists, fp):
                try:
                    await asyncio.to_thread(os.remove, fp)
                except OSError as e:
                    logger.warning("Failed to remove upload %s: %s", fp, e)
            storage_key = f.get("storage_key")
            if storage_key and object_storage.is_remote_enabled:
                try:
                    await object_storage.delete_object(storage_key)
                except Exception as e:
                    logger.warning("Failed to remove remote object %s: %s", storage_key, e)
        await db.files.delete_many({"user_id": current_user_id})
        try:
            from app.services.indexer_service import indexer
            await indexer.delete_user_file_vectors(current_user_id)
        except Exception as exc:
            logger.warning("Failed to delete indexed file vectors for %s: %s", current_user_id, exc)

    return {"status": "success", "deleted_count": deleted_count}

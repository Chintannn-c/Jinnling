import logging
import re
from collections import Counter

from fastapi import APIRouter, Depends, HTTPException

from app.database import get_db
from app.routes.deps import get_current_user_id

logger = logging.getLogger(__name__)
router = APIRouter(prefix="/api/analytics", tags=["analytics"])

_STOPWORDS = {
    "the", "and", "for", "with", "that", "this", "from", "have", "your",
    "what", "when", "where", "how", "why", "can", "you", "into", "about",
    "make", "write", "give", "help", "code", "please", "use", "using",
}


@router.get("/summary")
async def get_analytics_summary(current_user_id: str = Depends(get_current_user_id)):
    """Return per-user conversation, satisfaction, usage, and common-topic analytics (cached 120s)."""
    cache_key = f"analytics:{current_user_id}"
    try:
        from app.services.redis_service import redis_service
        cached = await redis_service.get(cache_key)
        if isinstance(cached, dict):
            return cached
    except Exception:
        pass
    try:
        db = await get_db()
        chat_ids: list[str] = []
        async for chat in db.chats.find({"user_id": current_user_id}, {"chat_id": 1}):
            if chat.get("chat_id"):
                chat_ids.append(chat["chat_id"])

        total_messages = 0
        helpful = 0
        not_helpful = 0
        total_tokens = 0
        total_cost = 0.0
        prompt_counter: Counter[str] = Counter()

        if chat_ids:
            for start in range(0, len(chat_ids), 200):
                batch_ids = chat_ids[start : start + 200]
                cursor = db.messages.find(
                    {"chat_id": {"$in": batch_ids}, "deleted": {"$ne": True}},
                    {"role": 1, "content": 1, "feedback": 1, "usage": 1},
                )
                async for msg in cursor:
                    total_messages += 1
                    fb = msg.get("feedback", 0)
                    if fb == 1:
                        helpful += 1
                    elif fb == -1:
                        not_helpful += 1
                    usage = msg.get("usage")
                    if isinstance(usage, dict):
                        total_tokens += int(usage.get("total_tokens") or 0)
                        total_cost += float(usage.get("est_cost_usd") or 0.0)
                    if msg.get("role") == "user":
                        text = str(msg.get("content") or "").strip()
                        if text:
                            words = [
                                w for w in re.findall(r"[a-zA-Z0-9_]{3,}", text.lower())
                                if w not in _STOPWORDS
                            ]
                            for w in words[:15]:
                                prompt_counter[w] += 1

        rated = helpful + not_helpful
        satisfaction_rate = round((helpful / rated) * 100.0, 1) if rated > 0 else None

        result = {
            "status": "success",
            "total_chats": len(chat_ids),
            "total_messages": total_messages,
            "helpful_count": helpful,
            "not_helpful_count": not_helpful,
            "satisfaction_rate": satisfaction_rate,
            "total_tokens": total_tokens,
            "est_cost_usd": round(total_cost, 6),
            "top_topics": [
                {"term": term, "count": count}
                for term, count in prompt_counter.most_common(10)
            ],
        }
        try:
            from app.services.redis_service import redis_service
            await redis_service.set(cache_key, result, expire_seconds=120)
        except Exception:
            pass
        return result
    except Exception as exc:
        logger.error("Analytics summary failed for %s: %s", current_user_id, exc)
        raise HTTPException(status_code=500, detail="Failed to compute analytics.")

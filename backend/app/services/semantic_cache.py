"""Two-layer response cache (Redis exact SHA-256 + Chroma cosine similarity)."""

from __future__ import annotations

import asyncio
import hashlib
import json
import logging
import time
from typing import Any, Optional

from app.config import get_settings
from app.services.chroma_client import get_chroma_client
from app.services.redis_service import redis_service

logger = logging.getLogger(__name__)

COLLECTION_NAME = "response_cache"
USER_KEYS_PREFIX = "semantic_cache_user_keys:"


def normalize_prompt(prompt: str) -> str:
    """Trim, lowercase, and collapse runs of whitespace."""
    return " ".join((prompt or "").strip().lower().split())


def sha256_text(text: str) -> str:
    return hashlib.sha256((text or "").encode("utf-8")).hexdigest()


def build_scope_hash(
    *,
    user_id: str,
    msg_type: str,
    provider: str,
    model_name: str,
    language: str,
    difficulty: str,
    tone: Optional[str],
    response_language: Optional[str],
    temperature: Optional[float],
    max_tokens: Optional[int],
    pinned_memories_hash: str,
    system_prompt_hash: str,
) -> str:
    """Compute a deterministic hash over every cache-isolation scope field."""
    scope = {
        "user_id": str(user_id),
        "type": str(msg_type),
        "provider": str(provider),
        "model_name": str(model_name),
        "language": str(language),
        "difficulty": str(difficulty),
        "tone": str(tone or ""),
        "response_language": str(response_language or ""),
        "temperature": None if temperature is None else round(float(temperature), 4),
        "max_tokens": None if max_tokens is None else int(max_tokens),
        "pinned_memories_hash": str(pinned_memories_hash),
        "system_prompt_hash": str(system_prompt_hash),
    }
    canonical = json.dumps(scope, sort_keys=True, separators=(",", ":"))
    return sha256_text(canonical)


def build_exact_key(normalized_prompt: str, scope_hash: str) -> str:
    """SHA-256 key combining scope hash and normalized prompt."""
    return sha256_text(f"{scope_hash}\n{normalized_prompt}")


def is_cache_eligible(
    *,
    cache_enabled: bool,
    is_first_message: bool,
    msg_type: str,
    raw_prompt: str,
    file_ids: Optional[list[str]] = None,
    code: str = "",
    error: str = "",
    web_search: bool = False,
    deep_mode: bool = False,
    plan_mode: bool = False,
    bypass_cache: bool = False,
) -> bool:
    """Allow caching only for clean first-turn 'generate' prompts."""
    if not cache_enabled:
        return False
    if not is_first_message or msg_type != "generate":
        return False
    if file_ids or web_search or deep_mode or plan_mode or bypass_cache:
        return False
    if (code or "").strip() or (error or "").strip():
        return False
    return bool(normalize_prompt(raw_prompt))


def _get_collection():
    client = get_chroma_client()
    if client is None:
        return None
    return client.get_or_create_collection(
        name=COLLECTION_NAME,
        metadata={"hnsw:space": "cosine"},
    )


def _chroma_query_sync(
    normalized_prompt: str,
    user_id: str,
    scope_hash: str,
    threshold: float,
    ttl_seconds: int,
) -> Optional[dict[str, Any]]:
    collection = _get_collection()
    if collection is None:
        return None

    res = collection.query(
        query_texts=[normalized_prompt],
        n_results=1,
        where={"$and": [{"user_id": str(user_id)}, {"scope_hash": str(scope_hash)}]},
        include=["metadatas", "distances"],
    )
    metadatas = (res or {}).get("metadatas") or [[]]
    distances = (res or {}).get("distances") or [[]]
    if not metadatas[0] or not distances[0]:
        return None

    meta = metadatas[0][0] or {}
    distance = float(distances[0][0])
    similarity = 1.0 - distance
    created_at = float(meta.get("created_at") or 0.0)
    if created_at and (time.time() - created_at) > ttl_seconds:
        return None
    if similarity < threshold:
        return None

    answer = str(meta.get("answer") or "")
    if not answer.strip():
        return None
    return {
        "text": answer,
        "model_name": str(meta.get("model_name") or "unknown"),
        "layer": "semantic",
        "similarity": similarity,
    }


def _chroma_upsert_sync(
    key: str,
    normalized_prompt: str,
    user_id: str,
    scope_hash: str,
    answer: str,
    model_name: str,
    created_at: float,
) -> None:
    collection = _get_collection()
    if collection is None:
        return
    collection.upsert(
        ids=[key],
        documents=[normalized_prompt],
        metadatas=[
            {
                "user_id": str(user_id),
                "scope_hash": str(scope_hash),
                "answer": answer,
                "model_name": str(model_name),
                "created_at": created_at,
            }
        ],
    )


def _chroma_delete_user_sync(user_id: str) -> None:
    collection = _get_collection()
    if collection is None:
        return
    collection.delete(where={"user_id": str(user_id)})


async def _track_user_redis_key(user_id: str, key: str, ttl_seconds: int) -> None:
    index_key = f"{USER_KEYS_PREFIX}{user_id}"
    try:
        existing = await redis_service.get(index_key)
        keys = list(existing) if isinstance(existing, list) else []
        if key not in keys:
            keys.append(key)
        await redis_service.set(index_key, keys, expire_seconds=ttl_seconds)
    except Exception as exc:
        logger.debug("Response cache key tracking skipped: %s", exc)


async def lookup(
    *,
    normalized_prompt: str,
    scope_hash: str,
    user_id: str,
    threshold: Optional[float] = None,
) -> Optional[dict[str, Any]]:
    """Check Redis exact cache, then Chroma cosine-similarity cache."""
    settings = get_settings()
    if not settings.CACHE_ENABLED:
        return None

    ttl = int(settings.CACHE_TTL_SECONDS)
    sim_threshold = (
        float(settings.SEMANTIC_CACHE_SIMILARITY_THRESHOLD)
        if threshold is None
        else float(threshold)
    )
    key = build_exact_key(normalized_prompt, scope_hash)

    # 1. Exact Redis match
    try:
        raw = await redis_service.get_semantic(key)
        if raw:
            if isinstance(raw, str):
                try:
                    parsed = json.loads(raw)
                except ValueError:
                    parsed = {"text": raw, "model_name": "unknown", "created_at": time.time()}
            elif isinstance(raw, dict):
                parsed = raw
            else:
                parsed = None
            if parsed:
                created_at = float(parsed.get("created_at") or 0.0)
                text = str(parsed.get("text") or "")
                if text.strip() and (not created_at or (time.time() - created_at) <= ttl):
                    logger.info(
                        "Response cache HIT (layer=exact, user_id=%s, key=%s)",
                        user_id,
                        key[:12],
                    )
                    return {
                        "text": text,
                        "model_name": str(parsed.get("model_name") or "unknown"),
                        "layer": "exact",
                    }
    except Exception as exc:
        logger.warning("Response cache Redis lookup failed: %s", exc)

    # 2. Semantic Chroma match (cosine distance, threshold >= 0.95)
    try:
        match = await asyncio.to_thread(
            _chroma_query_sync,
            normalized_prompt,
            user_id,
            scope_hash,
            sim_threshold,
            ttl,
        )
        if match is not None:
            logger.info(
                "Response cache HIT (layer=semantic, user_id=%s, key=%s, sim=%.4f)",
                user_id,
                key[:12],
                match.get("similarity", 0.0),
            )
            return match
    except Exception as exc:
        logger.warning("Response cache Chroma lookup failed: %s", exc)

    logger.info("Response cache MISS (user_id=%s, key=%s)", user_id, key[:12])
    return None


async def store(
    *,
    normalized_prompt: str,
    scope_hash: str,
    user_id: str,
    answer: str,
    model_name: str,
) -> None:
    """Persist a complete, successful answer in Redis and Chroma for CACHE_TTL_SECONDS."""
    settings = get_settings()
    if not settings.CACHE_ENABLED or not (answer or "").strip():
        return

    ttl = int(settings.CACHE_TTL_SECONDS)
    now = time.time()
    key = build_exact_key(normalized_prompt, scope_hash)
    payload = json.dumps(
        {
            "text": answer,
            "model_name": str(model_name or "unknown"),
            "created_at": now,
        }
    )

    try:
        await redis_service.set_semantic(key, payload, ttl=ttl)
        await _track_user_redis_key(user_id, key, ttl)
    except Exception as exc:
        logger.warning("Response cache Redis store failed: %s", exc)

    try:
        await asyncio.to_thread(
            _chroma_upsert_sync,
            key,
            normalized_prompt,
            user_id,
            scope_hash,
            answer,
            str(model_name or "unknown"),
            now,
        )
    except Exception as exc:
        logger.warning("Response cache Chroma store failed: %s", exc)


async def delete_user_entries(user_id: str) -> None:
    """Purge all cached responses belonging to user_id from Redis and Chroma."""
    index_key = f"{USER_KEYS_PREFIX}{user_id}"
    try:
        keys = await redis_service.get(index_key)
        if isinstance(keys, list):
            for key in keys:
                await redis_service.delete(f"semantic_cache:{key}")
        await redis_service.delete(index_key)
    except Exception as exc:
        logger.warning("Response cache Redis cleanup failed for %s: %s", user_id, exc)

    try:
        await asyncio.to_thread(_chroma_delete_user_sync, user_id)
    except Exception as exc:
        logger.warning("Response cache Chroma cleanup failed for %s: %s", user_id, exc)

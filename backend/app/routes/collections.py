"""Reusable multi-tenant RAG Knowledge Collections CRUD endpoints."""

from datetime import datetime, timezone
from uuid import uuid4

from fastapi import APIRouter, Depends, HTTPException, Query
from pydantic import BaseModel, Field

from app.database import get_db
from app.routes.deps import get_current_user_id

router = APIRouter(prefix="/api/collections", tags=["collections"])


class CollectionCreateRequest(BaseModel):
    name: str = Field(..., min_length=1, max_length=64)
    file_ids: list[str] = Field(default_factory=list, max_length=50)


class CollectionUpdateRequest(BaseModel):
    name: str | None = Field(None, min_length=1, max_length=64)
    file_ids: list[str] | None = Field(None, max_length=50)


@router.post("")
async def create_collection(
    body: CollectionCreateRequest,
    current_user_id: str = Depends(get_current_user_id),
):
    db = await get_db()
    now = datetime.now(timezone.utc)
    doc = {
        "collection_id": str(uuid4()),
        "user_id": current_user_id,
        "name": body.name.strip(),
        "file_ids": list(dict.fromkeys(f.strip() for f in body.file_ids if f.strip())),
        "created_at": now,
        "updated_at": now,
    }
    await db.collections.insert_one(doc)
    doc.pop("_id", None)
    return {"status": "success", "collection": doc}


@router.get("")
async def list_collections(
    skip: int = Query(0, ge=0),
    limit: int = Query(50, ge=1, le=200),
    current_user_id: str = Depends(get_current_user_id),
):
    db = await get_db()
    items = []
    cursor = db.collections.find({"user_id": current_user_id}, {"_id": 0})
    if hasattr(cursor, "skip"):
        cursor = cursor.skip(skip)
    if hasattr(cursor, "limit"):
        cursor = cursor.limit(limit)
    async for doc in cursor:
        items.append(doc)
    return {"status": "success", "collections": items}


@router.patch("/{collection_id}")
async def update_collection(
    collection_id: str,
    body: CollectionUpdateRequest,
    current_user_id: str = Depends(get_current_user_id),
):
    db = await get_db()
    existing = await db.collections.find_one({"collection_id": collection_id})
    if not existing:
        raise HTTPException(status_code=404, detail="Collection not found.")
    if existing.get("user_id") != current_user_id:
        raise HTTPException(status_code=403, detail="Not authorized to modify this collection.")

    updates: dict = {"updated_at": datetime.now(timezone.utc)}
    if body.name is not None:
        updates["name"] = body.name.strip()
    if body.file_ids is not None:
        updates["file_ids"] = list(dict.fromkeys(f.strip() for f in body.file_ids if f.strip()))

    await db.collections.update_one({"collection_id": collection_id}, {"$set": updates})
    merged = {k: v for k, v in existing.items() if k != "_id"}
    merged.update(updates)
    return {"status": "success", "collection": merged}


@router.delete("/{collection_id}")
async def delete_collection(
    collection_id: str,
    current_user_id: str = Depends(get_current_user_id),
):
    db = await get_db()
    existing = await db.collections.find_one({"collection_id": collection_id})
    if not existing:
        raise HTTPException(status_code=404, detail="Collection not found.")
    if existing.get("user_id") != current_user_id:
        raise HTTPException(status_code=403, detail="Not authorized to delete this collection.")
    await db.collections.delete_one({"collection_id": collection_id})
    return {"status": "deleted", "collection_id": collection_id}

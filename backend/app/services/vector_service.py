import asyncio
import logging
from typing import Any, Dict, List
from uuid import uuid4

from app.services.chroma_client import get_chroma_client

logger = logging.getLogger(__name__)


class VectorService:
    """Semantic Memory & RAG Engine backed by the shared ChromaDB client."""

    def __init__(self):
        self.client = None
        self.collection = None
        try:
            self.client = get_chroma_client()
            if self.client is not None:
                self.collection = self.client.get_or_create_collection("code_genie_memory")
        except Exception as e:
            logger.warning(f"ChromaDB vector memory initialization failed (disabled): {e}")
            self.client = None
            self.collection = None

    async def index_message(self, chat_id: str, message: Dict[str, Any]):
        """Index a chat message for semantic retrieval with a unique vector ID."""
        if self.collection is None:
            return
        content = message.get("content", "")
        if not content:
            return

        msg_id = message.get("message_id") or message.get("id") or uuid4().hex
        try:
            await asyncio.to_thread(
                self.collection.upsert,
                documents=[content],
                metadatas=[{
                    "chat_id": chat_id,
                    "message_id": str(msg_id),
                    "role": message.get("role", "unknown"),
                }],
                ids=[f"msg_{chat_id}_{msg_id}"],
            )
        except Exception as e:
            logger.warning(f"Vector index_message failed: {e}")

    async def query_context(self, query: str, n_results: int = 5, chat_id: str | None = None) -> List[str]:
        """Retrieve relevant context for a given prompt, optionally scoped to a chat_id."""
        if self.collection is None:
            return []
        try:
            kwargs: Dict[str, Any] = {"query_texts": [query], "n_results": n_results}
            if chat_id:
                kwargs["where"] = {"chat_id": chat_id}
            results = await asyncio.to_thread(self.collection.query, **kwargs)
            docs = results.get("documents") or []
            return docs[0] if docs else []
        except Exception as e:
            logger.warning(f"Vector query_context failed: {e}")
            return []

    async def index_codebase(self, project_id: str, files: List[Dict[str, str]]):
        """Perform semantic indexing of an entire project codebase."""
        if self.collection is None or not files:
            return
        try:
            documents = [f["content"] for f in files]
            metadatas = [{"project_id": project_id, "path": f["path"]} for f in files]
            ids = [f"{project_id}_{f['path']}" for f in files]

            await asyncio.to_thread(
                self.collection.upsert,
                documents=documents,
                metadatas=metadatas,
                ids=ids,
            )
        except Exception as e:
            logger.warning(f"Vector index_codebase failed: {e}")

    async def delete_message_vectors(self, chat_id: str, message_ids: List[str]) -> None:
        """Remove vectors for specific edited or deleted messages."""
        if self.collection is None or not message_ids:
            return
        ids = [f"msg_{chat_id}_{mid}" for mid in message_ids if mid]
        if not ids:
            return
        try:
            await asyncio.to_thread(self.collection.delete, ids=ids)
        except Exception as e:
            logger.warning(f"Vector delete_message_vectors failed: {e}")

    async def delete_chat_vectors(self, chat_id: str) -> None:
        """Remove all message vectors belonging to a chat."""
        if self.collection is None:
            return
        try:
            await asyncio.to_thread(self.collection.delete, where={"chat_id": chat_id})
        except Exception as e:
            logger.warning(f"Vector delete_chat_vectors failed: {e}")

    async def delete_user_vectors(self, chat_ids: List[str]) -> None:
        """Remove all message vectors across a user's chats."""
        for cid in chat_ids:
            await self.delete_chat_vectors(cid)


vector_service = VectorService()

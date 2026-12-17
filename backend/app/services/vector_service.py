import logging
import os
from typing import List, Dict, Any
from urllib.parse import urlparse
from app.config import get_settings

try:
    import chromadb
    from chromadb.config import Settings
except ImportError:
    chromadb = None
    Settings = None

logger = logging.getLogger(__name__)


class VectorService:
    """Semantic Memory & RAG Engine (ChromaDB, local PersistentClient by default)."""

    def __init__(self):
        settings = get_settings()
        self.client = None
        self.collection = None
        if chromadb is None or Settings is None:
            logger.warning("ChromaDB is not installed. Semantic memory is disabled.")
            return

        try:
            if settings.CHROMADB_URL:
                parsed = urlparse(settings.CHROMADB_URL)
                self.client = chromadb.HttpClient(
                    host=parsed.hostname or "localhost",
                    port=parsed.port or 8001,
                    settings=Settings(allow_reset=True, anonymized_telemetry=False),
                )
            else:
                db_path = os.path.join(settings.ARTIFACTS_PATH, "chroma_db")
                os.makedirs(db_path, exist_ok=True)
                self.client = chromadb.PersistentClient(
                    path=db_path,
                    settings=Settings(allow_reset=True, anonymized_telemetry=False),
                )
            self.collection = self.client.get_or_create_collection("code_genie_memory")
        except Exception as e:
            logger.warning(f"ChromaDB vector memory initialization failed (disabled): {e}")
            self.client = None
            self.collection = None

    async def index_message(self, chat_id: str, message: Dict[str, Any]):
        """Index a chat message for semantic retrieval."""
        if self.collection is None:
            return
        content = message.get("content", "")
        if not content:
            return

        try:
            self.collection.upsert(
                documents=[content],
                metadatas=[{"chat_id": chat_id, "role": message.get("role", "unknown")}],
                ids=[f"msg_{chat_id}_{message.get('id', 'temp')}"],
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
            results = self.collection.query(**kwargs)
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

            self.collection.upsert(
                documents=documents,
                metadatas=metadatas,
                ids=ids,
            )
        except Exception as e:
            logger.warning(f"Vector index_codebase failed: {e}")


vector_service = VectorService()

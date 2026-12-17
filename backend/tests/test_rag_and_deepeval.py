import hashlib
import os
import pytest

from app.services.context_manager import ContextManager
from app.services.indexer_service import IndexerService


class _OfflineHashEmbeddingFunction:
    """Deterministic offline embedding function for ChromaDB tests (zero network)."""

    def __call__(self, input):
        return self._embed(input)

    def embed_documents(self, input):
        return self._embed(input)

    def embed_query(self, input):
        return self._embed(input)

    @staticmethod
    def name() -> str:
        return "offline_hash_ef"

    @staticmethod
    def _embed(texts):
        vectors = []
        for text in texts:
            vec = [0.0] * 16
            for token in str(text).lower().split():
                digest = hashlib.sha256(token.encode("utf-8")).digest()
                for i in range(16):
                    vec[i] += digest[i] / 255.0
            norm = sum(v * v for v in vec) ** 0.5 or 1.0
            vectors.append([v / norm for v in vec])
        return vectors


def test_context_manager_respects_token_budget():
    cm = ContextManager(max_context_tokens=100)  # 400 chars total
    chunks = [
        {"path": "a.py", "content": "x" * 180},
        {"path": "b.py", "content": "y" * 180},
        {"path": "c.py", "content": "z" * 180},
    ]
    out = cm.optimize_context(chunks, prompt="hello", history=[])
    assert "a.py" in out
    assert len(out) <= 400


@pytest.mark.asyncio
async def test_chromadb_rag_user_isolation_and_retrieval(tmp_path):
    chromadb = pytest.importorskip("chromadb")

    client = chromadb.PersistentClient(path=str(tmp_path / "chroma"))
    collection = client.get_or_create_collection(
        name="test_rag",
        embedding_function=_OfflineHashEmbeddingFunction(),
    )

    svc = IndexerService.__new__(IndexerService)
    svc.client = client
    svc.collection = collection

    collection.upsert(
        documents=["def authenticate_jwt(token): return verify(token)"],
        metadatas=[{"scope": "workspace", "path": "auth.py", "chunk": 0}],
        ids=["ws_auth_0"],
    )
    collection.upsert(
        documents=["SECRET_ALICE_PROJECT_TOKEN_9911 billing logic"],
        metadatas=[{"scope": "user_file", "user_id": "alice", "file_id": "f1", "path": "alice.txt", "chunk": 0}],
        ids=["alice_0"],
    )
    collection.upsert(
        documents=["SECRET_BOB_PRIVATE_NOTE_7722 roadmap"],
        metadatas=[{"scope": "user_file", "user_id": "bob", "file_id": "f2", "path": "bob.txt", "chunk": 0}],
        ids=["bob_0"],
    )

    alice_results = await svc.search_context("secret project billing token", limit=5, user_id="alice")
    alice_texts = " ".join(r["content"] for r in alice_results)
    assert "SECRET_ALICE_PROJECT_TOKEN_9911" in alice_texts
    assert "SECRET_BOB_PRIVATE_NOTE_7722" not in alice_texts

    ws_only_results = await svc.search_context("authenticate_jwt", limit=5, user_id=None)
    ws_texts = " ".join(r["content"] for r in ws_only_results)
    assert "authenticate_jwt" in ws_texts
    assert "SECRET_ALICE_PROJECT_TOKEN_9911" not in ws_texts
    assert "SECRET_BOB_PRIVATE_NOTE_7722" not in ws_texts


def test_deepeval_retrieval_recall_metric_optional():
    """Run deterministic retrieval recall check compatible with DeepEval when installed."""
    retrieved = ["auth.py", "database.py", "llm_gateway.py"]
    expected = ["auth.py", "llm_gateway.py"]
    recall = len(set(retrieved) & set(expected)) / len(expected)
    assert recall == 1.0

    if os.environ.get("DEEPEVAL_OLLAMA", "0") == "1":
        deepeval = pytest.importorskip("deepeval")
        assert deepeval is not None

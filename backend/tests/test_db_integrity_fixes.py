import asyncio
from unittest.mock import AsyncMock

import pytest

from app.services import chroma_client, vector_service as vs_mod
from app.services.indexer_service import IndexerService
from app.services.llm_gateway import STREAM_CANCEL_CHANNEL, active_streams, cancel_stream
from test_rag_and_deepeval import _OfflineHashEmbeddingFunction


def test_chroma_client_returns_singleton_for_local(monkeypatch, tmp_path):
    monkeypatch.setattr(chroma_client, "_client", None)
    monkeypatch.setattr(chroma_client, "_initialized", False)

    class _FakeSettings:
        CHROMADB_URL = "local"
        ARTIFACTS_PATH = str(tmp_path)

    monkeypatch.setattr(chroma_client, "get_settings", lambda: _FakeSettings())
    c1 = chroma_client.get_chroma_client()
    c2 = chroma_client.get_chroma_client()
    assert c1 is not None
    assert c1 is c2


@pytest.mark.asyncio
async def test_vector_service_unique_ids_and_deletes(tmp_path):
    chromadb = pytest.importorskip("chromadb")
    client = chromadb.PersistentClient(path=str(tmp_path / "vec_db"))
    col = client.get_or_create_collection(
        name="test_vec",
        embedding_function=_OfflineHashEmbeddingFunction(),
    )

    svc = vs_mod.VectorService.__new__(vs_mod.VectorService)
    svc.client = client
    svc.collection = col

    # Two messages without explicit id must NOT collide on msg_{chat}_temp
    await svc.index_message("c1", {"role": "user", "content": "first unique message"})
    await svc.index_message("c1", {"role": "ai", "content": "second unique message"})
    assert col.count() == 2

    # Explicit IDs can be purged cleanly
    await svc.index_message("c1", {"message_id": "m_del", "role": "user", "content": "to delete"})
    assert col.count() == 3
    await svc.delete_message_vectors("c1", ["m_del"])
    assert col.count() == 2

    # Chat-level purge removes remaining vectors for c1
    await svc.delete_chat_vectors("c1")
    assert col.count() == 0


@pytest.mark.asyncio
async def test_indexer_multi_tenant_filter_and_delete(tmp_path):
    chromadb = pytest.importorskip("chromadb")
    client = chromadb.PersistentClient(path=str(tmp_path / "idx_db"))
    col = client.get_or_create_collection(
        name="test_idx",
        embedding_function=_OfflineHashEmbeddingFunction(),
    )

    svc = IndexerService.__new__(IndexerService)
    svc.client = client
    svc.collection = col

    col.upsert(
        documents=["shared workspace helper"],
        metadatas=[{"scope": "workspace", "path": "shared.py"}],
        ids=["ws_1"],
    )
    col.upsert(
        documents=["alice private file"],
        metadatas=[{"scope": "user_file", "user_id": "alice", "file_id": "f1", "path": "a.py"}],
        ids=["alice_1"],
    )

    only_alice = await svc.search_context("helper private file", limit=5, user_id="alice", include_workspace=False)
    texts = " ".join(r["content"] for r in only_alice)
    assert "alice private file" in texts
    assert "shared workspace helper" not in texts

    await svc.delete_user_file_vectors("alice")
    after = await svc.search_context("alice private file", limit=5, user_id="alice", include_workspace=False)
    assert after == []


@pytest.mark.asyncio
async def test_cancel_stream_local_and_redis_publish(monkeypatch):
    from app.services import redis_service as rs_mod

    ev = asyncio.Event()
    active_streams["chat_cancel_test"] = ev
    pub_mock = AsyncMock()
    monkeypatch.setattr(rs_mod.redis_service, "_redis", object())
    monkeypatch.setattr(rs_mod.redis_service, "publish", pub_mock)

    try:
        hit = await cancel_stream("chat_cancel_test")
        assert hit is True
        assert ev.is_set() is True
        pub_mock.assert_awaited_once_with(
            STREAM_CANCEL_CHANNEL,
            {"type": "stream_cancel", "chat_id": "chat_cancel_test"},
        )
    finally:
        active_streams.pop("chat_cancel_test", None)


@pytest.mark.asyncio
async def test_delete_chat_soft_deletes_messages_and_purges_vectors(monkeypatch):
    from app.services import chat_service

    class _FakeRes:
        deleted_count = 1

    class _FakeChats:
        async def delete_one(self, query):
            return _FakeRes()

    updated = {}

    class _FakeMessages:
        async def update_many(self, query, update):
            updated["query"] = query
            updated["update"] = update

    class _FakeDB:
        chats = _FakeChats()
        messages = _FakeMessages()

    purge_mock = AsyncMock()
    monkeypatch.setattr(chat_service, "get_database", lambda: _FakeDB())
    monkeypatch.setattr(vs_mod.vector_service, "delete_chat_vectors", purge_mock)

    ok = await chat_service.delete_chat("c_soft")
    assert ok is True
    assert updated["query"]["chat_id"] == "c_soft"
    assert updated["update"]["$set"]["deleted"] is True
    purge_mock.assert_awaited_once_with("c_soft")

import json
import logging
import math
import pytest

from app.services import llm_gateway, semantic_cache


class _FakeRedis:
    def __init__(self):
        self.store: dict[str, str] = {}
        self.fail = False

    async def get(self, key: str):
        if self.fail:
            raise RuntimeError("redis down")
        raw = self.store.get(key)
        return json.loads(raw) if raw is not None else None

    async def set(self, key: str, value, expire_seconds: int = 3600):
        if self.fail:
            raise RuntimeError("redis down")
        self.store[key] = json.dumps(value)

    async def delete(self, key: str):
        if self.fail:
            raise RuntimeError("redis down")
        self.store.pop(key, None)

    async def get_semantic(self, prompt_hash: str):
        return await self.get(f"semantic_cache:{prompt_hash}")

    async def set_semantic(self, prompt_hash: str, answer: str, ttl: int = 86400):
        await self.set(f"semantic_cache:{prompt_hash}", answer, expire_seconds=ttl)


def _bow_embed(text: str) -> list[float]:
    """Deterministic unit bag-of-words embedding distinguishing ascending vs descending."""
    vocab = ["sort", "ascending", "descending", "list", "python", "reverse", "numbers", "bubble"]
    tokens = text.lower().split()
    vec = [float(tokens.count(w)) for w in vocab]
    norm = math.sqrt(sum(v * v for v in vec)) or 1.0
    return [v / norm for v in vec]


def _cosine_distance(a: list[float], b: list[float]) -> float:
    dot = sum(x * y for x, y in zip(a, b))
    return 1.0 - dot


class _FakeChromaCollection:
    def __init__(self):
        self.rows: dict[str, dict] = {}
        self.fail = False

    def upsert(self, ids, documents, metadatas):
        if self.fail:
            raise RuntimeError("chroma down")
        for doc_id, doc, meta in zip(ids, documents, metadatas):
            self.rows[doc_id] = {
                "document": doc,
                "embedding": _bow_embed(doc),
                "metadata": dict(meta),
            }

    def query(self, query_texts, n_results=1, where=None, include=None):
        if self.fail:
            raise RuntimeError("chroma down")
        clauses = (where or {}).get("$and", [])
        filters = {}
        for c in clauses:
            filters.update(c)
        q_emb = _bow_embed(query_texts[0])
        candidates = []
        for row in self.rows.values():
            meta = row["metadata"]
            if all(meta.get(k) == v for k, v in filters.items()):
                candidates.append((_cosine_distance(q_emb, row["embedding"]), meta))
        candidates.sort(key=lambda item: item[0])
        top = candidates[:n_results]
        return {
            "metadatas": [[m for _, m in top]],
            "distances": [[d for d, _ in top]],
        }

    def delete(self, where=None):
        if self.fail:
            raise RuntimeError("chroma down")
        uid = (where or {}).get("user_id")
        self.rows = {k: v for k, v in self.rows.items() if v["metadata"].get("user_id") != uid}


async def _collect_events(gen):
    events = []
    async for ev in gen:
        data = json.loads(ev.data) if isinstance(ev.data, str) else ev.data
        events.append(data)
    return events


def _patch_env(monkeypatch):
    fake_redis = _FakeRedis()
    fake_collection = _FakeChromaCollection()
    saved_messages: list[dict] = []
    provider_calls: list[str] = []

    monkeypatch.setattr(semantic_cache, "redis_service", fake_redis)
    monkeypatch.setattr(semantic_cache, "_get_collection", lambda: fake_collection)

    async def _fake_resolve(user_id, chat_id):
        return {"temperature": 0.2, "max_tokens": 512, "memory_persist": False, "rag_context": True}

    async def _fake_save_message(**kwargs):
        msg_id = f"msg-{len(saved_messages) + 1}"
        saved_messages.append({"message_id": msg_id, **kwargs})
        return msg_id

    async def _fake_stream_generate(contents, **kwargs):
        prompt = str(contents)
        provider_calls.append(prompt)
        yield "def sort_items(xs):\n"
        yield "    return sorted(xs)"

    from app.services import pg_settings

    monkeypatch.setattr(pg_settings, "resolve_active_configuration", _fake_resolve)
    monkeypatch.setattr(llm_gateway.chat_service, "save_message", _fake_save_message)
    monkeypatch.setattr(llm_gateway.gemini_service, "stream_generate", _fake_stream_generate)

    # Bypass local router so tests always hit mocked gemini_service deterministically.
    monkeypatch.setattr(
        llm_gateway.task_router,
        "route",
        lambda *a, **kw: type("D", (), {"target": "cloud", "reason": "test"})(),
    )

    return fake_redis, fake_collection, saved_messages, provider_calls


@pytest.mark.asyncio
async def test_repeat_in_new_chat_hits_cache_with_zero_provider_calls(monkeypatch, caplog):
    _, _, saved, calls = _patch_env(monkeypatch)
    caplog.set_level(logging.INFO, logger=semantic_cache.__name__)

    # 1st chat -> miss, calls provider, stores answer
    e1 = await _collect_events(
        llm_gateway.stream_with_failover(
            provider="gemini",
            model_name="gemini-2.5-flash",
            prompt_text="SYSTEM\nSort ascending list python",
            history=[],
            current_user_id="user-1",
            chat_id="chat-1",
            msg_type="generate",
            language="python",
            raw_prompt="Sort ascending list python",
            force_cloud=True,
        )
    )
    assert len(calls) == 1
    assert e1[-1]["done"] is True
    assert e1[-1].get("cached") is not True

    # 2nd NEW chat, normalized spacing/case -> exact HIT, zero provider calls
    e2 = await _collect_events(
        llm_gateway.stream_with_failover(
            provider="gemini",
            model_name="gemini-2.5-flash",
            prompt_text="SYSTEM\n  sort   ASCENDING list python  ",
            history=[],
            current_user_id="user-1",
            chat_id="chat-2",
            msg_type="generate",
            language="python",
            raw_prompt="  sort   ASCENDING list python  ",
            force_cloud=True,
        )
    )
    assert len(calls) == 1  # zero extra provider calls!
    assert e2[-1]["done"] is True
    assert e2[-1]["cached"] is True
    assert e2[-1]["chat_id"] == "chat-2"
    assert e2[-1]["message_id"] == saved[-1]["message_id"]
    assert e2[-1]["model_name"] == "gemini-2.5-flash"
    assert "sort_items" in "".join(ev.get("text", "") for ev in e2)

    # Logs must NOT contain prompt text
    joined_logs = " ".join(r.getMessage() for r in caplog.records).lower()
    assert "ascending" not in joined_logs
    assert "hit" in joined_logs and "miss" in joined_logs


@pytest.mark.asyncio
async def test_other_user_gets_cache_miss(monkeypatch):
    _, _, _, calls = _patch_env(monkeypatch)

    await _collect_events(
        llm_gateway.stream_with_failover(
            provider="gemini",
            model_name="gemini-2.5-flash",
            prompt_text="SYSTEM\nsort ascending list python",
            history=[],
            current_user_id="user-A",
            chat_id="chat-A",
            msg_type="generate",
            language="python",
            raw_prompt="sort ascending list python",
            force_cloud=True,
        )
    )
    assert len(calls) == 1

    e_other = await _collect_events(
        llm_gateway.stream_with_failover(
            provider="gemini",
            model_name="gemini-2.5-flash",
            prompt_text="SYSTEM\nsort ascending list python",
            history=[],
            current_user_id="user-B",
            chat_id="chat-B",
            msg_type="generate",
            language="python",
            raw_prompt="sort ascending list python",
            force_cloud=True,
        )
    )
    assert len(calls) == 2
    assert e_other[-1].get("cached") is not True


@pytest.mark.asyncio
async def test_sort_ascending_does_not_match_sort_descending(monkeypatch):
    _, _, _, calls = _patch_env(monkeypatch)

    await _collect_events(
        llm_gateway.stream_with_failover(
            provider="gemini",
            model_name="gemini-2.5-flash",
            prompt_text="SYSTEM\nsort ascending",
            history=[],
            current_user_id="user-1",
            chat_id="chat-1",
            msg_type="generate",
            language="python",
            raw_prompt="sort ascending",
            force_cloud=True,
        )
    )
    assert len(calls) == 1

    e_desc = await _collect_events(
        llm_gateway.stream_with_failover(
            provider="gemini",
            model_name="gemini-2.5-flash",
            prompt_text="SYSTEM\nsort descending",
            history=[],
            current_user_id="user-1",
            chat_id="chat-2",
            msg_type="generate",
            language="python",
            raw_prompt="sort descending",
            force_cloud=True,
        )
    )
    assert len(calls) == 2
    assert e_desc[-1].get("cached") is not True


@pytest.mark.asyncio
async def test_bypass_cache_calls_provider(monkeypatch):
    _, _, _, calls = _patch_env(monkeypatch)

    for cid, bypass in (("chat-1", False), ("chat-2", True)):
        ev = await _collect_events(
            llm_gateway.stream_with_failover(
                provider="gemini",
                model_name="gemini-2.5-flash",
                prompt_text="SYSTEM\nsort ascending list",
                history=[],
                current_user_id="user-1",
                chat_id=cid,
                msg_type="generate",
                language="python",
                raw_prompt="sort ascending list",
                force_cloud=True,
                bypass_cache=bypass,
            )
        )
        assert ev[-1].get("cached") is not True
    assert len(calls) == 2


@pytest.mark.asyncio
async def test_backend_outage_falls_back_gracefully_and_user_delete(monkeypatch):
    fake_redis, fake_col, _, calls = _patch_env(monkeypatch)

    # Seed an entry for user-1 and user-2
    await semantic_cache.store(
        normalized_prompt="hello",
        scope_hash="s1",
        user_id="user-1",
        answer="hi 1",
        model_name="m",
    )
    await semantic_cache.store(
        normalized_prompt="hello",
        scope_hash="s2",
        user_id="user-2",
        answer="hi 2",
        model_name="m",
    )
    await semantic_cache.delete_user_entries("user-1")
    assert await semantic_cache.lookup(normalized_prompt="hello", scope_hash="s1", user_id="user-1") is None
    assert await semantic_cache.lookup(normalized_prompt="hello", scope_hash="s2", user_id="user-2") is not None

    # Simulate total Redis + Chroma outage -> falls back to provider cleanly
    fake_redis.fail = True
    fake_col.fail = True
    ev = await _collect_events(
        llm_gateway.stream_with_failover(
            provider="gemini",
            model_name="gemini-2.5-flash",
            prompt_text="SYSTEM\nhello",
            history=[],
            current_user_id="user-2",
            chat_id="chat-outage",
            msg_type="generate",
            language="python",
            raw_prompt="hello",
            force_cloud=True,
        )
    )
    assert len(calls) == 1
    assert ev[-1]["done"] is True
    assert "error" not in ev[-1]


def test_eligibility_rules():
    base = dict(cache_enabled=True, is_first_message=True, msg_type="generate", raw_prompt="hello")
    assert semantic_cache.is_cache_eligible(**base) is True
    assert semantic_cache.is_cache_eligible(**{**base, "cache_enabled": False}) is False
    assert semantic_cache.is_cache_eligible(**{**base, "is_first_message": False}) is False
    assert semantic_cache.is_cache_eligible(**{**base, "msg_type": "debug"}) is False
    assert semantic_cache.is_cache_eligible(**{**base, "file_ids": ["f1"]}) is False
    assert semantic_cache.is_cache_eligible(**{**base, "code": "x=1"}) is False
    assert semantic_cache.is_cache_eligible(**{**base, "error": "boom"}) is False
    assert semantic_cache.is_cache_eligible(**{**base, "web_search": True}) is False
    assert semantic_cache.is_cache_eligible(**{**base, "deep_mode": True}) is False
    assert semantic_cache.is_cache_eligible(**{**base, "plan_mode": True}) is False
    assert semantic_cache.is_cache_eligible(**{**base, "bypass_cache": True}) is False

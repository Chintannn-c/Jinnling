import asyncio
import json
import time

import pytest

from app.services import llm_gateway, openrouter_service
from app.services.openai_compat import sanitize_openai_messages
from app.services.task_engine import TaskEngine, TaskState


def test_sanitize_openai_messages_maps_ai_and_unknown_roles():
    out = sanitize_openai_messages([
        {"role": "ai", "content": "hi"},
        {"role": "tool_weird", "content": 123},
        {"role": "system", "content": "sys"},
    ])
    assert out == [
        {"role": "assistant", "content": "hi"},
        {"role": "user", "content": "123"},
        {"role": "system", "content": "sys"},
    ]


def test_openrouter_free_model_list_deduplicated_and_blocks_paid():
    assert len(openrouter_service.FREE_MODELS) == len(set(openrouter_service.FREE_MODELS))
    assert openrouter_service.validate_free_model("meta-llama/llama-3.3-70b-instruct:free") is True
    with pytest.raises(ValueError, match="FREE"):
        openrouter_service.validate_free_model("openai/gpt-4o")


@pytest.mark.asyncio
async def test_resume_stream_tails_live_chunks_from_index(monkeypatch):
    from app.routes import chat as chat_route
    from app.services import chat_service

    async def _is_owner(chat_id: str, user_id: str) -> bool:
        return True

    monkeypatch.setattr(chat_service, "is_chat_owner", _is_owner)

    cid = "chat_live_tail_test"
    llm_gateway.active_streams[cid] = asyncio.Event()
    llm_gateway.stream_buffers[cid] = ["c0", "c1"]
    llm_gateway.stream_conditions[cid] = asyncio.Condition()

    resp = await chat_route.resume_stream(chat_id=cid, from_index=1, current_user_id="u1")

    async def _produce():
        await asyncio.sleep(0.05)
        await llm_gateway._append_stream_chunk(cid, "c2")
        await asyncio.sleep(0.05)
        llm_gateway.active_streams.pop(cid, None)
        await llm_gateway._notify_stream_listeners(cid)

    producer = asyncio.create_task(_produce())
    events = []
    async for ev in resp.body_iterator:
        raw = ev.data if hasattr(ev, "data") else ev
        if isinstance(raw, (bytes, bytearray)):
            raw = raw.decode("utf-8")
        text = str(raw).strip()
        if text.startswith("data:"):
            events.append(json.loads(text[5:].strip()))
        elif text.startswith("{"):
            events.append(json.loads(text))
    await producer

    llm_gateway.stream_buffers.pop(cid, None)
    llm_gateway.stream_conditions.pop(cid, None)

    texts = [e.get("text") for e in events if e.get("text")]
    assert texts == ["c1", "c2"]
    assert events[-1]["done"] is True


class _FakeTasksCol:
    def __init__(self, initial=None):
        self.docs = {d["task_id"]: dict(d) for d in (initial or [])}

    async def update_one(self, query, update, upsert=False):
        tid = query["task_id"]
        self.docs[tid] = dict(update.get("$set", {}))

    async def update_many(self, query, update):
        excluded = set(query.get("state", {}).get("$nin", []))
        changed = 0
        for doc in self.docs.values():
            if doc.get("state") not in excluded:
                doc.update(update.get("$set", {}))
                changed += 1
        return type("Res", (), {"modified_count": changed})()


class _FakeDB:
    def __init__(self, initial=None):
        self.tasks = _FakeTasksCol(initial)


@pytest.mark.asyncio
async def test_task_engine_recovers_interrupted_and_prunes_finished():
    db = _FakeDB([
        {"task_id": "t_stuck", "state": TaskState.INDEXING, "updated_at": time.time()},
        {"task_id": "t_done", "state": TaskState.COMPLETED, "updated_at": time.time() - 5000},
    ])
    eng = TaskEngine(db=db)
    recovered = await eng.recover_interrupted_tasks()
    assert recovered == 1
    assert db.tasks.docs["t_stuck"]["state"] == TaskState.FAILED
    assert db.tasks.docs["t_done"]["state"] == TaskState.COMPLETED

    now = time.time()
    eng.active_tasks["old_done"] = {"state": TaskState.COMPLETED, "updated_at": now - 2000}
    eng.active_tasks["recent_done"] = {"state": TaskState.COMPLETED, "updated_at": now - 60}
    eng.active_tasks["running"] = {"state": TaskState.INDEXING, "updated_at": now - 5000}
    pruned = eng.prune_finished_tasks(now=now, ttl_s=1800)
    assert pruned == 1
    assert "old_done" not in eng.active_tasks
    assert "recent_done" in eng.active_tasks
    assert "running" in eng.active_tasks

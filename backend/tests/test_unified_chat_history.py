import json
import os

import pytest

from app.services import agent_tools_service, chat_service
from app.services.plan_build_service import PlanBuildService
from test_auth_and_db import _FakeCollection, _FakeDB


class _UnifiedChatFakeDB(_FakeDB):
    def __init__(self):
        super().__init__()
        self.chats = _FakeCollection()
        self.messages = _FakeCollection()
        self.plans = _FakeCollection()
        self.plan_events = _FakeCollection()


@pytest.mark.asyncio
async def test_single_conversation_holds_normal_web_deep_and_plan_with_one_sidebar_entry(
    tmp_path, monkeypatch
):
    fake_db = _UnifiedChatFakeDB()
    monkeypatch.setattr(chat_service, "get_database", lambda: fake_db)
    monkeypatch.setattr(agent_tools_service.agent_tools, "workspace_root", str(tmp_path / "ws"))
    os.makedirs(str(tmp_path / "ws"), exist_ok=True)

    user_id = "u_unified"

    # 1. Normal message creates the ONLY chat entry with title from first message
    chat_id = await chat_service.ensure_chat(user_id, None, "My Unified Chat Topic")
    await chat_service.save_message(
        chat_id=chat_id, role="user", content="My Unified Chat Topic",
        current_user_id=user_id, modes=[],
    )
    await chat_service.save_message(
        chat_id=chat_id, role="ai", content="Normal reply",
        current_user_id=user_id, modes=[],
    )

    # 2. Web mode reuses same chat_id, title unchanged
    same_id_web = await chat_service.ensure_chat(user_id, chat_id, "Latest FastAPI news")
    assert same_id_web == chat_id
    await chat_service.save_message(
        chat_id=chat_id, role="user", content="Latest FastAPI news",
        current_user_id=user_id, modes=["web"],
    )
    await chat_service.save_message(
        chat_id=chat_id, role="ai", content="FastAPI reply [1](https://fastapi.tiangolo.com)",
        current_user_id=user_id, modes=["web"],
        sources=[{"index": 1, "title": "FastAPI", "url": "https://fastapi.tiangolo.com"}],
    )

    # 3. Deep mode reuses same chat_id, saves role statuses
    same_id_deep = await chat_service.ensure_chat(user_id, chat_id, "Design architecture")
    assert same_id_deep == chat_id
    await chat_service.save_message(
        chat_id=chat_id, role="user", content="Design architecture",
        current_user_id=user_id, modes=["deep"],
    )
    await chat_service.save_message(
        chat_id=chat_id, role="ai", content="Merged architecture reply",
        current_user_id=user_id, modes=["deep"],
        agent_statuses=[
            {"role": "coder", "state": "done"},
            {"role": "auditor", "state": "failed", "error": "timeout"},
        ],
    )

    # 4. Plan mode reuses same chat_id, saves draft plan INSIDE assistant message
    same_id_plan = await chat_service.ensure_chat(user_id, chat_id, "Build hello script")
    assert same_id_plan == chat_id
    plan_doc = {
        "id": "plan_uni_1",
        "run_id": "run_uni_1",
        "chat_id": chat_id,
        "title": "Hello Script",
        "goal": "Build hello script",
        "run_state": "draft",
        "steps": [
            {"id": "s1", "title": "Create hello.py", "role": "coder", "depends_on": [], "status": "pending"},
        ],
        "files": [],
    }
    await chat_service.save_message(
        chat_id=chat_id, role="user", content="Build hello script",
        current_user_id=user_id, modes=["plan"],
    )
    plan_msg_id = await chat_service.save_message(
        chat_id=chat_id, role="ai", content="Plan: Hello Script",
        current_user_id=user_id, modes=["plan"],
        plan_id=plan_doc["id"], plan=plan_doc,
    )
    plan_doc["assistant_message_id"] = plan_msg_id
    await fake_db.plans.insert_one(dict(plan_doc))

    # 5. Running the plan updates THAT SAME assistant message in place
    svc = PlanBuildService()

    async def _exec(doc, step, prev, existing):
        return json.dumps({
            "approach": "Write hello.py",
            "summary": "Created hello.py",
            "files": [{"path": "hello.py", "content": "print('hello')\n"}],
        })

    await svc.run_plan(
        user_id=user_id,
        plan_id=plan_doc["id"],
        plan_data=plan_doc,
        db=fake_db,
        step_executor=_exec,
        docker_available=False,
    )

    # 6. Refresh simulation: ONLY ONE chat entry, original title preserved,
    #    all 8 messages in exact chronological order with full metadata intact!
    assert len(fake_db.chats.docs) == 1
    assert fake_db.chats.docs[0]["title"] == "My Unified Chat Topic"
    assert len(fake_db.messages.docs) == 8

    ordered = sorted(fake_db.messages.docs, key=lambda m: m["timestamp"])
    assert ordered[0]["content"] == "My Unified Chat Topic"
    assert ordered[3]["modes"] == ["web"]
    assert ordered[3]["sources"][0]["url"] == "https://fastapi.tiangolo.com"
    assert ordered[5]["modes"] == ["deep"]
    assert ordered[5]["agent_statuses"][0]["role"] == "coder"
    assert ordered[7]["message_id"] == plan_msg_id
    assert ordered[7]["plan_id"] == "plan_uni_1"
    assert ordered[7]["plan"]["run_state"] == "completed"
    assert ordered[7]["plan"]["files"][0]["path"] == "hello.py"

    # Regression: FastAPI response model PaginatedMessages / MessageItem must NOT strip metadata
    from app.models.responses import PaginatedMessages

    payload = PaginatedMessages(
        messages=ordered,
        total=len(ordered),
        page=1,
        limit=50,
        has_more=False,
    ).model_dump()
    assert payload["messages"][3]["modes"] == ["web"]
    assert payload["messages"][3]["sources"][0]["url"] == "https://fastapi.tiangolo.com"
    assert payload["messages"][5]["modes"] == ["deep"]
    assert payload["messages"][5]["agent_statuses"][0]["role"] == "coder"
    assert payload["messages"][7]["plan_id"] == "plan_uni_1"
    assert payload["messages"][7]["plan"]["run_state"] == "completed"
    assert payload["messages"][7]["plan"]["files"][0]["path"] == "hello.py"


@pytest.mark.asyncio
async def test_first_message_in_plan_mode_creates_exactly_one_chat(monkeypatch):
    fake_db = _UnifiedChatFakeDB()
    monkeypatch.setattr(chat_service, "get_database", lambda: fake_db)

    cid = await chat_service.ensure_chat("u_plan_first", None, "Build todo API")
    assert len(fake_db.chats.docs) == 1
    assert fake_db.chats.docs[0]["title"] == "Build todo API"

    # Follow-up in Deep mode keeps same conversation and original title
    cid2 = await chat_service.ensure_chat("u_plan_first", cid, "Switch to deep mode")
    assert cid2 == cid
    assert len(fake_db.chats.docs) == 1
    assert fake_db.chats.docs[0]["title"] == "Build todo API"

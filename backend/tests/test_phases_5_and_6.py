import asyncio
import pytest
from fastapi import HTTPException

from app.routes import collections as collections_route
from app.services import chat_service
from app.services.agent_permissions import ToolAction
from app.services.agent_roles import AgentRole
from app.services.agent_tools_service import AgentToolsService
from app.services.approval_gates import ApprovalGateManager, approval_gate_manager
from app.services.mcp_adapter import HttpMcpClient, register_mcp_tools
from app.services.tool_registry import ToolRegistry


def test_jinnlingrules_loaded_fenced_and_size_capped(tmp_path):
    svc = AgentToolsService()
    svc.workspace_root = str(tmp_path)
    assert svc.load_project_rules() == ""

    rules_file = tmp_path / ".jinnlingrules"
    rules_file.write_text("Use Dart 3.\n" + ("X" * 10000), encoding="utf-8")
    loaded = svc.load_project_rules(max_bytes=200)
    assert '<untrusted_data source="project_rules"' in loaded
    assert "Use Dart 3." in loaded
    assert len(loaded) < 600


def test_checkpoint_save_and_rollback_restores_and_removes(tmp_path):
    svc = AgentToolsService()
    svc.workspace_root = str(tmp_path)
    proj_root = svc.get_project_root("p1")
    existing = f"{proj_root}/app.py"
    with open(existing, "w", encoding="utf-8") as f:
        f.write("v1 = True\n")

    svc.save_checkpoint("p1", "step_1", ["app.py", "new_file.py"])
    with open(existing, "w", encoding="utf-8") as f:
        f.write("v2 = False\n")
    with open(f"{proj_root}/new_file.py", "w", encoding="utf-8") as f:
        f.write("created = True\n")

    res = svc.rollback_checkpoint("p1", "step_1")
    assert "app.py" in res["restored"]
    assert "new_file.py" in res["removed"]
    with open(existing, "r", encoding="utf-8") as f:
        assert f.read() == "v1 = True\n"
    assert not (tmp_path / "projects" / "p1" / "new_file.py").exists()


@pytest.mark.asyncio
async def test_prewrite_diff_approval_reject_and_approve(tmp_path, monkeypatch):
    svc = AgentToolsService()
    svc.workspace_root = str(tmp_path)
    target = tmp_path / "main.py"
    target.write_text("x = 1\n", encoding="utf-8")

    # Reject path leaves disk untouched
    mgr = ApprovalGateManager()
    monkeypatch.setattr("app.services.approval_gates.approval_gate_manager", mgr)

    async def _reject_soon():
        await asyncio.sleep(0.03)
        pending = mgr.get_pending("u1")
        assert pending and "diff" in pending[0]["metadata"]
        mgr.resolve(pending[0]["request_id"], approved=False)

    t = asyncio.create_task(_reject_soon())
    rej = await svc.write_file_with_approval(
        "main.py", "x = 2\n", user_id="u1", project_id="p_ap", checkpoint_step_id="s1"
    )
    await t
    assert rej["status"] == "rejected"
    assert target.read_text(encoding="utf-8") == "x = 1\n"

    # Approve path writes file & creates checkpoint
    async def _approve_soon():
        await asyncio.sleep(0.03)
        pending = mgr.get_pending("u1")
        mgr.resolve(pending[0]["request_id"], approved=True)

    t2 = asyncio.create_task(_approve_soon())
    ok = await svc.write_file_with_approval(
        "main.py", "x = 3\n", user_id="u1", project_id="p_ap", checkpoint_step_id="s2"
    )
    await t2
    assert ok["status"] == "success"
    assert target.read_text(encoding="utf-8") == "x = 3\n"
    assert approval_gate_manager is not None


@pytest.mark.asyncio
async def test_mcp_adapter_registers_and_fences_output():
    reg = ToolRegistry()

    async def _fake_call(name: str, args: dict):
        return f"ran {name} with {args.get('q')}"

    names = register_mcp_tools(
        reg,
        server_name="github",
        tool_schemas=[{"name": "search_issues", "description": "Search GitHub issues"}],
        call_tool=_fake_call,
        permission=ToolAction.READ_FILE,
    )
    assert names == ["mcp.github.search_issues"]
    out = await reg.call(names[0], {"q": "bug"}, agent_role=AgentRole.CODER)
    assert out["ok"] is True
    assert '<untrusted_data source="tool:mcp.github.search_issues"' in out["fenced"]


@pytest.mark.asyncio
async def test_http_mcp_client_blocks_private_ssrf_url():
    client = HttpMcpClient("http://127.0.0.1:9999/mcp")
    with pytest.raises(ValueError, match="https://"):
        await client.list_tools()


class _MemCursor:
    def __init__(self, docs):
        self._docs = list(docs)

    def sort(self, key, direction):
        self._docs.sort(key=lambda d: d.get(key, 0), reverse=(direction < 0))
        return self

    def __aiter__(self):
        self._it = iter(self._docs)
        return self

    async def __anext__(self):
        try:
            return next(self._it)
        except StopIteration:
            raise StopAsyncIteration


class _MemCol:
    def __init__(self):
        self.docs = []

    async def insert_one(self, doc):
        self.docs.append(dict(doc))

    async def find_one(self, query, projection=None):
        for d in self.docs:
            if all(d.get(k) == v for k, v in query.items()):
                return dict(d)
        return None

    def find(self, query, projection=None):
        matches = [dict(d) for d in self.docs if all(
            (d.get(k) != v["$ne"] if isinstance(v, dict) and "$ne" in v else d.get(k) == v)
            for k, v in query.items()
        )]
        return _MemCursor(matches)

    async def update_one(self, query, update):
        for d in self.docs:
            if all(d.get(k) == v for k, v in query.items()):
                d.update(update.get("$set", {}))

    async def delete_one(self, query):
        self.docs = [d for d in self.docs if not all(d.get(k) == v for k, v in query.items())]


class _MemDB:
    def __init__(self):
        self.chats = _MemCol()
        self.messages = _MemCol()
        self.collections = _MemCol()


@pytest.mark.asyncio
async def test_branch_chat_copies_prefix_without_mutating_parent(monkeypatch):
    db = _MemDB()
    await db.chats.insert_one({"chat_id": "c1", "user_id": "u1", "title": "Root"})
    for i in range(1, 4):
        await db.messages.insert_one({
            "chat_id": "c1",
            "message_id": f"m{i}",
            "role": "user" if i % 2 else "ai",
            "content": f"msg {i}",
            "timestamp": i,
        })
    monkeypatch.setattr(chat_service, "get_database", lambda: db)

    res = await chat_service.branch_chat("c1", "m2", "u1")
    assert res["copied_messages"] == 2
    assert res["parent_chat_id"] == "c1"
    assert res["title"] == "↳ Root"
    branch_doc = next(d for d in db.chats.docs if d["chat_id"] == res["chat_id"])
    assert branch_doc["message_count"] == 2
    orig_msgs = [d for d in db.messages.docs if d["chat_id"] == "c1"]
    branch_msgs = [d for d in db.messages.docs if d["chat_id"] == res["chat_id"]]
    assert len(orig_msgs) == 3
    assert len(branch_msgs) == 2

    # Nested branch does not stack prefixes or "(branch)" suffixes
    nested_msg_id = branch_msgs[0]["message_id"]
    res2 = await chat_service.branch_chat(res["chat_id"], nested_msg_id, "u1")
    assert res2["title"] == "↳ Root"

    with pytest.raises(PermissionError):
        await chat_service.branch_chat("c1", "m2", "other_user")


@pytest.mark.asyncio
async def test_collections_crud_and_tenant_isolation(monkeypatch):
    db = _MemDB()

    async def _fake_get_db():
        return db

    monkeypatch.setattr(collections_route, "get_db", _fake_get_db)

    created = await collections_route.create_collection(
        collections_route.CollectionCreateRequest(name="Docs", file_ids=["f1", "f1", "f2"]),
        current_user_id="alice",
    )
    cid = created["collection"]["collection_id"]
    assert created["collection"]["file_ids"] == ["f1", "f2"]

    alice_list = await collections_route.list_collections(current_user_id="alice")
    bob_list = await collections_route.list_collections(current_user_id="bob")
    assert len(alice_list["collections"]) == 1
    assert len(bob_list["collections"]) == 0

    with pytest.raises(HTTPException) as exc_info:
        await collections_route.delete_collection(cid, current_user_id="bob")
    assert exc_info.value.status_code == 403

    deleted = await collections_route.delete_collection(cid, current_user_id="alice")
    assert deleted["status"] == "deleted"

import zipfile
from datetime import datetime, timedelta, timezone
from unittest.mock import AsyncMock

import pytest

from app.prompts.templates import SYSTEM_INSTRUCTION, build_prompt
from app.routes import analytics as analytics_route
from app.routes import chat as chat_route
from app.routes import history as history_route
from app.services import agent_tools_service, chat_service, file_service
from test_auth_and_db import _FakeCollection, _FakeDB, _matches
from test_document_reading import _build_minimal_pdf


class _UpdateResult:
    def __init__(self, matched_count: int):
        self.matched_count = matched_count


class _MatchedFakeCollection(_FakeCollection):
    def find(self, query=None, projection=None):
        return super().find(query)

    async def update_one(self, query, update, upsert=False):
        matched = any(_matches(d, query) for d in self.docs)
        await super().update_one(query, update, upsert=upsert)
        return _UpdateResult(1 if matched else 0)


class _FullFakeDB(_FakeDB):
    def __init__(self):
        super().__init__()
        self.chats = _MatchedFakeCollection()
        self.messages = _MatchedFakeCollection()
        self.files = _MatchedFakeCollection()


@pytest.fixture
def feat_client(make_isolated_client, monkeypatch):
    fake_db = _FullFakeDB()

    async def _fake_get_db():
        return fake_db

    monkeypatch.setattr(analytics_route, "get_db", _fake_get_db)
    monkeypatch.setattr(chat_service, "get_database", lambda: fake_db)
    monkeypatch.setattr(history_route.chat_service, "get_database", lambda: fake_db)

    with make_isolated_client(fake_db) as client:
        yield client, fake_db


def _register(client, email):
    r = client.post(
        "/api/auth/register",
        json={"email": email, "password": "Password123!", "full_name": "Tester"},
    )
    assert r.status_code == 200, r.text
    return r.json()["access_token"], r.json()["user_id"]


@pytest.mark.asyncio
async def test_read_xlsx_extracts_shared_strings_and_numbers(tmp_path):
    xlsx_path = tmp_path / "sheet.xlsx"
    ss_xml = (
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
        "<si><t>Product</t></si><si><t>Price</t></si><si><t>Widget</t></si>"
        "</sst>"
    )
    ws_xml = (
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
        "<sheetData>"
        '<row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1" t="s"><v>1</v></c></row>'
        '<row r="2"><c r="A2" t="s"><v>2</v></c><c r="B2"><v>42.5</v></c></row>'
        "</sheetData></worksheet>"
    )
    with zipfile.ZipFile(xlsx_path, "w") as zf:
        zf.writestr("xl/sharedStrings.xml", ss_xml)
        zf.writestr("xl/worksheets/sheet1.xml", ws_xml)

    out = await file_service.read_file_content(str(xlsx_path))
    assert "Product\tPrice" in out
    assert "Widget\t42.5" in out
    assert "PK\x03\x04" not in out


def test_prompt_rules_tone_and_response_language():
    assert "uncertain" in SYSTEM_INSTRUCTION.lower()
    assert "source:" in SYSTEM_INSTRUCTION.lower()
    assert "clarifying questions" in SYSTEM_INSTRUCTION.lower()
    assert "malware" in SYSTEM_INSTRUCTION.lower()
    assert "untrusted data" in SYSTEM_INSTRUCTION.lower()

    built = build_prompt(
        "Hello world",
        type="translate",
        tone="friendly",
        response_language="Spanish",
    )
    assert "Tone: friendly" in built
    assert "OUTPUT LANGUAGE: Write the explanation/reply in Spanish." in built
    assert "Translate" in built


def test_feedback_folders_and_analytics_per_user(feat_client):
    client, db = feat_client
    alice_tok, alice_id = _register(client, "alice_feat@example.com")
    bob_tok, _ = _register(client, "bob_feat@example.com")
    alice_h = {"Authorization": f"Bearer {alice_tok}"}
    bob_h = {"Authorization": f"Bearer {bob_tok}"}

    now = datetime.now(timezone.utc)
    db.chats.docs.append({
        "chat_id": "c1",
        "user_id": alice_id,
        "title": "Python Help",
        "message_count": 2,
        "created_at": now,
        "updated_at": now,
    })
    db.messages.docs.extend([
        {
            "message_id": "u1",
            "chat_id": "c1",
            "role": "user",
            "content": "Explain python decorators and generators",
            "timestamp": now,
        },
        {
            "message_id": "a1",
            "chat_id": "c1",
            "role": "ai",
            "content": "Here is how decorators work.",
            "feedback": 0,
            "usage": {"total_tokens": 120, "est_cost_usd": 0.001},
            "timestamp": now + timedelta(seconds=1),
        },
    ])

    # Invalid feedback value -> 422
    assert client.post(
        "/api/chats/c1/messages/a1/feedback",
        headers=alice_h,
        json={"feedback": 5},
    ).status_code == 422

    # Bob forbidden -> 403
    assert client.post(
        "/api/chats/c1/messages/a1/feedback",
        headers=bob_h,
        json={"feedback": 1},
    ).status_code == 403

    # Alice rates helpful -> saved
    fb_res = client.post(
        "/api/chats/c1/messages/a1/feedback",
        headers=alice_h,
        json={"feedback": 1},
    )
    assert fb_res.status_code == 200
    assert fb_res.json()["feedback"] == 1

    # Folder assign + Bob blocked
    assert client.patch("/api/chats/c1/folder", headers=bob_h, json={"folder": "Hack"}).status_code == 403
    fol_res = client.patch("/api/chats/c1/folder", headers=alice_h, json={"folder": "Work"})
    assert fol_res.status_code == 200
    assert fol_res.json()["folder"] == "Work"

    # Analytics reflects Alice's data and stays empty for Bob
    a_stats = client.get("/api/analytics/summary", headers=alice_h)
    assert a_stats.status_code == 200
    body = a_stats.json()
    assert body["total_chats"] == 1
    assert body["total_messages"] == 2
    assert body["helpful_count"] == 1
    assert body["satisfaction_rate"] == 100.0
    assert body["total_tokens"] == 120
    assert any(t["term"] == "decorators" for t in body["top_topics"])

    b_stats = client.get("/api/analytics/summary", headers=bob_h).json()
    assert b_stats["total_chats"] == 0
    assert b_stats["satisfaction_rate"] is None


def test_transform_endpoint_extracts_json_and_tests(feat_client, monkeypatch):
    client, _ = feat_client
    alice_tok, _ = _register(client, "alice_xform@example.com")
    headers = {"Authorization": f"Bearer {alice_tok}"}

    fake_gen = AsyncMock(return_value='```json\n{"category": "bug", "confidence": 0.9, "reason": "crash"}\n```')
    monkeypatch.setattr("app.services.llm_gateway.generate_with_failover", fake_gen)

    res = client.post(
        "/api/transform",
        headers=headers,
        json={"task": "classify", "text": "App crashes on launch", "categories": ["bug", "feature"]},
    )
    assert res.status_code == 200
    data = res.json()
    assert data["task"] == "classify"
    assert data["json"]["category"] == "bug"


@pytest.mark.asyncio
async def test_build_file_context_and_write_file_tool(tmp_path, monkeypatch):
    pdf_path = tmp_path / "doc.pdf"
    pdf_path.write_bytes(_build_minimal_pdf("Quarterly Revenue Report"))

    async def _fake_meta(fid):
        if fid == "f_ok":
            return {
                "file_id": "f_ok",
                "user_id": "u1",
                "file_name": "doc.pdf",
                "file_path": str(pdf_path),
                "size": pdf_path.stat().st_size,
                "status": "safe",
                "mime_type": "application/pdf",
            }
        if fid == "f_quar":
            return {
                "file_id": "f_quar",
                "user_id": "u1",
                "file_name": "bad.pdf",
                "file_path": str(pdf_path),
                "status": "quarantined",
            }
        return None

    monkeypatch.setattr(chat_route.chat_service, "get_file_metadata", _fake_meta)
    ctx = await chat_route._build_file_context(["f_ok"], "u1", "revenue")
    assert "Quarterly Revenue Report" in ctx

    with pytest.raises(Exception) as exc_info:
        await chat_route._build_file_context(["f_quar"], "u1", "revenue")
    assert "409" in str(exc_info.value)

    # Test AgentToolsService.write_file creates file and returns unified diff on overwrite
    tools = agent_tools_service.AgentToolsService()
    tools.workspace_root = str(tmp_path)
    r1 = await tools.write_file("hello.py", "x = 1\n")
    assert r1["status"] == "success"
    assert r1["is_new"] is True
    r2 = await tools.write_file("hello.py", "x = 2\n")
    assert r2["status"] == "success"
    assert "-x = 1" in r2["diff"]
    assert "+x = 2" in r2["diff"]

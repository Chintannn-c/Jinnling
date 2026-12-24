"""Tests for Tavily web search, Groq Whisper STT, and MongoDB support ticket queue."""

from unittest.mock import AsyncMock, MagicMock, patch

from app.config import get_settings
from app.main import app
from app.routes.deps import get_current_user_id


def _make_support_db():
    """Minimal in-memory DB stub supporting users, chats, and support_tickets."""

    class _FakeCursor:
        def __init__(self, docs):
            self._docs = list(docs)

        def sort(self, field, direction):
            reverse = direction == -1
            self._docs.sort(key=lambda d: str(d.get(field) or ""), reverse=reverse)
            return self

        def skip(self, n):
            self._docs = self._docs[n:]
            return self

        def limit(self, n):
            self._docs = self._docs[:n]
            return self

        async def to_list(self, length=None):
            return list(self._docs[:length] if length is not None else self._docs)

    class _Col:
        def __init__(self, rows=None):
            self.rows = list(rows or [])

        def _match(self, doc, q):
            return all(doc.get(k) == v for k, v in (q or {}).items())

        async def find_one(self, q, projection=None):
            for r in self.rows:
                if self._match(r, q):
                    return r
            return None

        def find(self, q=None, projection=None):
            return _FakeCursor([r for r in self.rows if self._match(r, q)])

        async def insert_one(self, doc):
            self.rows.append(dict(doc))
            return MagicMock(inserted_id=doc.get("ticket_id"))

        async def update_one(self, q, update):
            for r in self.rows:
                if self._match(r, q):
                    for k, v in (update.get("$set") or {}).items():
                        r[k] = v
                    for k, v in (update.get("$push") or {}).items():
                        r.setdefault(k, []).append(v)
                    return MagicMock(matched_count=1)
            return MagicMock(matched_count=0)

    class _DB:
        def __init__(self):
            self.users = _Col(
                [
                    {"user_id": "u1", "email": "alice@example.com", "role": "user"},
                    {"user_id": "u2", "email": "bob@example.com", "role": "user"},
                    {"_id": "staff1", "user_id": "staff1", "email": "support@example.com", "role": "admin"},
                ]
            )
            self.chats = _Col([{"chat_id": "c1", "user_id": "u1"}])
            self.support_tickets = _Col()
            self.user_sessions = _Col()
            self.audit_logs = _Col()

        async def command(self, name):
            return {"ok": 1}

    return _DB()


def test_web_search_missing_key_returns_503(make_isolated_client, monkeypatch):
    monkeypatch.setattr(get_settings(), "TAVILY_API_KEY", "")
    client = make_isolated_client(_make_support_db())
    app.dependency_overrides[get_current_user_id] = lambda: "u1"
    resp = client.post("/api/web-search", json={"query": "fastapi lifespan"})
    assert resp.status_code == 503


def test_web_search_returns_formatted_results(make_isolated_client, monkeypatch):
    monkeypatch.setattr(get_settings(), "TAVILY_API_KEY", "tvly-test-key")
    mock_resp = MagicMock()
    mock_resp.raise_for_status = MagicMock()
    mock_resp.json.return_value = {
        "results": [
            {
                "title": "FastAPI Lifespan",
                "url": "https://fastapi.tiangolo.com/advanced/events/",
                "content": "Use asynccontextmanager for startup and shutdown.",
                "score": 0.95,
            }
        ]
    }
    mock_client = AsyncMock()
    mock_client.__aenter__.return_value = mock_client
    mock_client.post.return_value = mock_resp

    client = make_isolated_client(_make_support_db())
    app.dependency_overrides[get_current_user_id] = lambda: "u1"
    with patch("app.services.web_search_service.httpx.AsyncClient", return_value=mock_client):
        resp = client.post("/api/web-search", json={"query": "fastapi lifespan", "max_results": 3})
    assert resp.status_code == 200
    body = resp.json()
    assert len(body["results"]) == 1
    assert body["results"][0]["url"] == "https://fastapi.tiangolo.com/advanced/events/"


def test_voice_transcribe_missing_key_and_bad_ext(make_isolated_client, monkeypatch):
    client = make_isolated_client(_make_support_db())
    app.dependency_overrides[get_current_user_id] = lambda: "u1"

    monkeypatch.setattr(get_settings(), "GROQ_API_KEY", "")
    resp = client.post(
        "/api/voice/transcribe",
        files={"file": ("voice.webm", b"abc", "audio/webm")},
    )
    assert resp.status_code == 503

    monkeypatch.setattr(get_settings(), "GROQ_API_KEY", "gsk-test-key")
    resp = client.post(
        "/api/voice/transcribe",
        files={"file": ("notes.txt", b"not audio", "text/plain")},
    )
    assert resp.status_code == 400


def test_voice_transcribe_success(make_isolated_client, monkeypatch):
    monkeypatch.setattr(get_settings(), "GROQ_API_KEY", "gsk-test-key")
    mock_resp = MagicMock(status_code=200)
    mock_resp.json.return_value = {"text": "Explain async await in Python", "language": "en", "duration": 2.1}
    mock_client = AsyncMock()
    mock_client.__aenter__.return_value = mock_client
    mock_client.post.return_value = mock_resp

    client = make_isolated_client(_make_support_db())
    app.dependency_overrides[get_current_user_id] = lambda: "u1"
    with patch("app.routes.tools.httpx.AsyncClient", return_value=mock_client):
        resp = client.post(
            "/api/voice/transcribe",
            files={"file": ("voice.webm", b"\x1a\x45\xdf\xa3", "audio/webm")},
        )
    assert resp.status_code == 200
    assert resp.json()["text"] == "Explain async await in Python"


def test_support_ticket_queue_isolation_and_staff_workflow(make_isolated_client):
    fake_db = _make_support_db()
    current = {"uid": "u1"}
    client = make_isolated_client(fake_db)
    app.dependency_overrides[get_current_user_id] = lambda: current["uid"]

    with patch("app.routes.support.get_db", new=AsyncMock(return_value=fake_db)), patch(
        "app.routes.support.chat_service.is_chat_owner",
        new=AsyncMock(return_value=True),
    ):
        r = client.post(
            "/api/support/tickets",
            json={
                "subject": "Cannot export chat",
                "description": "Export button shows a blank toast on mobile.",
                "category": "bug",
                "priority": "high",
                "chat_id": "c1",
            },
        )
        assert r.status_code == 201
        tid = r.json()["ticket_id"]

        # u2 cannot access u1's ticket or staff queue
        current["uid"] = "u2"
        assert client.get(f"/api/support/tickets/{tid}").status_code == 403
        assert client.get("/api/support/tickets?scope=queue").status_code == 403

        # u1 cannot set resolved (staff-only)
        current["uid"] = "u1"
        assert (
            client.patch(f"/api/support/tickets/{tid}/status", json={"status": "resolved"}).status_code
            == 403
        )

        # staff views queue, replies (auto-moves open -> in_progress), resolves
        current["uid"] = "staff1"
        q = client.get("/api/support/tickets?scope=queue")
        assert q.status_code == 200
        assert q.json()["is_staff"] is True
        assert len(q.json()["tickets"]) == 1

        rep = client.post(f"/api/support/tickets/{tid}/messages", json={"body": "Looking into it now."})
        assert rep.status_code == 200
        assert rep.json()["status"] == "in_progress"
        assert len(rep.json()["messages"]) == 2

        res = client.patch(f"/api/support/tickets/{tid}/status", json={"status": "resolved"})
        assert res.status_code == 200
        assert res.json()["status"] == "resolved"

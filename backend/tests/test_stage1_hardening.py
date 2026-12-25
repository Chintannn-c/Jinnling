"""Focused checks for Stage 1 hardening (log redaction, CSP, Mongo quota & settings stores)."""

import asyncio
import logging
from datetime import datetime, timedelta, timezone

from fastapi import FastAPI
from fastapi.testclient import TestClient

from app import database
from app.logging_config import TokenRedactionFilter
from app.middleware import ProductionSecurityMiddleware
from app.services.pg_settings import SQLSettingsStore
from app.services.provider_limits import AgentQuotaStore


class _MongoCol:
    def __init__(self, key_fields=("_id",)):
        self.docs: list[dict] = []
        self._key_fields = key_fields

    def _match(self, doc: dict, query: dict) -> bool:
        for k, v in query.items():
            if isinstance(v, dict):
                if "$lte" in v:
                    dv = doc.get(k)
                    if dv is None or not (dv <= v["$lte"]):
                        return False
                else:
                    return False
            elif doc.get(k) != v:
                return False
        return True

    async def find_one(self, query: dict):
        for d in self.docs:
            if self._match(d, query):
                return dict(d)
        return None

    async def insert_one(self, doc: dict):
        self.docs.append(dict(doc))

    async def update_one(self, query: dict, update: dict, upsert: bool = False):
        target = next((d for d in self.docs if self._match(d, query)), None)
        if target is None:
            if not upsert:
                return
            target = {k: v for k, v in query.items() if not isinstance(v, dict)}
            self.docs.append(target)
            for k, v in (update.get("$setOnInsert") or {}).items():
                target.setdefault(k, v)
        for k, v in (update.get("$set") or {}).items():
            target[k] = v
        for k, v in (update.get("$inc") or {}).items():
            target[k] = (target.get(k) or 0) + v

    async def find_one_and_update(self, query: dict, update: dict, upsert: bool = False, return_document=None):
        await self.update_one(query, update, upsert=upsert)
        return await self.find_one(query)

    async def delete_one(self, query: dict):
        self.docs = [d for d in self.docs if not self._match(d, query)]

    async def delete_many(self, query: dict):
        await self.delete_one(query)

    def find(self, query: dict):
        rows = [dict(d) for d in self.docs if self._match(d, query)]

        class _Cur:
            def __init__(self, items):
                self._items = items

            def sort(self, field, direction):
                self._items.sort(key=lambda x: x.get(field, 0), reverse=(direction < 0))
                return self

            async def to_list(self, length=100):
                return self._items[:length]

        return _Cur(rows)


class _MongoDB:
    def __init__(self):
        self.user_preferences = _MongoCol()
        self.temporary_session_overrides = _MongoCol()
        self.settings_audit_logs = _MongoCol()
        self.settings_version_counters = _MongoCol()
        self.agent_window_usage = _MongoCol()
        self.agent_monthly_usage = _MongoCol(("user_id", "month_key"))


def test_token_redaction_filter_masks_query_tokens():
    flt = TokenRedactionFilter()
    rec = logging.LogRecord(
        "uvicorn.access",
        logging.INFO,
        "",
        0,
        '%s - "%s %s HTTP/%s" %d',
        ("127.0.0.1", "GET", "/ws/u1?token=secret-jwt-123&foo=bar", "1.1", 101),
        None,
    )
    assert flt.filter(rec) is True
    rendered = rec.getMessage()
    assert "secret-jwt-123" not in rendered
    assert "token=[REDACTED]" in rendered
    assert "foo=bar" in rendered


def test_csp_strict_on_api_and_scoped_on_spa(monkeypatch):
    from app import config

    class _ProdSettings:
        is_production = True

    monkeypatch.setattr(config, "get_settings", lambda: _ProdSettings())
    app = FastAPI()
    app.add_middleware(ProductionSecurityMiddleware)

    @app.get("/api/ping")
    async def _ping():
        return {"ok": True}

    @app.get("/")
    async def _root():
        return {"ok": True}

    client = TestClient(app)
    api_csp = client.get("/api/ping").headers["content-security-policy"]
    assert "default-src 'none'" in api_csp

    spa_csp = client.get("/").headers["content-security-policy"]
    assert "'wasm-unsafe-eval'" in spa_csp
    assert "'unsafe-eval'" not in spa_csp


def test_mongo_settings_store_versioning_ttl_and_delete(monkeypatch):
    mdb = _MongoDB()
    monkeypatch.setattr(database, "_database", mdb)
    store = SQLSettingsStore()

    async def _run():
        v1 = await store.save_user_preferences("u1", {"temperature": 0.3})
        v2 = await store.save_user_preferences("u1", {"max_tokens": 2048})
        assert (v1, v2) == (1, 2)
        prefs = await store.get_user_preferences("u1")
        assert prefs["temperature"] == 0.3
        assert prefs["max_tokens"] == 2048
        trail = await store.get_audit_trail("u1")
        assert [t["version"] for t in trail] == [2, 1]

        await store.save_session_override("chat:c1", "u1", {"temperature": 0.1}, ttl_seconds=300)
        assert await store.get_session_override("chat:c1") == {"temperature": 0.1}
        mdb.temporary_session_overrides.docs[0]["expires_at"] = datetime.now(timezone.utc) - timedelta(seconds=5)
        assert await store.get_session_override("chat:c1") == {}

        await store.delete_user_data("u1")
        assert mdb.user_preferences.docs == []
        assert mdb.settings_audit_logs.docs == []

    asyncio.run(_run())


def test_mongo_quota_store_reserve_settle_and_delete(monkeypatch):
    mdb = _MongoDB()
    monkeypatch.setattr(database, "_database", mdb)
    store = AgentQuotaStore()  # default db -> uses active MongoDB handle

    async def _run():
        res, snap, err = await store.areserve(
            "u1",
            estimated_input_tokens=100,
            requested_max_tokens=400,
            tok_limit=1000,
            monthly_limit=2000,
            now_ts=1_700_000_000.0,
        )
        assert err is None and res is not None and res.reserved_tokens == 500
        assert snap["tokens_used"] == 500

        settled = await store.asettle(
            res,
            actual_tokens=200,
            used_model=True,
            tok_limit=1000,
            monthly_limit=2000,
            now_ts=1_700_000_010.0,
        )
        assert settled["tokens_used"] == 200
        assert settled["monthly_tokens_used"] == 200

        # Exceeding remaining limit returns limit_reached and rolls back $inc
        res2, snap2, err2 = await store.areserve(
            "u1",
            estimated_input_tokens=100,
            requested_max_tokens=400,
            tok_limit=150,
            monthly_limit=2000,
            now_ts=1_700_000_020.0,
        )
        assert res2 is None and err2 == "limit_reached"
        assert snap2["tokens_used"] == 200

        await store.adelete_user_data("u1")
        assert mdb.agent_window_usage.docs == []
        assert mdb.agent_monthly_usage.docs == []

    asyncio.run(_run())

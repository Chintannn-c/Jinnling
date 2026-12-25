"""Idempotent migration of SQLite quota/settings tables (genie_settings.db) into MongoDB.

Usage:
    MONGO_URI="mongodb://..." DB_NAME="ai_code_assistant" \\
        python backend/scripts/migrate_sqlite_to_mongo.py [path/to/genie_settings.db]
"""

from __future__ import annotations

import asyncio
import json
import os
import sqlite3
import sys
from datetime import datetime, timezone
from pathlib import Path

from motor.motor_asyncio import AsyncIOMotorClient


def _parse_iso_dt(raw: str | None) -> datetime | None:
    if not raw:
        return None
    try:
        dt = datetime.fromisoformat(raw)
        return dt if dt.tzinfo else dt.replace(tzinfo=timezone.utc)
    except ValueError:
        return None


def _table_exists(conn: sqlite3.Connection, name: str) -> bool:
    row = conn.execute(
        "SELECT 1 FROM sqlite_master WHERE type='table' AND name=?", (name,)
    ).fetchone()
    return row is not None


async def migrate(sqlite_path: Path, mongo_uri: str, db_name: str) -> dict[str, int]:
    if not sqlite_path.is_file():
        raise FileNotFoundError(f"SQLite file not found: {sqlite_path}")

    conn = sqlite3.connect(str(sqlite_path))
    conn.row_factory = sqlite3.Row
    client = AsyncIOMotorClient(mongo_uri, serverSelectionTimeoutMS=5000, tz_aware=True)
    db = client[db_name]
    counts: dict[str, int] = {}

    try:
        await client.admin.command("ping")

        if _table_exists(conn, "agent_window_usage"):
            n = 0
            for r in conn.execute("SELECT * FROM agent_window_usage"):
                await db.agent_window_usage.update_one(
                    {"_id": r["user_id"]},
                    {"$set": {
                        "user_id": r["user_id"],
                        "window_start_ts": r["window_start_ts"],
                        "window_reset_ts": r["window_reset_ts"],
                        "tokens_used": int(r["tokens_used"]),
                        "updated_at": r["updated_at"],
                    }},
                    upsert=True,
                )
                n += 1
            counts["agent_window_usage"] = n

        if _table_exists(conn, "agent_monthly_usage"):
            n = 0
            for r in conn.execute("SELECT * FROM agent_monthly_usage"):
                await db.agent_monthly_usage.update_one(
                    {"user_id": r["user_id"], "month_key": r["month_key"]},
                    {"$set": {
                        "tokens_used": int(r["tokens_used"]),
                        "updated_at": r["updated_at"],
                    }},
                    upsert=True,
                )
                n += 1
            counts["agent_monthly_usage"] = n

        if _table_exists(conn, "user_preferences"):
            n = 0
            for r in conn.execute("SELECT * FROM user_preferences"):
                try:
                    memos = json.loads(r["memories"]) if isinstance(r["memories"], str) else (r["memories"] or [])
                except Exception:
                    memos = []
                await db.user_preferences.update_one(
                    {"_id": r["user_id"]},
                    {"$set": {
                        "user_id": r["user_id"],
                        "temperature": r["temperature"],
                        "max_tokens": r["max_tokens"],
                        "creativity": r["creativity"],
                        "streaming": bool(r["streaming"]),
                        "autonomous_mode": bool(r["autonomous_mode"]),
                        "debate_mode": bool(r["debate_mode"]),
                        "rag_context": bool(r["rag_context"]),
                        "memory_persist": bool(r["memory_persist"]),
                        "memories": memos,
                        "updated_at": r["updated_at"],
                    }},
                    upsert=True,
                )
                n += 1
            counts["user_preferences"] = n

        if _table_exists(conn, "temporary_session_overrides"):
            n = 0
            for r in conn.execute("SELECT * FROM temporary_session_overrides"):
                exp_dt = _parse_iso_dt(r["expires_at"])
                if exp_dt is None or exp_dt <= datetime.now(timezone.utc):
                    continue
                try:
                    cfg = json.loads(r["override_config"]) if isinstance(r["override_config"], str) else {}
                except Exception:
                    cfg = {}
                await db.temporary_session_overrides.update_one(
                    {"_id": r["session_key"]},
                    {"$set": {
                        "session_key": r["session_key"],
                        "user_id": r["user_id"],
                        "override_config": cfg,
                        "expires_at": exp_dt,
                    }},
                    upsert=True,
                )
                n += 1
            counts["temporary_session_overrides"] = n

        if _table_exists(conn, "settings_audit_logs"):
            n = 0
            max_ver: dict[str, int] = {}
            for r in conn.execute("SELECT * FROM settings_audit_logs"):
                uid = r["user_id"]
                ver = int(r["version"])
                try:
                    snap = json.loads(r["configuration_snapshot"]) if isinstance(r["configuration_snapshot"], str) else {}
                except Exception:
                    snap = {}
                await db.settings_audit_logs.update_one(
                    {"user_id": uid, "version": ver},
                    {"$set": {
                        "modifier_device": r["modifier_device"],
                        "configuration_snapshot": snap,
                        "timestamp": r["timestamp"],
                    }},
                    upsert=True,
                )
                max_ver[uid] = max(max_ver.get(uid, 0), ver)
                n += 1
            for uid, ver in max_ver.items():
                await db.settings_version_counters.update_one(
                    {"_id": uid},
                    {"$max": {"seq": ver}},
                    upsert=True,
                )
            counts["settings_audit_logs"] = n
    finally:
        conn.close()
        client.close()

    return counts


def main() -> None:
    default_sqlite = Path(__file__).resolve().parent.parent / "data" / "genie_settings.db"
    sqlite_path = Path(sys.argv[1]) if len(sys.argv) > 1 else default_sqlite
    mongo_uri = os.environ.get("MONGO_URI", "mongodb://localhost:27017")
    db_name = os.environ.get("DB_NAME", "ai_code_assistant")
    counts = asyncio.run(migrate(sqlite_path, mongo_uri, db_name))
    print(f"Migration complete: {counts}")


if __name__ == "__main__":
    main()

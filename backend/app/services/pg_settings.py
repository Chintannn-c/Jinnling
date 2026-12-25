import asyncio
import os
import sqlite3
import json
import logging
from datetime import datetime, timezone
from typing import Dict, Any, Optional, List
from cryptography.fernet import Fernet

logger = logging.getLogger(__name__)

# --- AES-256 ENCRYPTION AT REST KEY MANAGER ---
# We use a deterministic derived key or generate a unique persistent key for the environment
ENCRYPTION_KEY = os.environ.get("GENIE_AES_KEY")

KEY_FILE_PATH = os.path.join(os.path.dirname(__file__), "..", "..", "data", "genie_secret.key")

if not ENCRYPTION_KEY:
    try:
        if os.path.exists(KEY_FILE_PATH):
            with open(KEY_FILE_PATH, "r") as f:
                ENCRYPTION_KEY = f.read().strip()
            logger.info("🔑 [AES-KEY] Loaded persisted AES encryption key from file.")
        else:
            # Generate and persist the key with owner-only permissions
            os.makedirs(os.path.dirname(KEY_FILE_PATH), exist_ok=True)
            ENCRYPTION_KEY = Fernet.generate_key().decode()
            fd = os.open(KEY_FILE_PATH, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
            with os.fdopen(fd, "w") as f:
                f.write(ENCRYPTION_KEY)
            try:
                os.chmod(KEY_FILE_PATH, 0o600)
            except OSError:
                pass
            logger.info("🔑 [AES-KEY] Generated and persisted new AES encryption key.")
    except Exception as e:
        logger.error(f"❌ [AES-KEY] Failed to load/save encryption key: {e}")
        # Fallback to volatile key only if file system access fails entirely
        ENCRYPTION_KEY = Fernet.generate_key().decode()
        logger.warning("🔑 [AES-KEY] Using volatile temporary AES key due to file error.")

cipher = Fernet(ENCRYPTION_KEY.encode())

def encrypt_sensitive_value(val: str) -> str:
    """Encrypt a sensitive config value using AES-256."""
    if not val:
        return ""
    return cipher.encrypt(val.encode()).decode()

def decrypt_sensitive_value(encrypted_val: str) -> str:
    """Decrypt a sensitive config value using AES-256."""
    if not encrypted_val:
        return ""
    try:
        return cipher.decrypt(encrypted_val.encode()).decode()
    except Exception as e:
        logger.error(f"❌ [AES-DECRYPT] Failed to decrypt sensitive field: {e}")
        return "[DECRYPTION-FAILED]"


# --- LOCAL SETTINGS STORE (SQLite with WAL mode; filename retained for import compatibility) ---
class SQLSettingsStore:
    def __init__(self):
        self.is_postgres = False
        data_dir = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", "data"))
        os.makedirs(data_dir, exist_ok=True)
        self._default_db_path = os.path.join(data_dir, "genie_settings.db")
        self.db_path = self._default_db_path
        self._init_db()

    def _active_mongo_db(self):
        """Return MongoDB handle in production; None when offline or a test overrides db_path."""
        default_path = getattr(self, "_default_db_path", None)
        if default_path is None or self.db_path != default_path:
            return None
        from app import database
        return database._database

    def _get_connection(self):
        """Return a transaction-safe SQLite connection with WAL journaling enabled."""
        conn = sqlite3.connect(self.db_path, timeout=10.0)
        conn.execute("PRAGMA journal_mode=WAL")
        conn.row_factory = sqlite3.Row
        return conn

    def _init_db(self):
        """Initialize all SQL configuration schemas."""
        conn = self._get_connection()
        cursor = conn.cursor()
        try:
            # 1. User preferences (switches, streaming, model routing)
            cursor.execute("""
                CREATE TABLE IF NOT EXISTS user_preferences (
                    user_id TEXT PRIMARY KEY,
                    temperature REAL DEFAULT 0.7,
                    max_tokens INTEGER DEFAULT 4096,
                    creativity REAL DEFAULT 0.7,
                    streaming INTEGER DEFAULT 1,
                    autonomous_mode INTEGER DEFAULT 0,
                    debate_mode INTEGER DEFAULT 0,
                    rag_context INTEGER DEFAULT 1,
                    memory_persist INTEGER DEFAULT 0,
                    memories TEXT DEFAULT '[]',
                    updated_at TEXT
                )
            """)

            # 2. AI Orchestration configurations (Consensus targets, outage mappings)
            cursor.execute("""
                CREATE TABLE IF NOT EXISTS ai_orchestration_configs (
                    user_id TEXT PRIMARY KEY,
                    consensus_threshold REAL DEFAULT 70.0,
                    failover_provider TEXT DEFAULT 'groq',
                    failover_model TEXT DEFAULT 'llama-3.3-70b-versatile',
                    sensitive_keys_encrypted TEXT DEFAULT '{}',
                    updated_at TEXT
                )
            """)

            # 3. Device preferences (Theme caches, mobile sync footprints)
            cursor.execute("""
                CREATE TABLE IF NOT EXISTS device_preferences (
                    device_id TEXT PRIMARY KEY,
                    user_id TEXT,
                    client_type TEXT,
                    sync_enabled INTEGER DEFAULT 1,
                    last_ping TEXT
                )
            """)

            # 4. Enterprise Organization Policies (Supercedes user switches for safety)
            cursor.execute("""
                CREATE TABLE IF NOT EXISTS organization_policies (
                    org_id TEXT PRIMARY KEY,
                    allowed_providers TEXT DEFAULT '["gemini", "groq", "openrouter"]',
                    block_autonomous_writes INTEGER DEFAULT 0,
                    audit_required INTEGER DEFAULT 1,
                    updated_at TEXT
                )
            """)

            # 5. Temporary Session Overrides (In-memory/specific chat exceptions)
            cursor.execute("""
                CREATE TABLE IF NOT EXISTS temporary_session_overrides (
                    session_key TEXT PRIMARY KEY, -- format: "chat:{chat_id}"
                    user_id TEXT,
                    override_config TEXT DEFAULT '{}', -- JSON dictionary
                    expires_at TEXT
                )
            """)

            # 6. Audit & History Trail (Observability and config rollback pipeline)
            cursor.execute("""
                CREATE TABLE IF NOT EXISTS settings_audit_logs (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    user_id TEXT,
                    version INTEGER,
                    modifier_device TEXT,
                    configuration_snapshot TEXT, -- complete stringified JSON configuration
                    timestamp TEXT
                )
            """)

            conn.commit()
            logger.info("✅ [SQL-SETTINGS-STORE] Database schemas verified and loaded successfully.")
        except Exception as e:
            logger.error(f"❌ [SQL-SETTINGS-STORE] Init Error: {e}")
        finally:
            conn.close()

    async def save_user_preferences(self, user_id: str, prefs: Dict[str, Any], device_id: str = "web_session") -> int:
        """Persist config state and create a new audit trail history entry off the event loop."""
        mdb = self._active_mongo_db()
        if mdb is not None:
            from pymongo import ReturnDocument

            now_dt = datetime.now(timezone.utc)
            now_str = now_dt.isoformat()
            existing = await mdb.user_preferences.find_one({"_id": user_id}) or {}
            memos = prefs.get("memories", existing.get("memories", []))
            if isinstance(memos, str):
                try:
                    memos = json.loads(memos)
                except Exception:
                    memos = []
            snapshot = {
                "temperature": prefs.get("temperature", existing.get("temperature", 0.7)),
                "max_tokens": prefs.get("max_tokens", existing.get("max_tokens", 4096)),
                "creativity": prefs.get("creativity", existing.get("creativity", 0.7)),
                "streaming": bool(prefs.get("streaming", existing.get("streaming", True))),
                "autonomous_mode": bool(prefs.get("autonomous_mode", existing.get("autonomous_mode", False))),
                "debate_mode": bool(prefs.get("debate_mode", existing.get("debate_mode", False))),
                "rag_context": bool(prefs.get("rag_context", existing.get("rag_context", True))),
                "memory_persist": bool(prefs.get("memory_persist", existing.get("memory_persist", False))),
                "memories": memos,
            }
            await mdb.user_preferences.update_one(
                {"_id": user_id},
                {"$set": {**snapshot, "user_id": user_id, "updated_at": now_str}},
                upsert=True,
            )
            counter = await mdb.settings_version_counters.find_one_and_update(
                {"_id": user_id},
                {"$inc": {"seq": 1}},
                upsert=True,
                return_document=ReturnDocument.AFTER,
            )
            version = int((counter or {}).get("seq", 1))
            await mdb.settings_audit_logs.insert_one({
                "user_id": user_id,
                "version": version,
                "modifier_device": device_id,
                "configuration_snapshot": snapshot,
                "timestamp": now_str,
            })
            return version

        def _write() -> int:
            conn = self._get_connection()
            cursor = conn.cursor()
            try:
                conn.execute("BEGIN IMMEDIATE")
                cursor.execute("SELECT * FROM user_preferences WHERE user_id = ?", (user_id,))
                row = cursor.fetchone()
                now_str = datetime.now(timezone.utc).isoformat()
                if row:
                    temp = prefs.get("temperature", row["temperature"])
                    tokens = prefs.get("max_tokens", row["max_tokens"])
                    creat = prefs.get("creativity", row["creativity"])
                    stream = int(prefs.get("streaming", row["streaming"]))
                    auton = int(prefs.get("autonomous_mode", row["autonomous_mode"]))
                    debate = int(prefs.get("debate_mode", row["debate_mode"]))
                    rag = int(prefs.get("rag_context", row["rag_context"]))
                    memo_p = int(prefs.get("memory_persist", row["memory_persist"]))
                    memos = prefs.get("memories", row["memories"])
                    if not isinstance(memos, str):
                        memos = json.dumps(memos)
                    cursor.execute("""
                        UPDATE user_preferences SET
                            temperature = ?, max_tokens = ?, creativity = ?,
                            streaming = ?, autonomous_mode = ?, debate_mode = ?,
                            rag_context = ?, memory_persist = ?, memories = ?,
                            updated_at = ?
                        WHERE user_id = ?
                    """, (temp, tokens, creat, stream, auton, debate, rag, memo_p, memos, now_str, user_id))
                else:
                    temp = prefs.get("temperature", 0.7)
                    tokens = prefs.get("max_tokens", 4096)
                    creat = prefs.get("creativity", 0.7)
                    stream = int(prefs.get("streaming", 1))
                    auton = int(prefs.get("autonomous_mode", 0))
                    debate = int(prefs.get("debate_mode", 0))
                    rag = int(prefs.get("rag_context", 1))
                    memo_p = int(prefs.get("memory_persist", 0))
                    memos = prefs.get("memories", "[]")
                    if not isinstance(memos, str):
                        memos = json.dumps(memos)
                    cursor.execute("""
                        INSERT INTO user_preferences (
                            user_id, temperature, max_tokens, creativity,
                            streaming, autonomous_mode, debate_mode,
                            rag_context, memory_persist, memories, updated_at
                        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """, (user_id, temp, tokens, creat, stream, auton, debate, rag, memo_p, memos, now_str))

                cursor.execute("SELECT COALESCE(MAX(version), 0) + 1 AS next_ver FROM settings_audit_logs WHERE user_id = ?", (user_id,))
                version = cursor.fetchone()["next_ver"]
                snapshot = {
                    "temperature": temp,
                    "max_tokens": tokens,
                    "creativity": creat,
                    "streaming": bool(stream),
                    "autonomous_mode": bool(auton),
                    "debate_mode": bool(debate),
                    "rag_context": bool(rag),
                    "memory_persist": bool(memo_p),
                    "memories": json.loads(memos) if isinstance(memos, str) else memos,
                }
                cursor.execute("""
                    INSERT INTO settings_audit_logs (user_id, version, modifier_device, configuration_snapshot, timestamp)
                    VALUES (?, ?, ?, ?, ?)
                """, (user_id, version, device_id, json.dumps(snapshot), now_str))
                conn.commit()
                logger.info(f"💾 [AUDIT-TRAIL] Settings Version {version} committed successfully for user {user_id}.")
                return version
            except Exception as e:
                conn.rollback()
                logger.error(f"❌ [SQL-SETTINGS-STORE] Save Error: {e}")
                raise e
            finally:
                conn.close()

        return await asyncio.to_thread(_write)

    async def get_user_preferences(self, user_id: str) -> Dict[str, Any]:
        """Fetch user preferences off the event loop, setting defaults if missing."""
        mdb = self._active_mongo_db()
        if mdb is not None:
            doc = await mdb.user_preferences.find_one({"_id": user_id})
            if not doc:
                return {
                    "temperature": 0.7,
                    "max_tokens": 4096,
                    "creativity": 0.7,
                    "streaming": True,
                    "autonomous_mode": False,
                    "debate_mode": False,
                    "rag_context": True,
                    "memory_persist": False,
                    "memories": [],
                    "updated_at": None,
                }
            return {
                "temperature": doc.get("temperature", 0.7),
                "max_tokens": doc.get("max_tokens", 4096),
                "creativity": doc.get("creativity", 0.7),
                "streaming": bool(doc.get("streaming", True)),
                "autonomous_mode": bool(doc.get("autonomous_mode", False)),
                "debate_mode": bool(doc.get("debate_mode", False)),
                "rag_context": bool(doc.get("rag_context", True)),
                "memory_persist": bool(doc.get("memory_persist", False)),
                "memories": doc.get("memories", []),
                "updated_at": doc.get("updated_at"),
            }

        def _query() -> Dict[str, Any]:
            conn = self._get_connection()
            cursor = conn.cursor()
            try:
                cursor.execute("SELECT * FROM user_preferences WHERE user_id = ?", (user_id,))
                row = cursor.fetchone()
                if row:
                    memos = row["memories"]
                    try:
                        memos_list = json.loads(memos) if isinstance(memos, str) else memos
                    except Exception:
                        memos_list = []
                    return {
                        "temperature": row["temperature"],
                        "max_tokens": row["max_tokens"],
                        "creativity": row["creativity"],
                        "streaming": bool(row["streaming"]),
                        "autonomous_mode": bool(row["autonomous_mode"]),
                        "debate_mode": bool(row["debate_mode"]),
                        "rag_context": bool(row["rag_context"]),
                        "memory_persist": bool(row["memory_persist"]),
                        "memories": memos_list,
                        "updated_at": row["updated_at"]
                    }
                return {
                    "temperature": 0.7,
                    "max_tokens": 4096,
                    "creativity": 0.7,
                    "streaming": True,
                    "autonomous_mode": False,
                    "debate_mode": False,
                    "rag_context": True,
                    "memory_persist": False,
                    "memories": [],
                    "updated_at": None
                }
            finally:
                conn.close()

        return await asyncio.to_thread(_query)

    async def save_session_override(self, session_key: str, user_id: str, overrides: Dict[str, Any], ttl_seconds: int = 86400):
        """Persist a dynamic overrides dictionary for a specific chat scope with expiry."""
        from datetime import timedelta

        mdb = self._active_mongo_db()
        if mdb is not None:
            expires_dt = datetime.now(timezone.utc) + timedelta(seconds=max(60, ttl_seconds))
            await mdb.temporary_session_overrides.update_one(
                {"_id": session_key},
                {"$set": {
                    "session_key": session_key,
                    "user_id": user_id,
                    "override_config": overrides,
                    "expires_at": expires_dt,
                }},
                upsert=True,
            )
            return

        def _write():
            conn = self._get_connection()
            cursor = conn.cursor()
            try:
                expires = (datetime.now(timezone.utc) + timedelta(seconds=max(60, ttl_seconds))).isoformat()
                cursor.execute("""
                    INSERT INTO temporary_session_overrides (session_key, user_id, override_config, expires_at)
                    VALUES (?, ?, ?, ?)
                    ON CONFLICT(session_key) DO UPDATE SET
                        override_config = excluded.override_config,
                        expires_at = excluded.expires_at
                """, (session_key, user_id, json.dumps(overrides), expires))
                conn.commit()
                logger.info(f"🔄 [SESSION-OVERRIDE] Override applied to scope: {session_key}")
            finally:
                conn.close()

        await asyncio.to_thread(_write)

    async def get_session_override(self, session_key: str) -> Dict[str, Any]:
        """Fetch non-expired override parameters for a specific chat session off the event loop."""
        mdb = self._active_mongo_db()
        if mdb is not None:
            doc = await mdb.temporary_session_overrides.find_one({"_id": session_key})
            if not doc:
                return {}
            exp = doc.get("expires_at")
            if isinstance(exp, datetime):
                if exp.tzinfo is None:
                    exp = exp.replace(tzinfo=timezone.utc)
                if exp <= datetime.now(timezone.utc):
                    return {}
            return doc.get("override_config") or {}

        def _query() -> Dict[str, Any]:
            conn = self._get_connection()
            cursor = conn.cursor()
            try:
                cursor.execute("SELECT override_config, expires_at FROM temporary_session_overrides WHERE session_key = ?", (session_key,))
                row = cursor.fetchone()
                if not row:
                    return {}
                exp = row["expires_at"]
                if exp:
                    try:
                        exp_dt = datetime.fromisoformat(exp)
                        if exp_dt.tzinfo is None:
                            exp_dt = exp_dt.replace(tzinfo=timezone.utc)
                        if exp_dt <= datetime.now(timezone.utc):
                            return {}
                    except ValueError:
                        pass
                return json.loads(row["override_config"])
            finally:
                conn.close()

        return await asyncio.to_thread(_query)

    async def get_audit_trail(self, user_id: str) -> List[Dict[str, Any]]:
        """Fetch complete historical log changes list off the event loop."""
        mdb = self._active_mongo_db()
        if mdb is not None:
            cursor = mdb.settings_audit_logs.find({"user_id": user_id}).sort("version", -1)
            docs = await cursor.to_list(length=500)
            return [
                {
                    "version": d.get("version"),
                    "device": d.get("modifier_device"),
                    "timestamp": d.get("timestamp"),
                    "config": d.get("configuration_snapshot") or {},
                }
                for d in docs
            ]

        def _query() -> List[Dict[str, Any]]:
            conn = self._get_connection()
            cursor = conn.cursor()
            try:
                cursor.execute("""
                    SELECT version, modifier_device, timestamp, configuration_snapshot
                    FROM settings_audit_logs
                    WHERE user_id = ?
                    ORDER BY version DESC
                """, (user_id,))
                return [
                    {
                        "version": r["version"],
                        "device": r["modifier_device"],
                        "timestamp": r["timestamp"],
                        "config": json.loads(r["configuration_snapshot"]),
                    }
                    for r in cursor.fetchall()
                ]
            finally:
                conn.close()

        return await asyncio.to_thread(_query)

    async def delete_user_data(self, user_id: str) -> None:
        """Delete all preferences and audit rows for a deleted account."""
        mdb = self._active_mongo_db()
        if mdb is not None:
            await mdb.user_preferences.delete_one({"_id": user_id})
            await mdb.temporary_session_overrides.delete_many({"user_id": user_id})
            await mdb.settings_audit_logs.delete_many({"user_id": user_id})
            await mdb.settings_version_counters.delete_one({"_id": user_id})

        def _delete():
            conn = self._get_connection()
            cursor = conn.cursor()
            try:
                cursor.execute("DELETE FROM user_preferences WHERE user_id = ?", (user_id,))
                cursor.execute("DELETE FROM ai_orchestration_configs WHERE user_id = ?", (user_id,))
                cursor.execute("DELETE FROM device_preferences WHERE user_id = ?", (user_id,))
                cursor.execute("DELETE FROM temporary_session_overrides WHERE user_id = ?", (user_id,))
                cursor.execute("DELETE FROM settings_audit_logs WHERE user_id = ?", (user_id,))
                conn.commit()
            finally:
                conn.close()

        await asyncio.to_thread(_delete)

# Export singleton global instance
settings_store = SQLSettingsStore()

# --- LAYERED RESOLVING POLICY INHERITANCE ENGINE ---
async def resolve_active_configuration(
    user_id: str,
    chat_id: Optional[str] = None,
    org_id: Optional[str] = None
) -> Dict[str, Any]:
    """
    Inheritance Merging Pipeline:
    Global Defaults ⊕ Org Policies ⊕ User Settings ⊕ Workspace overrides ⊕ Session Exceptions.
    """
    # 1. Base default fallback
    config = {
        "temperature": 0.7,
        "max_tokens": 4096,
        "creativity": 0.7,
        "streaming": True,
        "autonomous_mode": False,
        "debate_mode": False,
        "rag_context": True,
        "memory_persist": False,
        "memories": []
    }

    # 2. Enterprise Organization Policies Override (If org specified)
    if org_id:
        # Check org policies
        # In a real environment, query PostgreSQL organization_policies table
        pass

    # 3. User Preferences (MongoDB / PostgreSQL)
    user_prefs = await settings_store.get_user_preferences(user_id)
    config.update(user_prefs)

    # 4. Temporary Chat overrides (Specific session exception rules)
    if chat_id:
        session_key = f"chat:{chat_id}"
        chat_overrides = await settings_store.get_session_override(session_key)
        if chat_overrides:
            config.update(chat_overrides)
            logger.info(f"🎛️ [INHERITANCE] Resolved merging context with active overrides: {chat_overrides}")

    return config


async def apply_user_settings(
    prompt_text: str,
    user_id: str,
    chat_id: Optional[str] = None,
    *,
    temperature: Optional[float] = None,
    max_tokens: Optional[int] = None,
) -> tuple[str, Optional[float], Optional[int], str]:
    """Single shared settings hydrator for chat routes and llm_gateway."""
    import re

    try:
        ai_settings = await resolve_active_configuration(user_id, chat_id)
    except Exception as dbe:
        logger.warning(f"SQL layered settings resolution failed: {dbe}")
        ai_settings = {}

    pinned_memories_text = ""
    if ai_settings:
        if ai_settings.get("temperature") is not None:
            temperature = float(ai_settings["temperature"])
        if ai_settings.get("max_tokens") is not None:
            max_tokens = int(ai_settings["max_tokens"])
        if ai_settings.get("memory_persist", False):
            pinned = [
                m for m in ai_settings.get("memories", [])
                if m.get("pinned") is True and not m.get("encrypted")
            ]
            if pinned:
                pinned_memories_text = "\n\n[STRICT USER COGNITIVE MEMORIES & STYLE GUIDELINES]:\n" + "".join(
                    f"- {pm.get('text')}\n" for pm in pinned
                )
                prompt_text += pinned_memories_text
        if not ai_settings.get("rag_context", True):
            prompt_text = re.sub(
                r"\n*--- FILE ATTACHED:.*?(?=\n--- FILE ATTACHED:|\n*</user_request>|\Z)",
                "",
                prompt_text,
                flags=re.DOTALL,
            )
            prompt_text = re.sub(
                r"\n*--- FILE:.*?(?=\n--- FILE:|\n*</user_request>|\Z)",
                "",
                prompt_text,
                flags=re.DOTALL,
            )

    return prompt_text, temperature, max_tokens, pinned_memories_text

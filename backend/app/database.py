import logging
from urllib.parse import urlsplit, urlunsplit
from motor.motor_asyncio import AsyncIOMotorClient, AsyncIOMotorDatabase
from pymongo import ASCENDING, DESCENDING
from pymongo.errors import OperationFailure
from app.config import get_settings

logger = logging.getLogger(__name__)

_client: AsyncIOMotorClient | None = None
_database: AsyncIOMotorDatabase | None = None


def _redact_mongo_uri(uri: str) -> str:
    """Return a log-safe Mongo URI with credentials removed."""
    try:
        parsed = urlsplit(uri)
        if not parsed.username and not parsed.password:
            return uri
        host = parsed.hostname or ""
        if parsed.port:
            host = f"{host}:{parsed.port}"
        return urlunsplit((parsed.scheme, host, parsed.path, parsed.query, parsed.fragment))
    except Exception:
        return "<invalid mongo uri>"


async def _ensure_user_sessions_ttl_index(
    db: AsyncIOMotorDatabase, ttl_seconds: int
) -> None:
    """Create or update the user_sessions TTL index when SESSION_TTL_DAYS changes."""
    try:
        await db.user_sessions.create_index(
            [("created_at", ASCENDING)],
            expireAfterSeconds=ttl_seconds,
        )
    except OperationFailure as exc:
        if exc.code != 85:  # IndexOptionsConflict
            raise
        logger.info(
            "Updating user_sessions TTL index expireAfterSeconds to %ss via collMod.",
            ttl_seconds,
        )
        await db.command(
            {
                "collMod": "user_sessions",
                "index": {
                    "keyPattern": {"created_at": 1},
                    "expireAfterSeconds": ttl_seconds,
                },
            }
        )


async def connect_to_mongo() -> None:
    """Initialize MongoDB connection and create indexes."""
    global _client, _database
    settings = get_settings()

    logger.info("Connecting to MongoDB at %s...", _redact_mongo_uri(settings.MONGO_URI))
    client_kwargs: dict = {
        "serverSelectionTimeoutMS": 5000,
        "connectTimeoutMS": 5000,
        "socketTimeoutMS": 15000,
        "retryWrites": True,
        "tz_aware": True,
    }
    if settings.is_production and "tls=" not in settings.MONGO_URI and "ssl=" not in settings.MONGO_URI:
        client_kwargs["tls"] = True

    _client = AsyncIOMotorClient(settings.MONGO_URI, **client_kwargs)
    _database = _client[settings.DB_NAME]

    try:
        await _client.admin.command("ping")
        logger.info("📡 Database Ping Successful!")
    except Exception as e:
        logger.error(f"❌ Database Ping Failed: {e}")
        _client.close()
        _client = None
        _database = None
        raise

    import asyncio

    # Create independent indexes concurrently to speed up server cold start
    await asyncio.gather(
        _database.users.create_index([("email", ASCENDING)], unique=True),
        _database.chats.create_index([("chat_id", ASCENDING)], unique=True),
        _database.chats.create_index([("user_id", ASCENDING), ("created_at", DESCENDING)]),
        _database.chats.create_index([("user_id", ASCENDING), ("updated_at", DESCENDING)]),
        _database.messages.create_index([("message_id", ASCENDING)], unique=True),
        _database.messages.create_index([("chat_id", ASCENDING), ("timestamp", ASCENDING)]),
        _database.messages.create_index(
            [("chat_id", ASCENDING), ("deleted", ASCENDING), ("timestamp", ASCENDING)]
        ),
        _database.notifications.create_index([("user_id", ASCENDING), ("created_at", DESCENDING)]),
        _database.files.create_index([("file_id", ASCENDING)], unique=True),
        _database.files.create_index([("user_id", ASCENDING), ("created_at", DESCENDING)]),
        _database.plans.create_index([("id", ASCENDING)], unique=True),
        _database.plans.create_index([("user_id", ASCENDING), ("created_at", DESCENDING)]),
        _database.plan_events.create_index([("run_id", ASCENDING), ("seq", ASCENDING)], unique=True),
        _database.plan_events.create_index([("plan_id", ASCENDING), ("seq", ASCENDING)]),
        _database.sync_logs.create_index(
            [("user_id", ASCENDING), ("device_id", ASCENDING), ("vector_clock", ASCENDING)]
        ),
        _database.security_logs.create_index([("timestamp", DESCENDING)]),
        _database.audit_logs.create_index([("timestamp", DESCENDING)]),
        _database.orchestration_events.create_index([("workflow_id", ASCENDING)]),
        _database.orchestration_logs.create_index([("timestamp", DESCENDING)]),
        _database.workflows.create_index([("workflow_id", ASCENDING)], unique=True),
        _database.workflow_runs.create_index([("user_id", ASCENDING), ("run_id", ASCENDING)]),
        _database.user_sessions.create_index([("user_id", ASCENDING), ("revoked", ASCENDING)]),
        _database.user_sessions.create_index([("session_token_hash", ASCENDING)]),
        _ensure_user_sessions_ttl_index(
            _database, settings.SESSION_TTL_DAYS * 86400
        ),
        _database.collections.create_index([("collection_id", ASCENDING)], unique=True),
        _database.collections.create_index([("user_id", ASCENDING), ("updated_at", DESCENDING)]),
        _database.tasks.create_index([("task_id", ASCENDING)], unique=True),
        _database.tasks.create_index([("state", ASCENDING)]),
        _database.support_tickets.create_index([("ticket_id", ASCENDING)], unique=True),
        _database.support_tickets.create_index([("user_id", ASCENDING), ("updated_at", DESCENDING)]),
        _database.support_tickets.create_index([("status", ASCENDING), ("updated_at", DESCENDING)]),
        _database.subscription_history.create_index([("user_id", ASCENDING), ("ended_at", DESCENDING)]),
        _database.temporary_session_overrides.create_index([("expires_at", ASCENDING)], expireAfterSeconds=0),
        _database.settings_audit_logs.create_index([("user_id", ASCENDING), ("version", DESCENDING)]),
        _database.agent_monthly_usage.create_index([("user_id", ASCENDING), ("month_key", ASCENDING)], unique=True),
    )

    logger.info(f"Connected to MongoDB database: {settings.DB_NAME}")


async def close_mongo_connection() -> None:
    """Close MongoDB connection."""
    global _client, _database
    if _client:
        _client.close()
        _client = None
        _database = None
        logger.info("MongoDB connection closed.")


def get_database() -> AsyncIOMotorDatabase:
    """Get the database instance."""
    if _database is None:
        raise RuntimeError("Database not initialized. Call connect_to_mongo() first.")
    return _database


async def get_db() -> AsyncIOMotorDatabase:
    """Async alias for get_database()."""
    return get_database()

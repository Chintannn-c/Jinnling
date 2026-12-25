import logging
from contextlib import asynccontextmanager
from pathlib import Path
import uuid
from fastapi import FastAPI, Request, Depends, HTTPException
from fastapi.responses import JSONResponse, FileResponse
from fastapi.middleware.cors import CORSMiddleware
import os
import asyncio
from app.config import get_settings
from app.database import connect_to_mongo, close_mongo_connection, get_db, get_database
from app.routes.deps import get_current_user_id, hash_token, require_admin as _require_admin
from app.services.task_engine import task_engine
from app.routes import agent, chat, history, upload, auth, notifications, storage, execution, planning, sync, security, critic, editor, analytics, tools, support, collections, approvals
from app.services.socket_manager import manager as socket_manager
from app.logging_config import setup_logging
from app.middleware import ProductionSecurityMiddleware, RateLimitMiddleware
from fastapi import WebSocket, WebSocketDisconnect
from slowapi import _rate_limit_exceeded_handler
from slowapi.errors import RateLimitExceeded
from app.limiter import limiter
from app.services.tracing_service import init_tracing, shutdown_tracing

# Initialize Production Logging
setup_logging()
logger = logging.getLogger(__name__)
settings = get_settings()
WEB_ROOT = Path(__file__).resolve().parent / "static_web"


def _safe_static_file(relative_path: str) -> Path | None:
    """Resolve a SPA static path without allowing traversal outside static_web."""
    try:
        web_root = WEB_ROOT.resolve()
        candidate = (web_root / relative_path).resolve()
        candidate.relative_to(web_root)
    except ValueError:
        logger.warning("Blocked static path traversal attempt: %s", relative_path)
        return None
    except Exception as exc:
        logger.warning("Failed to resolve static path %s: %s", relative_path, exc)
        return None

    return candidate if candidate.is_file() else None

# STARTUP DIAGNOSTICS
logger.info(f"🔍 [DIAGNOSTIC] RAILWAY_PORT: {os.environ.get('PORT')}")
logger.info(f"🔍 [DIAGNOSTIC] ENVIRONMENT: {os.environ.get('RAILWAY_ENVIRONMENT', 'unknown')}")

@asynccontextmanager
async def lifespan(app: FastAPI):
    """Application lifecycle: startup and shutdown."""
    logger.info("🚩 [STARTUP] Phase 1: Initializing Lifecycle...")
    init_tracing()
    settings = get_settings()
    settings.validate_production_safety()

    logger.info(f"🚩 [STARTUP] Connecting to MongoDB (DB: {settings.DB_NAME})...")
    await connect_to_mongo()
    logger.info("✅ [STARTUP] MongoDB Connection: SUCCESS")

    try:
        from app.services.redis_service import redis_service
        await redis_service.connect()
        app.state.redis = redis_service
    except Exception as e:
        logger.warning(f"⚠️ [STARTUP] Redis Connection: OPTIONAL FAILURE - {e}")
        app.state.redis = None

    os.makedirs(settings.ARTIFACTS_PATH, exist_ok=True)
    os.makedirs(settings.UPLOAD_PATH, exist_ok=True)
    await task_engine.start(num_workers=3)

    try:
        db = get_database()
        from app.services.audit_logger import audit_logger
        await audit_logger.initialize(db)
    except Exception as e:
        logger.warning(f"⚠️ Audit logger DB init warning: {e}")

    # 4. Background Tasks
    logger.info("🚩 [STARTUP] Phase 5: Starting Background Workers...")
    async def heartbeat():
        try:
            while True:
                await asyncio.sleep(30)
                await socket_manager.send_heartbeat()
        except asyncio.CancelledError:
            pass
    
    heartbeat_task = asyncio.create_task(heartbeat())
    logger.info("✅ [STARTUP] Heartbeat system: ACTIVE")

    redis_sub_task = None
    if getattr(app.state, "redis", None) and app.state.redis._redis is not None:
        async def _redis_pubsub_listener():
            import json as _json
            import redis.asyncio as _aioredis
            from app.services.llm_gateway import STREAM_CANCEL_CHANNEL, active_streams
            # Dedicated client with no read timeout so idle pub/sub never drops after 5s.
            sub_client = _aioredis.from_url(
                get_settings().REDIS_URL,
                decode_responses=True,
                socket_connect_timeout=5.0,
                socket_timeout=None,
                health_check_interval=30,
            )
            pubsub = sub_client.pubsub()
            try:
                await pubsub.subscribe(STREAM_CANCEL_CHANNEL)
                await pubsub.psubscribe("notifications:user:*")
                async for message in pubsub.listen():
                    mtype = message.get("type")
                    if mtype not in ("message", "pmessage"):
                        continue
                    channel = str(message.get("channel") or "")
                    try:
                        data = _json.loads(message.get("data") or "{}")
                    except Exception:
                        continue
                    if channel == STREAM_CANCEL_CHANNEL:
                        cid = data.get("chat_id")
                        ev = active_streams.get(cid) if cid else None
                        if ev is not None:
                            if data.get("discard_partial"):
                                from app.services.llm_gateway import _discard_on_cancel
                                _discard_on_cancel.add(ev)
                            ev.set()
                    elif channel.startswith("notifications:user:"):
                        uid = channel.split("notifications:user:", 1)[1]
                        if uid:
                            await socket_manager.broadcast_to_user(uid, data)
            except asyncio.CancelledError:
                pass
            except Exception as exc:
                logger.warning("Redis pubsub listener stopped: %s", exc)
            finally:
                try:
                    await pubsub.aclose()
                except Exception:
                    pass
                try:
                    await sub_client.aclose()
                except Exception:
                    pass

        redis_sub_task = asyncio.create_task(_redis_pubsub_listener())
        logger.info("✅ [STARTUP] Redis Pub/Sub cross-worker sync: ACTIVE")

    logger.info("🚀 [STARTUP] COMPLETE: Jinnling 2.0 — Collaborative Multi-Agent Engine ready.")

    if settings.LOCAL_LLM_ENABLED and not os.environ.get("PYTEST_CURRENT_TEST"):
        try:
            from app.services.local_inference_provider import local_inference_provider
            ok, served = await local_inference_provider.health_check(use_cache=False)
            logger.info("Local LLM warmup: available=%s model=%s", ok, served)
        except Exception as exc:
            logger.warning("Local LLM warmup failed: %s", exc)

    ngrok_tunnel = None
    if settings.ENABLE_NGROK and not settings.is_production and not os.environ.get("PYTEST_CURRENT_TEST"):
        try:
            from pyngrok import ngrok
            if settings.NGROK_AUTH_TOKEN.strip():
                ngrok.set_auth_token(settings.NGROK_AUTH_TOKEN.strip())
            port = int(os.environ.get("PORT", 8000))
            domain = settings.NGROK_DOMAIN.strip() or None
            ngrok_tunnel = await asyncio.to_thread(ngrok.connect, port, proto="http", domain=domain)
            pub_url = ngrok_tunnel.public_url
            logger.info("🌐 [NGROK] Public URL: %s", pub_url)
            logger.info("🌐 [NGROK] Flutter   : flutter run --dart-define=BASE_URL=%s", pub_url)
        except Exception as exc:
            logger.warning("⚠️ [NGROK] Tunnel failed to start (continuing locally): %s", exc)

    yield
    # Shutdown
    logger.info("🛑 [SHUTDOWN] Cleanup initiated.")
    if ngrok_tunnel is not None:
        try:
            from pyngrok import ngrok
            await asyncio.to_thread(ngrok.disconnect, ngrok_tunnel.public_url)
        except Exception:
            pass
    heartbeat_task.cancel()
    if redis_sub_task is not None:
        redis_sub_task.cancel()
    await task_engine.stop()
    from app.services.http_client import close_http_clients
    await close_http_clients()
    from app.services.redis_service import redis_service
    await redis_service.close()
    await close_mongo_connection()
    shutdown_tracing()
    logger.info("🛑 [SHUTDOWN] Finished.")


app = FastAPI(
    title="Jinnling API",
    description="Real-time AI coding assistant backend",
    version="1.1.0",
    lifespan=lifespan,
)

# 1. Immediate Health Check (High Priority & Non-Blocking)
@app.get("/api/health")
async def health_check():
    """Health check verifying database readiness."""
    try:
        db = get_database()
        await db.command("ping")
    except Exception:
        return JSONResponse(status_code=503, content={"status": "unhealthy", "database": "disconnected"})
    return {
        "status": "healthy",
        "service": "Jinnling API",
        "timestamp": os.environ.get("RAILWAY_DEPLOY_TIMESTAMP", "local"),
        "port": os.environ.get("PORT", "8000"),
    }

# 2. Public Traffic Tracker
@app.middleware("http")
async def log_requests(request: Request, call_next):
    logger.info(f"🌐 [REQUEST] {request.method} {request.url.path} | Host: {request.headers.get('host')}")
    response = await call_next(request)
    return response

# 3. Global Exception Interceptor
@app.exception_handler(Exception)
async def global_exception_handler(request: Request, exc: Exception):
    error_id = str(uuid.uuid4())
    logger.error(
        "Unhandled error %s while processing %s %s",
        error_id,
        request.method,
        request.url.path,
        exc_info=True,
    )
    return JSONResponse(
        status_code=500,
        content={"detail": "Internal Server Error", "error_id": error_id}
    )

@app.get("/api/health/detailed")
async def detailed_health_check():
    """Deep health check for manual diagnostics."""
    from app.database import get_db
    db_status = "disconnected"
    try:
        db = await get_db()
        await db.command("ping")
        db_status = "connected"
    except Exception:
        db_status = "error"

    return {
        "status": "online",
        "database": db_status,
        "redis": "connected" if hasattr(app.state, 'redis') and app.state.redis else "not_configured"
    }

# ── Orchestration Dashboard APIs (Protected) ──
@app.get("/api/orchestration/stats")
async def orchestration_stats(current_user_id: str = Depends(_require_admin)):
    """Live orchestration metrics for the cockpit (admin only)."""
    from app.services.orchestrator_service import orchestrator
    from app.services.agent_permissions import permission_manager
    from app.services.approval_gates import approval_gate_manager
    stats = orchestrator.get_orchestration_stats()
    stats["permissions"] = permission_manager.get_stats()
    stats["approval_gates"] = approval_gate_manager.get_stats()
    return stats


@app.get("/api/orchestration/security")
async def security_dashboard(current_user_id: str = Depends(_require_admin)):
    """Security Operations Center (SOC) data (admin only)."""
    from app.services.security_gateway import security_gateway
    return security_gateway.get_stats()

@app.get("/api/orchestration/audit")
async def audit_trail(current_user_id: str = Depends(_require_admin)):
    """Recent audit events for forensic inspection (admin only)."""
    from app.services.audit_logger import audit_logger
    return {
        "recent_events": audit_logger.get_recent(30),
        "stats": audit_logger.get_stats(),
        "chain_integrity": audit_logger.verify_chain_integrity(),
    }

@app.get("/api/orchestration/workflows")
async def list_workflows(current_user_id: str = Depends(_require_admin)):
    """List all active workflows (admin only)."""
    return {"workflows": []}


@app.get("/")
async def root(request: Request):
    """Serve SPA index or API status."""
    index_path = WEB_ROOT / "index.html"
    if index_path.exists():
        return FileResponse(index_path)
    return {"status": "ok", "service": "Jinnling API", "message": "SPA Index not found"}

# 2. Rate Limiting
app.state.limiter = limiter
app.add_exception_handler(RateLimitExceeded, _rate_limit_exceeded_handler)

# 3. Middlewares
# Security & Monitoring (Using pure ASGI middleware to support file uploads)
app.add_middleware(ProductionSecurityMiddleware)
app.add_middleware(RateLimitMiddleware)

# CORS (Must be outer layer)
origins = settings.allowed_origins
cors_regex = None
if not settings.is_production and "*" not in origins:
    cors_regex = (
        r"^https?://(localhost|127\.0\.0\.1)(:\d+)?$"
        r"|^https://[a-z0-9-]+\.ngrok-free\.(app|dev)$"
        r"|^https://[a-z0-9-]+\.ngrok\.io$"
    )

app.add_middleware(
    CORSMiddleware,
    allow_origins=origins,
    allow_origin_regex=cors_regex,
    allow_credentials="*" not in origins,
    allow_methods=["*"],
    allow_headers=["*"],
    expose_headers=["*"],
)

# Register routes
app.include_router(agent.router)
app.include_router(agent.plans_router)
app.include_router(chat.router)
app.include_router(history.router)
app.include_router(upload.router)
app.include_router(auth.router)
app.include_router(notifications.router)
app.include_router(storage.router)
app.include_router(execution.router)
app.include_router(planning.router)
app.include_router(sync.router)
app.include_router(security.router)
app.include_router(critic.router)
app.include_router(editor.router)
app.include_router(analytics.router)
app.include_router(tools.router)
app.include_router(support.router)
app.include_router(collections.router)
app.include_router(approvals.router)

@app.websocket("/ws/{user_id}")
async def websocket_endpoint(websocket: WebSocket, user_id: str, token: str | None = None):
    # Security: Verify JWT token before allowing connection
    if not token:
        logger.warning(f"❌ WebSocket connection rejected for {user_id}: Missing token")
        await websocket.close(code=1008)  # Policy Violation
        return
        
    try:
        from jose import jwt
        from app.services.redis_service import redis_service

        settings = get_settings()
        payload = jwt.decode(token, settings.JWT_SECRET, algorithms=[settings.JWT_ALGORITHM])
        token_user_id = payload.get("sub")
        if token_user_id != user_id:
            logger.warning(f"❌ WebSocket connection rejected for {user_id}: Token mismatch")
            await websocket.close(code=1008)
            return

        token_hash = hash_token(token)

        if await redis_service.get(f"revoked_token:{token_hash}"):
            logger.warning(f"❌ WebSocket connection rejected for {user_id}: Session revoked in Redis")
            await websocket.close(code=1008)
            return

        db = get_database()
        session = await db.user_sessions.find_one({"session_token_hash": token_hash})
        if not session or session.get("revoked"):
            await redis_service.set(f"revoked_token:{token_hash}", True, expire_seconds=3600)
            logger.warning(f"❌ WebSocket connection rejected for {user_id}: Session missing or revoked")
            await websocket.close(code=1008)
            return
            
    except Exception as e:
        logger.warning(f"❌ WebSocket connection rejected for {user_id}: Invalid token ({e})")
        await websocket.close(code=1008)
        return
        
    # Connect and associate with token hash
    await socket_manager.connect(websocket, user_id, token_hash=token_hash)
    try:
        while True:
            # Keep connection alive
            await websocket.receive_text()
    except WebSocketDisconnect:
        socket_manager.disconnect(websocket, user_id)
    except Exception as e:
        logger.error(f"WebSocket Error for {user_id}: {e}")
        socket_manager.disconnect(websocket, user_id)

# Exception Handlers
@app.exception_handler(404)
async def not_found_handler(request: Request, exc):
    """Catch-all to support Flutter Web routing, but exclude API and Docs."""
    # 1. API/Docs should return JSON 404
    if any(request.url.path.startswith(p) for p in ["/api", "/ws", "/docs", "/redoc", "/openapi.json"]):
        return JSONResponse(
            status_code=404,
            content={"detail": f"Route not found: {request.url.path}"}
        )
    
    # 2. Check if it's a static file request
    # Flutter Web builds place assets, main.dart.js, etc. in the static_web folder
    path = request.url.path.lstrip("/")
    
    if path:
        static_file = _safe_static_file(path)
        if static_file:
            return FileResponse(static_file)

    # 3. Default to SPA index for root or client-side routes
    index_path = WEB_ROOT / "index.html"
    if index_path.exists():
        return FileResponse(index_path)
        
    return JSONResponse(status_code=404, content={"detail": "Resource not found"})


logger.info("🚀 Jinnling Module Loaded Successfully")

if __name__ == "__main__":
    import uvicorn
    import os
    
    # Aggressive Port Detection
    env_port = os.environ.get("PORT")
    # Also check for RAILWAY_TCP_PROXY_PORT just in case
    proxy_port = os.environ.get("RAILWAY_TCP_PROXY_PORT")
    
    final_port = 3000
    if env_port:
        final_port = int(env_port)
        logger.info("Using PORT from environment: %s", final_port)
    elif proxy_port:
        final_port = int(proxy_port)
        logger.info("Using RAILWAY_TCP_PROXY_PORT: %s", final_port)
    else:
        logger.warning("No port found in environment, defaulting to 3000")

    uvicorn.run("app.main:app", host="0.0.0.0", port=final_port, log_level="info", proxy_headers=True)  # nosec

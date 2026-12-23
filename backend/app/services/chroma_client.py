"""Single shared ChromaDB client singleton to avoid dual PersistentClient file locks."""

import logging
import os
import threading
from urllib.parse import urlparse

from app.config import get_settings

try:
    import chromadb
    from chromadb.config import Settings as ChromaSettings
except ImportError:
    chromadb = None
    ChromaSettings = None

logger = logging.getLogger(__name__)

_lock = threading.Lock()
_client = None
_initialized = False


def get_chroma_client():
    """Return a single process-wide ChromaDB client (HTTP when reachable, else local PersistentClient)."""
    global _client, _initialized
    if _initialized:
        return _client

    with _lock:
        if _initialized:
            return _client
        _initialized = True

        if chromadb is None or ChromaSettings is None:
            logger.warning("ChromaDB is not installed. Vector features are disabled.")
            return None

        settings = get_settings()
        use_http = False
        host = "localhost"
        port = 8000

        raw_url = (settings.CHROMADB_URL or "").strip()
        if raw_url.lower().startswith(("http://", "https://")):
            import httpx

            base_url = raw_url.rstrip("/")
            parsed = urlparse(base_url)
            host = parsed.hostname or "localhost"
            port = parsed.port or 8000
            for hb_path in ("/api/v2/heartbeat", "/api/v1/heartbeat"):
                try:
                    resp = httpx.get(f"{base_url}{hb_path}", timeout=0.5)
                    if resp.status_code == 200 and "heartbeat" in resp.text.lower():
                        use_http = True
                        break
                except Exception:
                    pass
            if not use_http:
                logger.warning(
                    "ChromaDB HTTP server at %s:%s did not respond to heartbeat; falling back to local PersistentClient.",
                    host,
                    port,
                )
        elif raw_url and raw_url.lower() not in {"local", "none", "embedded", "disk"}:
            logger.warning(
                "Unrecognized CHROMADB_URL '%s'; expected http(s)://... or 'local'. Using local PersistentClient.",
                raw_url,
            )

        try:
            chroma_settings = ChromaSettings(allow_reset=True, anonymized_telemetry=False)
            if use_http:
                _client = chromadb.HttpClient(host=host, port=port, settings=chroma_settings)
                logger.info("ChromaDB connected via HTTP: %s:%s", host, port)
            else:
                db_path = os.path.join(settings.ARTIFACTS_PATH, "chroma_db")
                os.makedirs(db_path, exist_ok=True)
                _client = chromadb.PersistentClient(path=db_path, settings=chroma_settings)
                logger.info("ChromaDB initialized locally at: %s", db_path)
        except Exception as exc:
            logger.error("Failed to initialize shared ChromaDB client: %s", exc)
            _client = None

        return _client

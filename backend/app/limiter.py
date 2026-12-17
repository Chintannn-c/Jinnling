from slowapi import Limiter
from slowapi.util import get_remote_address
from app.config import get_settings

_settings = get_settings()

# Shared rate limiter instance (backed by Redis when REDIS_URL is configured)
limiter = Limiter(
    key_func=get_remote_address,
    storage_uri=_settings.REDIS_URL or "memory://",
)

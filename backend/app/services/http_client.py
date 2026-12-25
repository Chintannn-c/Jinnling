"""Shared pooled httpx.AsyncClient instances for outbound provider calls."""

from __future__ import annotations

import httpx

_clients: dict[float, httpx.AsyncClient] = {}


def get_http_client(timeout: float = 60.0) -> httpx.AsyncClient:
    """Return a shared pooled AsyncClient keyed by timeout."""
    key = float(timeout)
    client = _clients.get(key)
    if client is None or getattr(client, "is_closed", False):
        client = httpx.AsyncClient(
            timeout=key,
            limits=httpx.Limits(max_connections=100, max_keepalive_connections=20),
        )
        _clients[key] = client
    return client


async def close_http_clients() -> None:
    """Close all shared pooled AsyncClient instances on application shutdown."""
    clients = list(_clients.values())
    _clients.clear()
    for client in clients:
        aclose = getattr(client, "aclose", None)
        if aclose is not None and not getattr(client, "is_closed", False):
            try:
                await aclose()
            except RuntimeError:
                pass

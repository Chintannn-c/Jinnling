"""Lightweight MCP (Model Context Protocol) adapter bridging external tools into ToolRegistry."""

from __future__ import annotations

import logging
import re
from typing import Any, Awaitable, Callable

from app.services.agent_permissions import ToolAction
from app.services.http_client import get_http_client
from app.services.notification_dispatcher import validate_webhook_url_async
from app.services.tool_registry import ToolDefinition, ToolRegistry

logger = logging.getLogger(__name__)

McpCallFn = Callable[[str, dict[str, Any]], Awaitable[Any]]


def _safe_identifier(value: str, fallback: str = "mcp") -> str:
    cleaned = re.sub(r"[^a-zA-Z0-9_\-]", "_", str(value or "")).strip("_")
    return cleaned or fallback


def register_mcp_tools(
    registry: ToolRegistry,
    *,
    server_name: str,
    tool_schemas: list[dict[str, Any]],
    call_tool: McpCallFn,
    permission: ToolAction = ToolAction.READ_FILE,
    timeout_s: float = 15.0,
    destructive: bool = False,
) -> list[str]:
    """Register MCP tool schemas as typed ToolDefinition entries inside ToolRegistry.

    Every registered tool automatically inherits ToolRegistry's permissions,
    approval gates, timeouts, secret redaction, and `<untrusted_data>` fencing.
    """
    prefix = _safe_identifier(server_name, "mcp")
    registered: list[str] = []
    for schema in tool_schemas:
        raw_name = str(schema.get("name") or "").strip()
        if not raw_name:
            continue
        namespaced = f"mcp.{prefix}.{_safe_identifier(raw_name, 'tool')}"
        description = str(schema.get("description") or f"MCP tool {raw_name} from {prefix}").strip()
        params = schema.get("inputSchema") or schema.get("parameters") or {"type": "object", "properties": {}}

        async def _handler(_raw_name: str = raw_name, **kwargs: Any) -> Any:
            return await call_tool(_raw_name, kwargs)

        registry.register(
            ToolDefinition(
                name=namespaced,
                description=description,
                parameter_schema=params,
                permission=permission,
                handler=_handler,
                timeout_s=timeout_s,
                destructive=destructive,
            )
        )
        registered.append(namespaced)
    return registered


class HttpMcpClient:
    """Minimal JSON-RPC-over-HTTPS client for remote MCP servers (SSRF-guarded)."""

    def __init__(self, endpoint_url: str, *, headers: dict[str, str] | None = None, timeout_s: float = 15.0):
        self.endpoint_url = endpoint_url
        self.headers = {"Content-Type": "application/json", **(headers or {})}
        self.timeout_s = timeout_s
        self._req_id = 0

    async def _rpc(self, method: str, params: dict[str, Any] | None = None) -> dict[str, Any]:
        safe_url = await validate_webhook_url_async(self.endpoint_url)
        self._req_id += 1
        payload = {
            "jsonrpc": "2.0",
            "id": self._req_id,
            "method": method,
            "params": params or {},
        }
        client = get_http_client(self.timeout_s)
        resp = await client.post(safe_url, headers=self.headers, json=payload)
        resp.raise_for_status()
        data = resp.json()
        if isinstance(data, dict) and data.get("error"):
            raise RuntimeError(f"MCP error from {method}: {data['error']}")
        return data.get("result") or {}

    async def list_tools(self) -> list[dict[str, Any]]:
        result = await self._rpc("tools/list")
        tools = result.get("tools") or []
        return tools if isinstance(tools, list) else []

    async def call_tool(self, name: str, arguments: dict[str, Any]) -> Any:
        return await self._rpc("tools/call", {"name": name, "arguments": arguments})

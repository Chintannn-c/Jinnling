"""Shared terminal logger for every LLM call across providers and orchestration.

Uses Python's `contextvars` to correlate all calls belonging to a single user
request (chat stream, deep mode, planning, DAG execution, retries, fallbacks)
and emits structured single-line JSON INFO logs directly to the uvicorn terminal,
matching the rest of the FastAPI server logs:

    {"timestamp": "2026-12-23T09:25:10.123456Z", "level": "INFO", "name": "jinnling.llm", "event": "llm_call", "req": "a1b2", "stage": "deep/reviewer", "provider": "gemini", "model": "gemini-2.5-flash", "tokens": {"in": 1240, "out": 356, "total": 1596, "estimated": false}, "duration_s": 2.4, "status": "ok"}
    {"timestamp": "2026-12-23T09:25:12.523456Z", "level": "INFO", "name": "jinnling.llm", "event": "llm_summary", "req": "a1b2", "calls": 3, "tokens": {"in": 2400, "out": 820, "total": 3220, "estimated": false}, "duration_s": 4.1}

Never logs API keys, prompts, or responses. Controlled via LLM_LOG=true/false.
"""

from contextlib import contextmanager
from contextvars import ContextVar
from dataclasses import dataclass, field
from datetime import datetime, timezone
import json
import logging
import os
import re
import sys
import time
from typing import Any, Optional
from uuid import uuid4

from app.config import get_settings

logger = logging.getLogger("jinnling.llm")


def _ensure_console_handler() -> None:
    """Guarantee INFO lines print plainly to the uvicorn terminal on Windows (--reload)."""
    if getattr(logger, "_jinnling_configured", False):
        return
    handler = logging.StreamHandler(sys.stdout)
    handler.setLevel(logging.INFO)
    handler.setFormatter(logging.Formatter("%(message)s"))
    logger.setLevel(logging.INFO)
    logger.addHandler(handler)
    # Prevent duplicate copies from the root logger handler.
    logger.propagate = False
    logger._jinnling_configured = True  # type: ignore[attr-defined]


_ensure_console_handler()


def _utc_iso_now() -> str:
    return datetime.now(timezone.utc).isoformat().replace("+00:00", "Z")


def _emit_json(payload: dict[str, Any]) -> None:
    _ensure_console_handler()
    logger.info("%s", json.dumps(payload, ensure_ascii=False))


def is_llm_log_enabled() -> bool:
    """Check LLM_LOG env / settings dynamically so runtime toggles and tests work."""
    raw = os.getenv("LLM_LOG")
    if raw is not None:
        return raw.strip().lower() not in {"0", "false", "no", "off"}
    try:
        return bool(get_settings().LLM_LOG)
    except Exception:
        return True


@dataclass
class _RequestSummary:
    req_id: str
    started_at: float = field(default_factory=time.perf_counter)
    calls: int = 0
    in_tokens: int = 0
    out_tokens: int = 0
    total_tokens: int = 0
    has_any_tokens: bool = False
    has_estimate: bool = False


_SECRET_RE = re.compile(
    r"\b(AIza[0-9A-Za-z\-_]{10,}|gsk_[0-9A-Za-z]{10,}|sk-[0-9A-Za-z\-_]{10,}|"
    r"mstrl_[0-9A-Za-z\-_]{10,}|hf_[0-9A-Za-z]{10,}|tvly-[0-9A-Za-z\-_]{10,})\b"
)
_current_req: ContextVar[Optional[_RequestSummary]] = ContextVar("llm_req", default=None)
_current_stage: ContextVar[str] = ContextVar("llm_stage", default="chat")


def _new_req_id() -> str:
    return uuid4().hex[:4]


@contextmanager
def llm_request_scope(req_id: Optional[str] = None, stage: str = "chat"):
    """Open a request scope that tracks all nested LLM calls and logs a summary on exit."""
    existing = _current_req.get()
    if existing is not None:
        tok_stage = _current_stage.set(stage)
        try:
            yield existing.req_id
        finally:
            _current_stage.reset(tok_stage)
        return

    summary = _RequestSummary(req_id=(req_id or _new_req_id())[:8])
    tok_req = _current_req.set(summary)
    tok_stage = _current_stage.set(stage)
    try:
        yield summary.req_id
    finally:
        elapsed = time.perf_counter() - summary.started_at
        if summary.calls > 0 and is_llm_log_enabled():
            _emit_json({
                "timestamp": _utc_iso_now(),
                "level": "INFO",
                "name": logger.name,
                "event": "llm_summary",
                "req": summary.req_id,
                "calls": summary.calls,
                "tokens": {
                    "in": summary.in_tokens if summary.has_any_tokens else None,
                    "out": summary.out_tokens if summary.has_any_tokens else None,
                    "total": summary.total_tokens if summary.has_any_tokens else None,
                    "estimated": summary.has_estimate,
                },
                "duration_s": round(max(0.0, elapsed), 2),
            })
        _current_stage.reset(tok_stage)
        _current_req.reset(tok_req)


@contextmanager
def llm_stage(stage: str):
    """Tag nested LLM calls with a stage label (e.g., deep/reviewer, plan/generate)."""
    token = _current_stage.set(stage)
    try:
        yield
    finally:
        _current_stage.reset(token)


def log_llm_call(
    *,
    provider: str,
    model_requested: str,
    model_reported: Optional[str] = None,
    input_tokens: Optional[int] = None,
    output_tokens: Optional[int] = None,
    total_tokens: Optional[int] = None,
    elapsed_s: float = 0.0,
    status: str = "ok",
    status_code: Optional[int] = None,
    error: Optional[str] = None,
    fallback_from: Optional[str] = None,
    retry: Optional[int] = None,
    estimated: bool = False,
    stage: Optional[str] = None,
) -> None:
    """Emit a single JSON INFO line for one finished LLM attempt."""
    summary = _current_req.get()
    req_id = summary.req_id if summary is not None else _new_req_id()

    if summary is not None:
        summary.calls += 1
        if input_tokens is not None or output_tokens is not None or total_tokens is not None:
            summary.has_any_tokens = True
            if estimated:
                summary.has_estimate = True
            i_tok = int(input_tokens or 0)
            o_tok = int(output_tokens or 0)
            t_tok = int(total_tokens) if total_tokens is not None else (i_tok + o_tok)
            summary.in_tokens += i_tok
            summary.out_tokens += o_tok
            summary.total_tokens += t_tok

    if not is_llm_log_enabled():
        return

    reported = (model_reported or "").strip()
    model_value = reported or model_requested or "unknown"
    t_val = total_tokens if total_tokens is not None else (
        (input_tokens or 0) + (output_tokens or 0)
        if (input_tokens is not None and output_tokens is not None)
        else None
    )

    payload: dict[str, Any] = {
        "timestamp": _utc_iso_now(),
        "level": "INFO" if status == "ok" else "ERROR",
        "name": logger.name,
        "event": "llm_call",
        "req": req_id,
        "stage": stage or _current_stage.get() or "chat",
        "provider": provider,
        "model": model_value,
    }
    if reported and model_requested and reported != model_requested:
        payload["model_requested"] = model_requested
    if fallback_from:
        payload["fallback_from"] = fallback_from
    payload["tokens"] = {
        "in": input_tokens,
        "out": output_tokens,
        "total": t_val,
        "estimated": estimated,
    }
    payload["duration_s"] = round(max(0.0, elapsed_s), 2)
    payload["status"] = status
    if retry is not None and retry > 0:
        payload["retry"] = retry
    if status_code is not None:
        payload["http_status"] = status_code
    if error:
        payload["error"] = _SECRET_RE.sub("[REDACTED]", " ".join(str(error).split()))[:120]

    _emit_json(payload)


def estimate_tokens(text: str) -> int:
    """Rough char/4 fallback estimate used only when marked with 'estimated': true."""
    if not text:
        return 0
    return max(1, (len(text) + 3) // 4)

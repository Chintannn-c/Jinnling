"""Shared terminal logger for every LLM call across providers and orchestration.

Uses Python's `contextvars` to correlate all calls belonging to a single user
request (chat stream, deep mode, planning, DAG execution, retries, fallbacks)
and emits clean single-line INFO logs directly to the uvicorn terminal:

    [LLM] 12:08:41 | req=a1b2 | deep/reviewer | provider=gemini | model=gemini-2.5-flash | in=1240 out=356 total=1596 | 2.4s | ok
    [LLM] 12:08:43 | req=a1b2 | summary | calls=3 | in=2400 out=820 total=3220 | 4.1s

Never logs API keys, prompts, or responses. Controlled via LLM_LOG=true/false.
"""

from contextlib import contextmanager
from contextvars import ContextVar
from dataclasses import dataclass, field
from datetime import datetime
import logging
import os
import re
import sys
import time
from typing import Optional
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
    # Prevent duplicate JSON-formatted copies from the root logger handler.
    logger.propagate = False
    logger._jinnling_configured = True  # type: ignore[attr-defined]


_ensure_console_handler()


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
            _ensure_console_handler()
            ts = datetime.now().strftime("%H:%M:%S")
            prefix = "~" if summary.has_estimate else ""
            if summary.has_any_tokens:
                tok_str = (
                    f"in={prefix}{summary.in_tokens} "
                    f"out={prefix}{summary.out_tokens} "
                    f"total={prefix}{summary.total_tokens}"
                )
            else:
                tok_str = "in=n/a out=n/a total=n/a"
            logger.info(
                "[LLM] %s | req=%s | summary | calls=%d | %s | %.1fs",
                ts,
                summary.req_id,
                summary.calls,
                tok_str,
                elapsed,
            )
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
    """Emit a single concise INFO line for one finished LLM attempt."""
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

    _ensure_console_handler()
    ts = datetime.now().strftime("%H:%M:%S")
    label = stage or _current_stage.get() or "chat"
    reported = (model_reported or "").strip()
    if reported and reported != model_requested:
        model_field = f"{reported} (req={model_requested})"
    else:
        model_field = reported or model_requested or "unknown"

    if fallback_from:
        model_field = f"{fallback_from}->{model_field}"

    prefix = "~" if estimated else ""
    if input_tokens is not None or output_tokens is not None or total_tokens is not None:
        i_str = f"{prefix}{input_tokens}" if input_tokens is not None else "n/a"
        o_str = f"{prefix}{output_tokens}" if output_tokens is not None else "n/a"
        t_val = total_tokens if total_tokens is not None else (
            (input_tokens or 0) + (output_tokens or 0)
            if (input_tokens is not None and output_tokens is not None)
            else None
        )
        t_str = f"{prefix}{t_val}" if t_val is not None else "n/a"
        tok_field = f"in={i_str} out={o_str} total={t_str}"
    else:
        tok_field = "in=n/a out=n/a total=n/a"

    status_parts = [status]
    if retry is not None and retry > 0:
        status_parts.append(f"retry={retry}")
    if status_code is not None:
        status_parts.append(f"http={status_code}")
    if error:
        # Short sanitized error without dumping prompts/responses/keys
        short_err = _SECRET_RE.sub("[REDACTED]", " ".join(str(error).split()))[:90]
        status_parts.append(short_err)

    logger.info(
        "[LLM] %s | req=%s | %s | provider=%s | model=%s | %s | %.1fs | %s",
        ts,
        req_id,
        label,
        provider,
        model_field,
        tok_field,
        max(0.0, elapsed_s),
        " ".join(status_parts),
    )


def estimate_tokens(text: str) -> int:
    """Rough char/4 fallback estimate used only when marked with '~'."""
    if not text:
        return 0
    return max(1, (len(text) + 3) // 4)

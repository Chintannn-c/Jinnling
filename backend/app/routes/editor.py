"""Editor backend endpoints: safe static linting, formatting, and inline AI completions."""

import ast
import asyncio
import json
import logging
import os
import re
import shutil
import subprocess
import sys
import tempfile
from typing import Literal

from fastapi import APIRouter, Depends, HTTPException, Request, status
from pydantic import BaseModel, Field

from app.limiter import limiter
from app.routes.deps import get_current_user_id

logger = logging.getLogger(__name__)
router = APIRouter(tags=["editor"])

MAX_CODE_BYTES = 50 * 1024  # 50 KB safety cap
MAX_PREFIX_CHARS = 4000
MAX_SUFFIX_CHARS = 1000
SUBPROCESS_TIMEOUT_S = 5.0
AI_COMPLETE_TIMEOUT_S = 4.0

MONACO_NATIVE_LINT_LANGS = {"javascript", "js", "typescript", "ts", "json", "html", "css"}
MONACO_NATIVE_FORMAT_LANGS = {"javascript", "js", "typescript", "ts", "json", "html", "css"}
PYTHON_LANGS = {"python", "py"}
DART_LANGS = {"dart"}


def _normalize_lang(lang: str) -> str:
    return (lang or "").strip().lower()


def _enforce_size_limit(code: str) -> None:
    if len(code.encode("utf-8")) > MAX_CODE_BYTES:
        raise HTTPException(
            status_code=status.HTTP_413_REQUEST_ENTITY_TOO_LARGE,
            detail=f"Code exceeds maximum size limit of {MAX_CODE_BYTES // 1024} KB.",
        )


class LintRequest(BaseModel):
    code: str
    language: str


class LintMarker(BaseModel):
    start_line: int
    start_col: int
    end_line: int
    end_col: int
    message: str
    severity: Literal["error", "warning", "info"] = "warning"
    source: str = "backend"


class LintResponse(BaseModel):
    supported: bool
    provider: Literal["monaco", "backend", "none"]
    markers: list[LintMarker] = Field(default_factory=list)
    reason: str | None = None


class FormatRequest(BaseModel):
    code: str
    language: str
    tab_size: int = Field(default=2, ge=2, le=8)


class FormatResponse(BaseModel):
    supported: bool
    provider: Literal["monaco", "backend", "none"]
    formatted: str
    changed: bool = False
    reason: str | None = None


class CompleteRequest(BaseModel):
    prefix: str
    suffix: str = ""
    language: str
    request_id: int = 0


class CompleteResponse(BaseModel):
    completion: str
    request_id: int = 0


_FLAKE8_RE = re.compile(r"^(?:[^:\n]+|stdin):(\d+):(\d+):\s*([A-Z]\d+)\s+(.*)$")
_DART_ANALYZE_RE = re.compile(
    r"^\s*(error|warning|info)\s*-\s*[^:]+:(\d+):(\d+)\s*-\s*(.+?)(?:\s*-\s*[\w_]+)?\s*$",
    re.IGNORECASE,
)


def _lint_python_sync(code: str) -> list[LintMarker]:
    markers: list[LintMarker] = []
    # 1. Always check syntax via ast.parse (never executes user code)
    try:
        ast.parse(code)
    except SyntaxError as exc:
        line = exc.lineno or 1
        col = exc.offset or 1
        markers.append(
            LintMarker(
                start_line=line,
                start_col=max(1, col),
                end_line=line,
                end_col=max(2, col + 1),
                message=exc.msg or "Syntax error",
                severity="error",
                source="python-ast",
            )
        )
        return markers

    # 2. Run flake8 (static analysis only, no execution)
    try:
        proc = subprocess.run(
            [sys.executable, "-m", "flake8", "--stdin-display-name=stdin", "-"],
            input=code,
            capture_output=True,
            text=True,
            timeout=SUBPROCESS_TIMEOUT_S,
        )
        for row in (proc.stdout or "").splitlines():
            m = _FLAKE8_RE.match(row.strip())
            if m:
                ln, col, err_code, msg = int(m.group(1)), int(m.group(2)), m.group(3), m.group(4)
                sev: Literal["error", "warning", "info"] = (
                    "error" if err_code.startswith(("E9", "F")) else "warning"
                )
                markers.append(
                    LintMarker(
                        start_line=ln,
                        start_col=max(1, col),
                        end_line=ln,
                        end_col=max(2, col + 1),
                        message=f"[{err_code}] {msg}",
                        severity=sev,
                        source="flake8",
                    )
                )
    except FileNotFoundError:
        pass
    except subprocess.TimeoutExpired:
        raise HTTPException(
            status_code=status.HTTP_504_GATEWAY_TIMEOUT,
            detail="Python linter timed out.",
        )
    except Exception as exc:
        logger.debug("flake8 lint skipped: %s", exc)
    return markers


def _lint_dart_sync(code: str) -> list[LintMarker]:
    dart_bin = shutil.which("dart")
    if not dart_bin:
        return []
    markers: list[LintMarker] = []
    with tempfile.TemporaryDirectory(prefix="jinnling_lint_") as tmpdir:
        path = os.path.join(tmpdir, "snippet.dart")
        with open(path, "w", encoding="utf-8") as f:
            f.write(code)
        try:
            proc = subprocess.run(
                [dart_bin, "analyze", "--format=machine", path],
                capture_output=True,
                text=True,
                timeout=SUBPROCESS_TIMEOUT_S,
                cwd=tmpdir,
            )
            combined = "\n".join(filter(None, [proc.stdout, proc.stderr]))
            for line in combined.splitlines():
                parts = line.split("|")
                if len(parts) >= 8 and parts[0].upper() in {"ERROR", "WARNING", "INFO"}:
                    sev_raw = parts[0].lower()
                    sev: Literal["error", "warning", "info"] = (
                        "error" if sev_raw == "error" else ("warning" if sev_raw == "warning" else "info")
                    )
                    ln = max(1, int(parts[4] or 1))
                    col = max(1, int(parts[5] or 1))
                    length = max(1, int(parts[6] or 1))
                    markers.append(
                        LintMarker(
                            start_line=ln,
                            start_col=col,
                            end_line=ln,
                            end_col=col + length,
                            message=parts[7].strip(),
                            severity=sev,
                            source="dart-analyze",
                        )
                    )
                    continue
                m = _DART_ANALYZE_RE.match(line)
                if m:
                    sev_raw = m.group(1).lower()
                    sev = "error" if sev_raw == "error" else ("warning" if sev_raw == "warning" else "info")
                    ln, col = int(m.group(2)), int(m.group(3))
                    markers.append(
                        LintMarker(
                            start_line=ln,
                            start_col=col,
                            end_line=ln,
                            end_col=col + 1,
                            message=m.group(4).strip(),
                            severity=sev,
                            source="dart-analyze",
                        )
                    )
        except subprocess.TimeoutExpired:
            raise HTTPException(
                status_code=status.HTTP_504_GATEWAY_TIMEOUT,
                detail="Dart analyzer timed out.",
            )
    return markers


def _format_python_safe(code: str, tab_size: int) -> str:
    """Safe stdlib whitespace/indentation normalizer; never executes user code."""
    normalized = code.replace("\r\n", "\n").replace("\r", "\n")
    lines = [line.expandtabs(tab_size).rstrip() for line in normalized.split("\n")]
    result = "\n".join(lines).rstrip("\n") + "\n"
    # Verify syntax is preserved when input was valid Python
    try:
        ast.parse(code)
    except SyntaxError:
        return code
    try:
        ast.parse(result)
    except SyntaxError:
        return code
    return result


def _format_dart_sync(code: str) -> str:
    dart_bin = shutil.which("dart")
    if not dart_bin:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Dart formatter is not installed on the server.",
        )
    try:
        proc = subprocess.run(
            [dart_bin, "format"],
            input=code,
            capture_output=True,
            text=True,
            timeout=SUBPROCESS_TIMEOUT_S,
        )
        if proc.returncode != 0:
            raise HTTPException(
                status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
                detail=(proc.stderr or "Could not format Dart code.").strip()[:240],
            )
        return proc.stdout
    except subprocess.TimeoutExpired:
        raise HTTPException(
            status_code=status.HTTP_504_GATEWAY_TIMEOUT,
            detail="Dart formatter timed out.",
        )


def _strip_code_fences(text: str) -> str:
    s = (text or "").strip("\r\n")
    if s.startswith("```"):
        lines = s.splitlines()
        if lines and lines[0].startswith("```"):
            lines = lines[1:]
        if lines and lines[-1].strip() == "```":
            lines = lines[:-1]
        s = "\n".join(lines)
    return s


@router.post("/api/editor/lint", response_model=LintResponse)
@limiter.limit("60/minute")
async def lint_code(
    request: Request,
    body: LintRequest,
    current_user_id: str = Depends(get_current_user_id),
):
    _enforce_size_limit(body.code)
    lang = _normalize_lang(body.language)

    if lang in MONACO_NATIVE_LINT_LANGS:
        return LintResponse(supported=True, provider="monaco", markers=[])
    if lang in PYTHON_LANGS:
        markers = await asyncio.to_thread(_lint_python_sync, body.code)
        return LintResponse(supported=True, provider="backend", markers=markers)
    if lang in DART_LANGS:
        if not shutil.which("dart"):
            return LintResponse(
                supported=False,
                provider="none",
                reason="dart analyzer is not installed on the server.",
            )
        markers = await asyncio.to_thread(_lint_dart_sync, body.code)
        return LintResponse(supported=True, provider="backend", markers=markers)

    return LintResponse(
        supported=False,
        provider="none",
        reason=f"Linting is not supported for '{body.language or 'unknown'}'.",
    )


@router.post("/api/editor/format", response_model=FormatResponse)
@limiter.limit("60/minute")
async def format_code(
    request: Request,
    body: FormatRequest,
    current_user_id: str = Depends(get_current_user_id),
):
    _enforce_size_limit(body.code)
    lang = _normalize_lang(body.language)

    if lang in MONACO_NATIVE_FORMAT_LANGS:
        if lang == "json":
            try:
                parsed = json.loads(body.code)
                formatted = json.dumps(parsed, indent=body.tab_size) + "\n"
                return FormatResponse(
                    supported=True,
                    provider="backend",
                    formatted=formatted,
                    changed=formatted != body.code,
                )
            except json.JSONDecodeError as exc:
                raise HTTPException(
                    status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
                    detail=f"Invalid JSON: {exc.msg}",
                )
        return FormatResponse(
            supported=True,
            provider="monaco",
            formatted=body.code,
            changed=False,
        )

    if lang in PYTHON_LANGS:
        formatted = await asyncio.to_thread(_format_python_safe, body.code, body.tab_size)
        return FormatResponse(
            supported=True,
            provider="backend",
            formatted=formatted,
            changed=formatted != body.code,
        )

    if lang in DART_LANGS:
        if not shutil.which("dart"):
            return FormatResponse(
                supported=False,
                provider="none",
                formatted=body.code,
                reason="dart format is not installed on the server.",
            )
        formatted = await asyncio.to_thread(_format_dart_sync, body.code)
        return FormatResponse(
            supported=True,
            provider="backend",
            formatted=formatted,
            changed=formatted != body.code,
        )

    return FormatResponse(
        supported=False,
        provider="none",
        formatted=body.code,
        reason=f"Formatting is not supported for '{body.language or 'unknown'}'.",
    )


@router.post("/api/ai/complete", response_model=CompleteResponse)
@limiter.limit("60/minute")
async def inline_complete(
    request: Request,
    body: CompleteRequest,
    current_user_id: str = Depends(get_current_user_id),
):
    prefix = body.prefix[-MAX_PREFIX_CHARS:]
    suffix = body.suffix[:MAX_SUFFIX_CHARS]
    if not prefix.strip():
        return CompleteResponse(completion="", request_id=body.request_id)

    prompt = (
        f"You are an inline code completion engine for {body.language or 'code'}. "
        "Return ONLY the raw continuation text that belongs directly at <CURSOR>. "
        "No explanations, no markdown fences, at most 3 short lines.\n\n"
        f"{prefix}<CURSOR>{suffix}"
    )

    from app.services import gemini_service
    from app.services.provider_limits import reserve_quota_or_429, settle_quota
    from app.services.subscriptions import get_user_subscription

    sub = await get_user_subscription(current_user_id)
    reservation, err_resp = await reserve_quota_or_429(
        current_user_id, prompt, 256, plan=sub["plan"]
    )
    if err_resp is not None:
        return err_resp

    contents = [{"role": "user", "parts": [{"text": prompt}]}]
    raw = ""
    try:
        raw = await asyncio.wait_for(
            gemini_service.generate(contents),
            timeout=AI_COMPLETE_TIMEOUT_S,
        )
        return CompleteResponse(
            completion=_strip_code_fences(raw or ""),
            request_id=body.request_id,
        )
    except asyncio.TimeoutError:
        return CompleteResponse(completion="", request_id=body.request_id)
    except Exception as exc:
        logger.warning("Inline completion failed: %s", exc)
        return CompleteResponse(completion="", request_id=body.request_id)
    finally:
        await settle_quota(reservation, prompt_text=prompt, output_text=raw or "", plan=sub["plan"])
"""Plan & Build execution engine for Jinnling.

Reuses DAGExecutor, AgentToolsService, llm_gateway.generate_with_failover,
and llm_logger so planning, building, error recovery, syntax verification,
file diffs/ZIP export, and replayable SSE events live in one cohesive service.
"""

from __future__ import annotations

import ast
import asyncio
import difflib
import io
import json
import logging
import os
import re
import time
import zipfile
from dataclasses import dataclass, field
from datetime import datetime, timezone
from typing import Any, Awaitable, Callable, Optional
from uuid import uuid4

from app.config import get_settings
from app.services.agent_tools_service import agent_tools
from app.services.dag_executor import PlanStep, WorkflowPlan
from app.services.llm_gateway import generate_with_failover
from app.services.llm_logger import llm_request_scope, llm_stage
from app.services.tool_registry import redact_secrets

logger = logging.getLogger(__name__)

# Valid state sets required by the Plan & Build contract
STEP_STATES = {"pending", "running", "retrying", "done", "failed", "skipped"}
RUN_STATES = {
    "draft",
    "running",
    "paused",
    "stopped",
    "completed",
    "completed_with_issues",
    "failed",
}

_PLACEHOLDER_PATTERNS = [
    re.compile(r"\bTODO\s*:\s*implement\b", re.IGNORECASE),
    re.compile(r"\braise\s+NotImplementedError\b"),
    re.compile(r"^\s*pass\s*#\s*placeholder", re.IGNORECASE | re.MULTILINE),
    re.compile(r"//\s*\.\.\.\s*existing\s+code", re.IGNORECASE),
    re.compile(r"#\s*\.\.\.\s*existing\s+code", re.IGNORECASE),
]

_INSTALL_OR_DELETE_RE = re.compile(
    r"\b(pip\s+install|npm\s+install|pnpm\s+add|yarn\s+add|flutter\s+pub\s+add|rm\s+|del\s+|unlink)\b",
    re.IGNORECASE,
)


def _now_iso() -> str:
    return datetime.now(timezone.utc).isoformat()


def normalize_step_state(raw: str | None) -> str:
    val = (raw or "pending").strip().lower()
    if val == "completed":
        return "done"
    return val if val in STEP_STATES else "pending"


def _extract_json_block(text: str) -> Any:
    raw = (text or "").strip()
    if "```json" in raw:
        raw = raw.split("```json", 1)[1].split("```", 1)[0].strip()
    elif "```" in raw:
        raw = raw.split("```", 1)[1].split("```", 1)[0].strip()
    try:
        return json.loads(raw)
    except json.JSONDecodeError:
        start = raw.find("{")
        end = raw.rfind("}")
        if start != -1 and end > start:
            return json.loads(raw[start : end + 1])
        raise


def _looks_like_test_file(path: str) -> bool:
    norm = path.replace("\\", "/").lower()
    base = os.path.basename(norm)
    return (
        "/tests/" in f"/{norm}"
        or base.startswith("test_")
        or base.endswith(("_test.py", "_test.dart", ".test.js", ".spec.js", ".test.ts", ".spec.ts"))
    )


def _is_docker_available() -> bool:
    try:
        import docker  # type: ignore

        client = docker.from_env()
        client.ping()
        return True
    except Exception:
        return False


def validate_step_output(
    raw_output: str,
    *,
    existing_files: dict[str, str],
    max_file_bytes: int,
) -> tuple[dict[str, Any] | None, str | None]:
    """Validate structured step JSON before touching any file on disk."""
    try:
        data = _extract_json_block(raw_output)
    except Exception as exc:
        return None, f"Invalid JSON output from step model: {exc}"

    if not isinstance(data, dict):
        return None, "Step output must be a JSON object."

    files = data.get("files")
    if files is None:
        files = []
    if not isinstance(files, list):
        return None, "'files' field must be a list of {path, content} objects."

    validated_files: list[dict[str, str]] = []
    for idx, entry in enumerate(files):
        if not isinstance(entry, dict):
            return None, f"File entry {idx} must be an object with 'path' and 'content'."
        rel_path = str(entry.get("path") or "").strip()
        content = entry.get("content")
        if not rel_path or not isinstance(content, str):
            return None, f"File entry {idx} must include non-empty string 'path' and string 'content'."
        if "\x00" in rel_path:
            return None, f"File path '{rel_path}' contains null byte."
        norm_path = rel_path.replace("\\", "/")
        if os.path.isabs(rel_path) or norm_path.startswith("/") or re.match(r"^[a-zA-Z]:", norm_path):
            return None, f"Rejected absolute file path '{rel_path}'."
        if ".." in norm_path.split("/"):
            return None, f"Rejected path traversal ('..') in '{rel_path}'."
        if len(content.encode("utf-8")) > max_file_bytes:
            return None, f"File '{rel_path}' exceeds limit of {max_file_bytes} bytes."
        if not content.strip():
            return None, f"File '{rel_path}' is empty."
        for pat in _PLACEHOLDER_PATTERNS:
            if pat.search(content):
                return None, f"File '{rel_path}' contains placeholder/stub code ({pat.pattern})."
        validated_files.append({"path": norm_path, "content": content})

    # Never allow deleting existing test files silently
    delete_requests = data.get("delete_requests") or []
    if isinstance(delete_requests, list):
        for target in delete_requests:
            t_str = str(target)
            if _looks_like_test_file(t_str) and t_str in existing_files:
                return None, f"Refused to delete existing test file '{t_str}'."

    summary = str(data.get("summary") or "").strip()[:400]
    approach = str(data.get("approach") or "").strip()[:240]
    checks = data.get("checks") or []
    if not isinstance(checks, list):
        checks = []
    run_instructions = str(data.get("run_instructions") or "").strip()[:1000]
    needs_confirmation: list[str] = []
    for key in ("install_requests", "delete_requests"):
        val = data.get(key)
        if isinstance(val, list):
            for item in val:
                needs_confirmation.append(f"{key[:-1]}: {str(item)[:120]}")
    for cmd in checks:
        cmd_str = str(cmd)
        if _INSTALL_OR_DELETE_RE.search(cmd_str):
            needs_confirmation.append(f"command requires approval: {cmd_str[:120]}")

    return (
        {
            "summary": summary or "Completed step.",
            "approach": approach or "Implemented requested step files directly.",
            "files": validated_files,
            "checks": [str(c)[:160] for c in checks[:10]],
            "run_instructions": run_instructions,
            "needs_confirmation": needs_confirmation,
        },
        None,
    )


def _check_balanced_delimiters(content: str) -> str | None:
    """Quick zero-execution delimiter check for JS/TS/Dart files."""
    pairs = {")": "(", "]": "[", "}": "{"}
    stack: list[str] = []
    in_str: str | None = None
    escaped = False
    i = 0
    n = len(content)
    while i < n:
        ch = content[i]
        if in_str:
            if escaped:
                escaped = False
            elif ch == "\\":
                escaped = True
            elif ch == in_str:
                in_str = None
            i += 1
            continue
        if ch == "/" and i + 1 < n and content[i + 1] == "/":
            nl = content.find("\n", i)
            i = n if nl == -1 else nl + 1
            continue
        if ch == "/" and i + 1 < n and content[i + 1] == "*":
            end = content.find("*/", i + 2)
            i = n if end == -1 else end + 2
            continue
        if ch in ('"', "'", "`"):
            in_str = ch
        elif ch in "([{":
            stack.append(ch)
        elif ch in ")]}":
            if not stack or stack[-1] != pairs[ch]:
                return f"Unbalanced delimiter '{ch}'."
            stack.pop()
        i += 1
    if stack:
        return f"Unclosed delimiter '{stack[-1]}'."
    return None


def verify_files_syntax(
    files: list[dict[str, str]],
    *,
    docker_available: bool | None = None,
) -> list[dict[str, Any]]:
    """Run safe zero-execution syntax checks on generated files."""
    results: list[dict[str, Any]] = []
    for entry in files:
        path = entry["path"]
        content = entry["content"]
        _, ext = os.path.splitext(path.lower())
        if ext == ".py":
            try:
                ast.parse(content, filename=path)
                results.append({"type": "syntax", "path": path, "status": "passed", "detail": "Python AST valid"})
            except SyntaxError as exc:
                results.append({
                    "type": "syntax",
                    "path": path,
                    "status": "failed",
                    "detail": f"SyntaxError at line {exc.lineno}: {exc.msg}",
                })
        elif ext == ".json":
            try:
                json.loads(content)
                results.append({"type": "syntax", "path": path, "status": "passed", "detail": "JSON valid"})
            except json.JSONDecodeError as exc:
                results.append({
                    "type": "syntax",
                    "path": path,
                    "status": "failed",
                    "detail": f"JSON error at line {exc.lineno}: {exc.msg}",
                })
        elif ext in {".js", ".ts", ".jsx", ".tsx", ".dart"}:
            err = _check_balanced_delimiters(content)
            if err:
                results.append({"type": "syntax", "path": path, "status": "failed", "detail": err})
            else:
                results.append({"type": "syntax", "path": path, "status": "passed", "detail": "Delimiters balanced"})

    has_docker = _is_docker_available() if docker_available is None else docker_available
    if not has_docker:
        results.append({
            "type": "sandbox",
            "path": "*",
            "status": "skipped",
            "detail": "Docker sandbox unavailable; generated code was not executed on the host.",
        })
    return results


@dataclass
class _RunControl:
    run_id: str
    plan_id: str
    pause_event: asyncio.Event = field(default_factory=asyncio.Event)
    stop_event: asyncio.Event = field(default_factory=asyncio.Event)
    seq: int = 0
    events: list[dict[str, Any]] = field(default_factory=list)
    subscribers: list[asyncio.Queue] = field(default_factory=list)
    task: Optional[asyncio.Task] = None


class PlanBuildService:
    """Manages Plan & Build lifecycle, error recovery, event replay, and project files."""

    def __init__(self):
        self._controls: dict[str, _RunControl] = {}
        self._plan_events: dict[str, list[dict[str, Any]]] = {}

    def _get_control(self, plan_id: str, run_id: str | None = None) -> _RunControl:
        ctrl = self._controls.get(plan_id)
        if ctrl is None or (run_id and ctrl.run_id != run_id):
            ctrl = _RunControl(
                run_id=run_id or f"run_{uuid4().hex[:10]}",
                plan_id=plan_id,
            )
            self._controls[plan_id] = ctrl
        return ctrl

    async def emit_event(
        self,
        plan_id: str,
        event_type: str,
        payload: dict[str, Any] | None = None,
        *,
        run_id: str | None = None,
        step_id: str | None = None,
        db=None,
    ) -> dict[str, Any]:
        """Assign monotonic sequence number, persist, and fan out to SSE subscribers."""
        ctrl = self._get_control(plan_id, run_id=run_id)
        ctrl.seq += 1
        event: dict[str, Any] = {
            "event": event_type,
            "run_id": ctrl.run_id,
            "plan_id": plan_id,
            "seq": ctrl.seq,
            "timestamp": _now_iso(),
        }
        if step_id:
            event["step_id"] = step_id
        if payload:
            event.update(payload)

        ctrl.events.append(event)
        self._plan_events.setdefault(plan_id, []).append(event)
        # Keep in-memory buffer bounded
        if len(ctrl.events) > 500:
            ctrl.events = ctrl.events[-500:]
        if len(self._plan_events[plan_id]) > 500:
            self._plan_events[plan_id] = self._plan_events[plan_id][-500:]

        for q in list(ctrl.subscribers):
            try:
                q.put_nowait(event)
            except Exception:
                pass

        if db is not None and hasattr(db, "plan_events"):
            try:
                await db.plan_events.update_one(
                    {"run_id": ctrl.run_id, "seq": ctrl.seq},
                    {"$set": dict(event)},
                    upsert=True,
                )
            except Exception as exc:
                logger.warning("Failed persisting plan event %s#%s: %s", plan_id, ctrl.seq, exc)
        return event

    def subscribe(self, plan_id: str, run_id: str | None = None) -> tuple[_RunControl, asyncio.Queue]:
        ctrl = self._get_control(plan_id, run_id=run_id)
        q: asyncio.Queue = asyncio.Queue()
        ctrl.subscribers.append(q)
        return ctrl, q

    def unsubscribe(self, plan_id: str, q: asyncio.Queue) -> None:
        ctrl = self._controls.get(plan_id)
        if ctrl and q in ctrl.subscribers:
            ctrl.subscribers.remove(q)

    async def get_events_since(
        self,
        plan_id: str,
        *,
        since_seq: int = 0,
        run_id: str | None = None,
        db=None,
    ) -> list[dict[str, Any]]:
        """Return deduplicated events strictly after since_seq."""
        seen: dict[int, dict[str, Any]] = {}
        for ev in self._plan_events.get(plan_id, []):
            if run_id and ev.get("run_id") != run_id:
                continue
            seq = int(ev.get("seq", 0))
            if seq > since_seq:
                seen[seq] = ev

        if db is not None and hasattr(db, "plan_events"):
            query: dict[str, Any] = {"plan_id": plan_id, "seq": {"$gt": since_seq}}
            if run_id:
                query["run_id"] = run_id
            try:
                cursor = db.plan_events.find(query).sort("seq", 1)
                docs = await cursor.to_list(length=500)
                for doc in docs:
                    doc.pop("_id", None)
                    seen[int(doc.get("seq", 0))] = doc
            except Exception as exc:
                logger.warning("Failed reading plan_events for %s: %s", plan_id, exc)

        return [seen[k] for k in sorted(seen.keys())]

    def validate_plan_dag(self, plan_data: dict[str, Any]) -> WorkflowPlan:
        """Validate step count, uniqueness, unknown deps, and cycles using WorkflowPlan."""
        settings = get_settings()
        raw_steps = plan_data.get("steps")
        if not isinstance(raw_steps, list) or not raw_steps:
            raise ValueError("Plan must contain a non-empty 'steps' list.")

        steps: list[PlanStep] = []
        for idx, s in enumerate(raw_steps):
            if not isinstance(s, dict):
                raise ValueError(f"Step {idx} must be an object.")
            steps.append(
                PlanStep(
                    id=str(s.get("id") or f"step_{idx + 1}"),
                    title=str(s.get("title") or s.get("name") or f"Step {idx + 1}"),
                    description=str(s.get("description") or ""),
                    role=str(s.get("role") or "coder"),
                    tool=s.get("tool"),
                    depends_on=[str(d) for d in (s.get("depends_on") or [])],
                )
            )
        return WorkflowPlan(
            goal=str(plan_data.get("goal") or plan_data.get("title") or "Project Plan"),
            steps=steps,
            max_steps=settings.PLAN_MAX_STEPS,
        )

    async def generate_clarifying_questions(
        self,
        goal: str,
        history: list[dict[str, Any]] | None = None,
    ) -> list[str]:
        """Ask up to 3 essential clarifying questions before generating a build plan."""
        history_snip = "\n".join(
            f"{m.get('role', 'user')}: {str(m.get('content', ''))[:240]}"
            for m in (history or [])[-4:]
        )
        prompt = (
            "You are planning a software build for a user.\n"
            f"GOAL: {goal}\n"
            f"RECENT CONTEXT:\n{history_snip}\n\n"
            "Return ONLY valid JSON: {\"questions\": [\"...\", ...]}\n"
            "Include 0 to 3 short, essential questions whose answers materially change architecture, "
            "stack, or deliverables. If the goal is already specific, return an empty list."
        )
        try:
            with llm_request_scope(stage="plan/questions"):
                raw = await generate_with_failover(prompt)
            data = _extract_json_block(raw)
            qs = data.get("questions") if isinstance(data, dict) else []
            if isinstance(qs, list):
                return [str(q).strip()[:200] for q in qs if str(q).strip()][:3]
        except Exception as exc:
            logger.warning("Clarifying questions generation failed: %s", redact_secrets(str(exc)))
        return []

    async def generate_structured_plan(
        self,
        goal: str,
        history: list[dict[str, Any]] | None = None,
        answers: dict[str, str] | None = None,
        chat_id: str | None = None,
    ) -> dict[str, Any]:
        """Generate a validated draft plan (writes ZERO files before Run)."""
        settings = get_settings()
        answers_text = ""
        if answers:
            answers_text = "\nUSER ANSWERS:\n" + "\n".join(
                f"- {k}: {v}" for k, v in answers.items() if str(v).strip()
            )
        from app.services.context_manager import ContextManager
        trimmed_history = ContextManager.trim_history_for_model(
            history or [],
            prompt_text=goal + answers_text,
            model_name=settings.GEMINI_MODEL,
            reserve_output_tokens=2048,
        )
        history_block = ""
        if trimmed_history:
            history_block = "\nRECENT CONVERSATION:\n" + "\n".join(
                f"{m.get('role', 'user')}: {str(m.get('content', ''))[:1000]}"
                for m in trimmed_history
            ) + "\n"
        prompt = f"""You are a senior software architect creating a reviewable build plan.
Do NOT write file contents yet — only design the plan.
GOAL: {goal}{answers_text}{history_block}

Return ONLY valid JSON matching this schema:
{{
  "title": "Short 3-6 word project title",
  "goal": "{goal}",
  "success_criteria": ["Concrete verifiable criterion 1", "Criterion 2"],
  "steps": [
    {{
      "id": "step_1",
      "title": "Short step title",
      "description": "What this step builds or verifies",
      "role": "architect | coder | reviewer | tester",
      "depends_on": [],
      "expected_files": ["relative/path.py"]
    }}
  ]
}}
Rules:
- 2 to {min(6, settings.PLAN_MAX_STEPS)} ordered steps.
- Every depends_on must reference an earlier step id (no cycles).
- expected_files must be relative paths only (no absolute paths, no '..')."""

        plan_id = f"plan_{int(time.time())}_{uuid4().hex[:6]}"
        try:
            with llm_request_scope(stage="plan/generate"):
                raw = await generate_with_failover(prompt)
            parsed = _extract_json_block(raw)
            if not isinstance(parsed, dict):
                raise ValueError("Plan response was not a JSON object.")
            steps_in = parsed.get("steps") or []
            norm_steps: list[dict[str, Any]] = []
            for idx, s in enumerate(steps_in[: settings.PLAN_MAX_STEPS]):
                if not isinstance(s, dict):
                    continue
                sid = str(s.get("id") or f"step_{idx + 1}")
                norm_steps.append({
                    "id": sid,
                    "title": str(s.get("title") or f"Step {idx + 1}")[:160],
                    "description": str(s.get("description") or "")[:600],
                    "role": str(s.get("role") or "coder")[:32],
                    "depends_on": [str(d) for d in (s.get("depends_on") or []) if str(d) != sid],
                    "expected_files": [
                        str(f).replace("\\", "/") for f in (s.get("expected_files") or []) if str(f).strip()
                    ][:12],
                    "status": "pending",
                    "attempts": [],
                    "logs": [],
                    "diff": "",
                    "approach": "",
                    "output": "",
                    "error": None,
                })
            plan_doc = {
                "id": plan_id,
                "run_id": f"run_{uuid4().hex[:10]}",
                "chat_id": chat_id,
                "title": str(parsed.get("title") or goal[:48]).strip()[:80],
                "goal": goal,
                "success_criteria": [
                    str(c)[:200] for c in (parsed.get("success_criteria") or []) if str(c).strip()
                ][:6],
                "steps": norm_steps,
                "run_state": "draft",
                "status": "draft",
                "is_approved": False,
                "files": [],
                "checks": [],
                "summary": "",
                "run_instructions": "",
                "elapsed_s": 0.0,
                "seq": 0,
                "paused_info": None,
                "answers": answers or {},
                "created_at": _now_iso(),
                "updated_at": _now_iso(),
            }
            self.validate_plan_dag(plan_doc)
            return plan_doc
        except Exception as exc:
            logger.warning("Structured plan generation fell back to minimal draft: %s", exc)
            return {
                "id": plan_id,
                "run_id": f"run_{uuid4().hex[:10]}",
                "chat_id": chat_id,
                "title": goal[:48].strip() or "New Plan",
                "goal": goal,
                "success_criteria": ["Core files pass syntax checks", "Implementation matches requested goal"],
                "steps": [
                    {
                        "id": "step_1",
                        "title": "Design & scaffold files",
                        "description": f"Create the core structure for: {goal}",
                        "role": "coder",
                        "depends_on": [],
                        "expected_files": [],
                        "status": "pending",
                        "attempts": [],
                        "logs": [],
                        "diff": "",
                        "approach": "",
                        "output": "",
                        "error": None,
                    },
                    {
                        "id": "step_2",
                        "title": "Add verification tests",
                        "description": "Write targeted unit tests verifying the core behavior.",
                        "role": "tester",
                        "depends_on": ["step_1"],
                        "expected_files": [],
                        "status": "pending",
                        "attempts": [],
                        "logs": [],
                        "diff": "",
                        "approach": "",
                        "output": "",
                        "error": None,
                    },
                ],
                "run_state": "draft",
                "status": "draft",
                "is_approved": False,
                "files": [],
                "checks": [],
                "summary": "",
                "run_instructions": "",
                "elapsed_s": 0.0,
                "seq": 0,
                "paused_info": None,
                "answers": answers or {},
                "created_at": _now_iso(),
                "updated_at": _now_iso(),
            }

    async def append_followup_steps(
        self,
        plan_doc: dict[str, Any],
        followup_prompt: str,
    ) -> dict[str, Any]:
        """Add follow-up steps targeting the same project workspace without wiping earlier files."""
        existing_steps = list(plan_doc.get("steps") or [])
        existing_ids = [s.get("id") for s in existing_steps if s.get("id")]
        existing_files = [f.get("path") for f in (plan_doc.get("files") or []) if f.get("path")]
        last_id = existing_ids[-1] if existing_ids else None
        settings = get_settings()
        remaining_budget = max(1, settings.PLAN_MAX_STEPS - len(existing_steps))

        new_step_id = f"step_{len(existing_steps) + 1}"
        prompt = (
            f"Add 1 to {min(3, remaining_budget)} follow-up step(s) to this existing project.\n"
            f"ORIGINAL GOAL: {plan_doc.get('goal')}\n"
            f"EXISTING FILES: {', '.join(existing_files) or 'none'}\n"
            f"FOLLOW-UP REQUEST: {followup_prompt}\n"
            "Return ONLY valid JSON: {\"steps\": [{\"title\": \"...\", \"description\": \"...\", "
            "\"role\": \"coder\", \"expected_files\": [\"relative/path\"]}]}"
        )
        added: list[dict[str, Any]] = []
        try:
            with llm_request_scope(stage="plan/followup"):
                raw = await generate_with_failover(prompt, user_id=str(plan_doc.get("user_id") or ""))
            data = _extract_json_block(raw)
            for idx, item in enumerate((data.get("steps") or [])[:remaining_budget]):
                sid = f"step_{len(existing_steps) + idx + 1}"
                added.append({
                    "id": sid,
                    "title": str(item.get("title") or f"Follow-up {idx + 1}")[:160],
                    "description": str(item.get("description") or followup_prompt)[:600],
                    "role": str(item.get("role") or "coder")[:32],
                    "depends_on": [last_id] if (idx == 0 and last_id) else ([added[-1]["id"]] if added else []),
                    "expected_files": [str(f).replace("\\", "/") for f in (item.get("expected_files") or [])][:10],
                    "status": "pending",
                    "attempts": [],
                    "logs": [],
                    "diff": "",
                    "approach": "",
                    "output": "",
                    "error": None,
                })
        except Exception:
            added.append({
                "id": new_step_id,
                "title": followup_prompt[:60],
                "description": followup_prompt,
                "role": "coder",
                "depends_on": [last_id] if last_id else [],
                "expected_files": [],
                "status": "pending",
                "attempts": [],
                "logs": [],
                "diff": "",
                "approach": "",
                "output": "",
                "error": None,
            })

        plan_doc["steps"] = existing_steps + added
        plan_doc["run_state"] = "draft"
        plan_doc["status"] = "draft"
        plan_doc["updated_at"] = _now_iso()
        self.validate_plan_dag(plan_doc)
        return plan_doc

    def _build_step_prompt(
        self,
        *,
        plan_doc: dict[str, Any],
        step: dict[str, Any],
        existing_files: dict[str, str],
        previous_attempts: list[dict[str, Any]],
    ) -> str:
        relevant_context = ""
        expected = set(step.get("expected_files") or [])
        budget = 14000
        used = 0
        # Prioritize expected files first, then other small project files
        ordered = sorted(existing_files.items(), key=lambda kv: (kv[0] not in expected, len(kv[1])))
        for path, content in ordered:
            snippet = content[:3500]
            block = f"--- FILE: {path} ---\n{snippet}\n"
            if used + len(block) > budget:
                break
            relevant_context += block
            used += len(block)

        plan_overview = "\n".join(
            f"- {s['id']} ({s.get('status', 'pending')}): {s['title']}"
            for s in plan_doc.get("steps", [])
        )
        attempts_block = ""
        if previous_attempts:
            lines = []
            for att in previous_attempts:
                lines.append(
                    f"Attempt {att.get('attempt')}: approach={att.get('approach')} | "
                    f"cause={att.get('cause')} | error={att.get('error')}"
                )
            attempts_block = (
                "\nPREVIOUS FAILED ATTEMPTS (MUST try a DIFFERENT approach; do NOT repeat, "
                "do NOT delete tests, suppress errors, or return placeholders):\n"
                + "\n".join(lines)
                + "\n"
            )

        return f"""You are executing step '{step['id']}' ({step['role']}) in a software build.
PROJECT GOAL: {plan_doc.get('goal')}
SUCCESS CRITERIA: {json.dumps(plan_doc.get('success_criteria') or [])}
PLAN OVERVIEW:
{plan_overview}

CURRENT STEP:
- id: {step['id']}
- title: {step['title']}
- description: {step.get('description', '')}
- expected_files: {json.dumps(step.get('expected_files') or [])}
{attempts_block}
EXISTING PROJECT FILES:
{relevant_context or '(none yet)'}

Return ONLY valid JSON matching this schema:
{{
  "approach": "One concise sentence describing the engineering approach (no raw chain-of-thought)",
  "summary": "Brief summary of what was created or changed",
  "files": [{{"path": "relative/path.py", "content": "COMPLETE working file content"}}],
  "checks": ["suggested check command or note"],
  "run_instructions": "Optional short command to run the project"
}}
Rules:
- Relative paths only. No absolute paths, no '..', no placeholder stubs or TODOs.
- Never delete existing tests or suppress errors."""

    def _load_existing_project_files(self, project_root: str) -> dict[str, str]:
        files: dict[str, str] = {}
        for dirpath, dirnames, filenames in os.walk(project_root):
            dirnames[:] = [d for d in dirnames if d not in {".git", "__pycache__", "node_modules", ".venv", "venv"}]
            for fname in filenames:
                full = os.path.join(dirpath, fname)
                rel = os.path.relpath(full, project_root).replace("\\", "/")
                try:
                    with open(full, "r", encoding="utf-8", errors="ignore") as f:
                        files[rel] = f.read()
                except Exception:
                    continue
        return files

    async def pause_plan(self, plan_id: str, *, db=None) -> dict[str, Any]:
        ctrl = self._get_control(plan_id)
        ctrl.pause_event.set()
        if db is not None:
            await db.plans.update_one(
                {"id": plan_id},
                {"$set": {"run_state": "paused", "status": "paused", "updated_at": _now_iso()}},
            )
        await self.emit_event(plan_id, "log", {"message": "Pause requested — pausing before next step."}, db=db)
        return {"status": "paused", "plan_id": plan_id}

    async def stop_plan(self, plan_id: str, *, db=None) -> dict[str, Any]:
        ctrl = self._get_control(plan_id)
        ctrl.stop_event.set()
        ctrl.pause_event.clear()
        if db is not None:
            await db.plans.update_one(
                {"id": plan_id},
                {"$set": {"run_state": "stopped", "status": "stopped", "updated_at": _now_iso()}},
            )
        await self.emit_event(plan_id, "log", {"message": "Stop requested — halting build."}, db=db)
        return {"status": "stopped", "plan_id": plan_id}

    async def skip_step(self, plan_id: str, step_id: str, *, db=None) -> dict[str, Any]:
        if db is not None:
            await db.plans.update_one(
                {"id": plan_id, "steps.id": step_id},
                {"$set": {"steps.$.status": "skipped", "updated_at": _now_iso()}},
            )
        await self.emit_event(plan_id, "step_done", {"status": "skipped", "message": "Step skipped by user."}, step_id=step_id, db=db)
        return {"status": "skipped", "step_id": step_id}

    async def run_plan(
        self,
        *,
        user_id: str,
        plan_id: str,
        plan_data: dict[str, Any],
        db=None,
        step_executor: Callable[[dict[str, Any], dict[str, Any], list[dict[str, Any]], dict[str, str]], Awaitable[str]] | None = None,
        only_step_id: str | None = None,
        docker_available: bool | None = None,
    ) -> dict[str, Any]:
        """Execute a validated plan DAG with real error recovery, syntax checks, and SSE events."""
        settings = get_settings()
        workflow_plan = self.validate_plan_dag(plan_data)
        run_id = str(plan_data.get("run_id") or f"run_{uuid4().hex[:10]}")
        ctrl = self._get_control(plan_id, run_id=run_id)
        ctrl.pause_event.clear()
        ctrl.stop_event.clear()

        project_root = agent_tools.get_project_root(plan_id)
        max_attempts = max(1, min(3, int(settings.PLAN_MAX_ATTEMPTS)))
        max_run_s = float(settings.PLAN_MAX_RUN_SECONDS)
        max_file_bytes = int(settings.PLAN_MAX_FILE_BYTES)
        start_time = time.monotonic()

        # Work on mutable copy synced back to MongoDB
        doc = dict(plan_data)
        doc["id"] = plan_id
        doc["run_id"] = run_id
        doc["user_id"] = user_id
        doc["is_approved"] = True
        doc["run_state"] = "running"
        doc["status"] = "running"
        doc["paused_info"] = None
        doc["updated_at"] = _now_iso()

        steps_by_id: dict[str, dict[str, Any]] = {}
        for s in doc.get("steps", []):
            s["status"] = normalize_step_state(s.get("status"))
            s.setdefault("attempts", [])
            s.setdefault("logs", [])
            s.setdefault("diff", "")
            s.setdefault("approach", "")
            s.setdefault("output", "")
            s.setdefault("error", None)
            if only_step_id and s["id"] == only_step_id:
                s["status"] = "pending"
                s["error"] = None
            steps_by_id[s["id"]] = s

        file_records: dict[str, dict[str, Any]] = {
            f["path"]: dict(f) for f in (doc.get("files") or []) if isinstance(f, dict) and f.get("path")
        }
        all_checks: list[dict[str, Any]] = list(doc.get("checks") or [])
        run_instructions_parts: list[str] = []
        total_retries = 0
        total_tokens_est = 0
        final_state = "completed"
        from app.services.subscriptions import get_user_subscription
        is_dev = str(
            (await get_user_subscription(user_id, db=db, settings=settings)).get("plan") or ""
        ).strip().lower() == "developer"

        async def _save():
            doc["files"] = list(file_records.values())
            doc["checks"] = all_checks[-40:]
            doc["elapsed_s"] = round(time.monotonic() - start_time, 1)
            doc["seq"] = ctrl.seq
            doc["updated_at"] = _now_iso()
            if db is not None:
                try:
                    await db.plans.update_one({"id": plan_id}, {"$set": dict(doc)}, upsert=True)
                    msg_id = doc.get("assistant_message_id")
                    if msg_id and hasattr(db, "messages"):
                        from app.services.chat_service import update_message_plan
                        await update_message_plan(str(msg_id), doc, db=db)
                except Exception as exc:
                    logger.warning("Failed saving plan %s: %s", plan_id, exc)

        await _save()
        await self.emit_event(plan_id, "plan_ready", {
            "run_state": "running",
            "title": doc.get("title") or doc.get("goal"),
            "step_count": len(doc.get("steps", [])),
        }, run_id=run_id, db=db)

        with llm_request_scope(stage="plan/build"):
            for layer in workflow_plan.topological_layers():
                for dag_step in layer:
                    step = steps_by_id.get(dag_step.id)
                    if not step:
                        continue
                    if step["status"] in {"done", "skipped"} and dag_step.id != only_step_id:
                        continue
                    if only_step_id and step["id"] != only_step_id and step["status"] == "pending":
                        # Only skip unrelated pending steps if they don't depend on retried step
                        if only_step_id not in dag_step.depends_on:
                            continue

                    if ctrl.stop_event.is_set():
                        final_state = "stopped"
                        break
                    if ctrl.pause_event.is_set():
                        final_state = "paused"
                        break
                    if time.monotonic() - start_time > max_run_s:
                        final_state = "paused"
                        doc["paused_info"] = {
                            "step_id": step["id"],
                            "tried": ["Reached configured run time limit."],
                            "why_failed": f"Run exceeded {max_run_s:.0f}s limit.",
                            "what_needed": "Resume the plan or increase PLAN_MAX_RUN_SECONDS.",
                        }
                        break

                    # Check dependencies
                    blocked_dep = next(
                        (d for d in dag_step.depends_on if steps_by_id.get(d, {}).get("status") not in {"done", "skipped"}),
                        None,
                    )
                    if blocked_dep:
                        step["status"] = "skipped"
                        step["error"] = f"Blocked by dependency '{blocked_dep}'."
                        await self.emit_event(
                            plan_id, "step_failed",
                            {"status": "skipped", "error": step["error"]},
                            run_id=run_id, step_id=step["id"], db=db,
                        )
                        continue

                    existing_files = self._load_existing_project_files(project_root)
                    step["status"] = "running"
                    step["error"] = None
                    await _save()
                    await self.emit_event(
                        plan_id, "step_started",
                        {"status": "running", "title": step["title"], "role": step["role"]},
                        run_id=run_id, step_id=step["id"], db=db,
                    )

                    step_succeeded = False
                    step_attempts: list[dict[str, Any]] = []
                    for attempt_num in range(1, max_attempts + 1):
                        if ctrl.stop_event.is_set():
                            final_state = "stopped"
                            break
                        if attempt_num > 1:
                            total_retries += 1
                            step["status"] = "retrying"
                            await _save()

                        try:
                            prompt_str = self._build_step_prompt(
                                plan_doc=doc,
                                step=step,
                                existing_files=existing_files,
                                previous_attempts=step_attempts,
                            )
                            total_tokens_est += max(1, len(prompt_str) // 4)
                            if not is_dev and total_tokens_est > int(settings.PLAN_MAX_TOKENS):
                                raise RuntimeError(f"Token budget exceeded ({settings.PLAN_MAX_TOKENS}).")

                            if step_executor is not None:
                                raw_out = await step_executor(doc, step, step_attempts, existing_files)
                            else:
                                with llm_stage(f"plan/{step['id']}/a{attempt_num}"):
                                    raw_out = await generate_with_failover(prompt_str, user_id=user_id)

                            total_tokens_est += max(1, len(raw_out) // 4)
                            validated, val_err = validate_step_output(
                                raw_out,
                                existing_files=existing_files,
                                max_file_bytes=max_file_bytes,
                            )
                            if val_err or validated is None:
                                raise ValueError(val_err or "Validation failed.")

                            if validated["needs_confirmation"]:
                                msg = "Approval required before running: " + "; ".join(validated["needs_confirmation"])
                                step["logs"].append(msg)
                                await self.emit_event(
                                    plan_id, "log", {"message": msg},
                                    run_id=run_id, step_id=step["id"], db=db,
                                )

                            step["approach"] = validated["approach"]
                            await self.emit_event(
                                plan_id, "log",
                                {"message": f"Attempt {attempt_num}: {validated['approach']}"},
                                run_id=run_id, step_id=step["id"], db=db,
                            )

                            # Syntax check BEFORE writing, then write validated files
                            syntax_results = verify_files_syntax(
                                validated["files"],
                                docker_available=docker_available,
                            )
                            syntax_failures = [r for r in syntax_results if r["status"] == "failed"]
                            if syntax_failures:
                                err_summary = "; ".join(f"{r['path']}: {r['detail']}" for r in syntax_failures)
                                raise ValueError(f"Syntax check failed — {err_summary}")

                            step_diffs: list[str] = []
                            for f_entry in validated["files"]:
                                write_res = await agent_tools.write_file(
                                    f_entry["path"],
                                    f_entry["content"],
                                    base_root=project_root,
                                    max_bytes=max_file_bytes,
                                )
                                if write_res.get("status") != "success":
                                    raise RuntimeError(write_res.get("message") or f"Failed writing {f_entry['path']}")
                                is_new = bool(write_res.get("is_new"))
                                diff_text = str(write_res.get("diff") or "")
                                if diff_text:
                                    step_diffs.append(diff_text)
                                file_records[f_entry["path"]] = {
                                    "path": f_entry["path"],
                                    "badge": "new" if is_new else "modified",
                                    "size": write_res.get("size", len(f_entry["content"])),
                                    "diff": diff_text,
                                    "updated_at": _now_iso(),
                                }
                                existing_files[f_entry["path"]] = f_entry["content"]
                                await self.emit_event(
                                    plan_id, "file_changed",
                                    {
                                        "path": f_entry["path"],
                                        "badge": "new" if is_new else "modified",
                                        "diff": diff_text[:4000],
                                        "size": write_res.get("size", len(f_entry["content"])),
                                    },
                                    run_id=run_id, step_id=step["id"], db=db,
                                )

                            all_checks.extend(syntax_results)
                            if validated["run_instructions"]:
                                run_instructions_parts.append(validated["run_instructions"])
                            attempt_rec = {
                                "attempt": attempt_num,
                                "approach": validated["approach"],
                                "status": "done",
                                "files": [f["path"] for f in validated["files"]],
                                "timestamp": _now_iso(),
                            }
                            step["attempts"].append(attempt_rec)
                            step["output"] = validated["summary"]
                            step["diff"] = "\n".join(step_diffs)
                            step["logs"].append(validated["summary"])
                            step["status"] = "done"
                            step["error"] = None
                            step_succeeded = True
                            await _save()
                            await self.emit_event(
                                plan_id, "step_done",
                                {
                                    "status": "done",
                                    "summary": validated["summary"],
                                    "approach": validated["approach"],
                                    "checks": syntax_results,
                                },
                                run_id=run_id, step_id=step["id"], db=db,
                            )
                            break

                        except Exception as exc:
                            err_msg = redact_secrets(str(exc))[:300]
                            cause = err_msg.split("—", 1)[0].strip()[:120]
                            attempt_rec = {
                                "attempt": attempt_num,
                                "approach": step.get("approach") or f"Attempt {attempt_num}",
                                "status": "failed",
                                "cause": cause,
                                "error": err_msg,
                                "timestamp": _now_iso(),
                            }
                            step_attempts.append(attempt_rec)
                            step["attempts"].append(attempt_rec)
                            step["error"] = err_msg
                            step["logs"].append(f"Attempt {attempt_num} failed: {err_msg}")
                            await _save()
                            await self.emit_event(
                                plan_id, "attempt_failed",
                                {
                                    "attempt": attempt_num,
                                    "max_attempts": max_attempts,
                                    "cause": cause,
                                    "error": err_msg,
                                    "status": "retrying" if attempt_num < max_attempts else "failed",
                                },
                                run_id=run_id, step_id=step["id"], db=db,
                            )

                    if ctrl.stop_event.is_set():
                        final_state = "stopped"
                        break

                    if not step_succeeded:
                        step["status"] = "failed"
                        final_state = "paused"
                        doc["paused_info"] = {
                            "step_id": step["id"],
                            "tried": [
                                f"Attempt {a['attempt']}: {a.get('approach')} ({a.get('cause')})"
                                for a in step_attempts
                            ],
                            "why_failed": step.get("error") or "Step failed after maximum retries.",
                            "what_needed": "Clarify the requirement, edit this step, Retry, or Skip to continue.",
                        }
                        await _save()
                        await self.emit_event(
                            plan_id, "step_failed",
                            {
                                "status": "failed",
                                "error": step.get("error"),
                                "paused_info": doc["paused_info"],
                            },
                            run_id=run_id, step_id=step["id"], db=db,
                        )
                        break

                if final_state in {"paused", "stopped"}:
                    break

        # Finalize run state
        all_statuses = [s.get("status") for s in doc.get("steps", [])]
        done_count = sum(1 for st in all_statuses if st == "done")
        failed_count = sum(1 for st in all_statuses if st == "failed")
        skipped_count = sum(1 for st in all_statuses if st == "skipped")
        elapsed_s = round(time.monotonic() - start_time, 1)

        if final_state not in {"paused", "stopped"}:
            if failed_count > 0 and done_count == 0:
                final_state = "failed"
            elif failed_count > 0 or skipped_count > 0:
                final_state = "completed_with_issues"
            else:
                final_state = "completed"

        doc["run_state"] = final_state
        doc["status"] = final_state
        doc["elapsed_s"] = elapsed_s
        doc["retry_count"] = total_retries
        if run_instructions_parts:
            doc["run_instructions"] = "\n".join(dict.fromkeys(run_instructions_parts))
        doc["summary"] = (
            f"{final_state.replace('_', ' ').title()} · "
            f"{done_count} step{'s' if done_count != 1 else ''}"
            + (f" · {total_retries} retr{'ies' if total_retries != 1 else 'y'}" if total_retries else "")
            + f" · {elapsed_s:.0f}s"
        )
        await _save()
        await self.emit_event(
            plan_id,
            "run_done",
            {
                "run_state": final_state,
                "summary": doc["summary"],
                "done_count": done_count,
                "failed_count": failed_count,
                "skipped_count": skipped_count,
                "retry_count": total_retries,
                "elapsed_s": elapsed_s,
                "paused_info": doc.get("paused_info"),
                "checks": all_checks[-20:],
                "run_instructions": doc.get("run_instructions") or "",
            },
            run_id=run_id,
            db=db,
        )
        owner_id = doc.get("user_id")
        if owner_id and final_state in {"completed", "completed_with_issues", "failed"}:
            try:
                from app.services.notification_dispatcher import emit_notification
                await emit_notification(
                    db,
                    str(owner_id),
                    title=f"Build {final_state.replace('_', ' ')}",
                    message=doc["summary"],
                    channel="ai_alerts",
                    severity="high" if final_state == "failed" else "info",
                )
            except Exception as exc:
                logger.debug("Plan completion notification skipped: %s", exc)
        return doc

    def list_project_files(self, plan_id: str, file_records: list[dict[str, Any]] | None = None) -> list[dict[str, Any]]:
        """Return safe project files with content, badge, size, and diff."""
        project_root = agent_tools.get_project_root(plan_id)
        badge_by_path = {
            f["path"]: f for f in (file_records or []) if isinstance(f, dict) and f.get("path")
        }
        contents = self._load_existing_project_files(project_root)
        items: list[dict[str, Any]] = []
        for path in sorted(contents.keys()):
            rec = badge_by_path.get(path, {})
            items.append({
                "path": path,
                "badge": rec.get("badge") or "new",
                "size": len(contents[path].encode("utf-8")),
                "content": contents[path],
                "diff": rec.get("diff") or "",
            })
        return items

    def read_project_file(self, plan_id: str, rel_path: str) -> tuple[str, str]:
        project_root = agent_tools.get_project_root(plan_id)
        full = agent_tools._get_safe_path(rel_path, base_root=project_root)
        if not os.path.isfile(full):
            raise FileNotFoundError(f"File '{rel_path}' not found.")
        with open(full, "r", encoding="utf-8", errors="ignore") as f:
            return os.path.basename(full), f.read()

    def build_project_zip(self, plan_id: str) -> bytes:
        project_root = agent_tools.get_project_root(plan_id)
        contents = self._load_existing_project_files(project_root)
        buf = io.BytesIO()
        with zipfile.ZipFile(buf, "w", compression=zipfile.ZIP_DEFLATED) as zf:
            for path, text in sorted(contents.items()):
                zf.writestr(path, text)
        return buf.getvalue()


plan_build_service = PlanBuildService()

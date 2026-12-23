"""Validated DAG Planner, parallel layer Executor with resume state, and 1-revision Verifier."""

import asyncio
import logging
import time
from datetime import datetime, timezone
from typing import Any, Awaitable, Callable, Literal
from uuid import uuid4

from pydantic import BaseModel, Field, model_validator

from .tool_registry import StepMetric, redact_secrets

logger = logging.getLogger(__name__)

MAX_DEFAULT_STEPS = 8
CORE_ROLES = {"researcher", "coder", "reviewer", "synthesizer"}

# Map legacy 11 personas cleanly into the 4 core typed roles without breaking dashboard
ROLE_ALIAS_MAP = {
    "planner": "researcher",
    "architect": "researcher",
    "threat_intel": "researcher",
    "compliance": "reviewer",
    "auditor": "reviewer",
    "optimizer": "reviewer",
    "debugger": "coder",
    "devops": "coder",
    "researcher": "researcher",
    "coder": "coder",
    "reviewer": "reviewer",
    "synthesizer": "synthesizer",
}


class AgentInput(BaseModel):
    step_id: str
    goal: str
    role: Literal["researcher", "coder", "reviewer", "synthesizer"]
    context: str = ""
    dependency_outputs: dict[str, str] = Field(default_factory=dict)


class AgentOutput(BaseModel):
    step_id: str
    role: Literal["researcher", "coder", "reviewer", "synthesizer"]
    content: str
    input_tokens: int = 0
    output_tokens: int = 0
    est_cost_usd: float = 0.0
    model_used: str = ""


class PlanStep(BaseModel):
    id: str = Field(..., min_length=1, max_length=64)
    title: str = Field(..., min_length=1, max_length=160)
    description: str = ""
    role: str = "coder"
    tool: str | None = None
    depends_on: list[str] = Field(default_factory=list)

    @property
    def canonical_role(self) -> str:
        return ROLE_ALIAS_MAP.get(self.role.lower(), "coder")


class WorkflowPlan(BaseModel):
    goal: str = Field(..., min_length=1)
    steps: list[PlanStep] = Field(..., min_length=1)
    max_steps: int = MAX_DEFAULT_STEPS

    @model_validator(mode="after")
    def _validate_dag(self):
        if len(self.steps) > self.max_steps:
            raise ValueError(f"Plan has {len(self.steps)} steps; max allowed is {self.max_steps}.")

        ids = [s.id for s in self.steps]
        if len(set(ids)) != len(ids):
            raise ValueError("Plan contains duplicate step IDs.")

        id_set = set(ids)
        for s in self.steps:
            for dep in s.depends_on:
                if dep not in id_set:
                    raise ValueError(f"Step '{s.id}' depends on unknown step '{dep}'.")
                if dep == s.id:
                    raise ValueError(f"Step '{s.id}' cannot depend on itself.")

        # Cycle check via Kahn's topological sort
        in_degree = {s.id: len(s.depends_on) for s in self.steps}
        children: dict[str, list[str]] = {s.id: [] for s in self.steps}
        for s in self.steps:
            for dep in s.depends_on:
                children[dep].append(s.id)

        queue = [sid for sid, deg in in_degree.items() if deg == 0]
        visited = 0
        while queue:
            cur = queue.pop(0)
            visited += 1
            for nxt in children[cur]:
                in_degree[nxt] -= 1
                if in_degree[nxt] == 0:
                    queue.append(nxt)

        if visited != len(self.steps):
            raise ValueError("Plan contains a dependency cycle (loop detected).")
        return self

    def topological_layers(self) -> list[list[PlanStep]]:
        """Group independent steps into parallel layers respecting depends_on order."""
        by_id = {s.id: s for s in self.steps}
        remaining = {s.id: set(s.depends_on) for s in self.steps}
        layers: list[list[PlanStep]] = []
        while remaining:
            ready = [sid for sid, deps in remaining.items() if not deps]
            if not ready:
                raise ValueError("Cycle detected while layering plan.")
            layers.append([by_id[sid] for sid in ready])
            for sid in ready:
                remaining.pop(sid)
            for deps in remaining.values():
                deps.difference_update(ready)
        return layers


class RunLimits(BaseModel):
    max_steps: int = MAX_DEFAULT_STEPS
    max_retries: int = 2
    max_time_s: float = 30.0
    max_cost_usd: float = 0.25
    base_backoff_s: float = 0.1


StepRunner = Callable[[AgentInput], Awaitable[AgentOutput]]
FallbackRunner = Callable[[AgentInput, Exception], Awaitable[AgentOutput]]
ProgressCallback = Callable[[dict[str, Any]], Awaitable[None]]


class DAGExecutor:
    """Executes validated WorkflowPlan layers with retry/backoff, fallback, cancellation, and resume."""

    async def run(
        self,
        plan: WorkflowPlan,
        runner: StepRunner,
        *,
        db=None,
        user_id: str = "anonymous",
        run_id: str | None = None,
        limits: RunLimits | None = None,
        cancel_event: asyncio.Event | None = None,
        fallback_runner: FallbackRunner | None = None,
        on_progress: ProgressCallback | None = None,
        context_builder: Callable[[PlanStep, dict[str, str]], str] | None = None,
        resume_state: dict[str, Any] | None = None,
    ) -> dict[str, Any]:
        limits = limits or RunLimits(max_steps=plan.max_steps)
        if len(plan.steps) > limits.max_steps:
            raise ValueError(f"Plan exceeds max_steps limit ({limits.max_steps}).")

        wf_run_id = run_id or (resume_state or {}).get("run_id") or f"run_{uuid4().hex[:12]}"
        start_time = time.monotonic()

        # Resume previously completed steps if resuming a failed run
        completed_outputs: dict[str, str] = dict((resume_state or {}).get("results") or {})
        step_statuses: dict[str, str] = dict((resume_state or {}).get("step_statuses") or {})
        for s in plan.steps:
            step_statuses.setdefault(s.id, "completed" if s.id in completed_outputs else "pending")

        metrics: list[StepMetric] = []
        total_cost = float((resume_state or {}).get("total_cost_usd") or 0.0)
        errors: dict[str, str] = {}
        cancelled = False

        async def _persist(overall_status: str):
            if db is None or not hasattr(db, "workflow_runs"):
                return
            doc = {
                "run_id": wf_run_id,
                "user_id": user_id,
                "goal": plan.goal,
                "status": overall_status,
                "plan": plan.model_dump(),
                "step_statuses": dict(step_statuses),
                "results": dict(completed_outputs),
                "errors": dict(errors),
                "total_cost_usd": round(total_cost, 6),
                "metrics": [m.to_log_dict() for m in metrics],
                "updated_at": datetime.now(timezone.utc),
            }
            await db.workflow_runs.update_one(
                {"run_id": wf_run_id},
                {"$set": doc},
                upsert=True,
            )

        async def _emit(step_id: str, status: str, detail: str = ""):
            if on_progress:
                try:
                    await on_progress({
                        "run_id": wf_run_id,
                        "step_id": step_id,
                        "status": status,
                        "detail": detail,
                    })
                except Exception as exc:
                    logger.debug("DAG progress callback failed for step %s: %s", step_id, exc)

        async def _exec_step(step: PlanStep) -> tuple[str, AgentOutput | None, StepMetric]:
            metric = StepMetric(step_id=step.id, target=step.canonical_role, status="running")
            if step.id in completed_outputs:
                metric.status = "skipped"
                return step.id, None, metric

            if cancel_event and cancel_event.is_set():
                metric.status = "cancelled"
                return step.id, None, metric

            if any(dep in errors or step_statuses.get(dep) != "completed" for dep in step.depends_on):
                metric.status = "skipped"
                metric.error = "Dependency failed or incomplete"
                return step.id, None, metric

            elapsed = time.monotonic() - start_time
            if elapsed >= limits.max_time_s:
                metric.status = "failed"
                metric.error = f"Time budget exceeded ({limits.max_time_s}s)"
                return step.id, None, metric

            if total_cost >= limits.max_cost_usd:
                metric.status = "failed"
                metric.error = f"Cost budget exceeded (${limits.max_cost_usd:.4f})"
                return step.id, None, metric

            step_statuses[step.id] = "running"
            await _emit(step.id, "running", step.title)

            dep_outputs = {d: completed_outputs[d] for d in step.depends_on if d in completed_outputs}
            ctx = context_builder(step, dep_outputs) if context_builder else ""
            agent_in = AgentInput(
                step_id=step.id,
                goal=f"{step.title}: {step.description}".strip(": "),
                role=step.canonical_role,  # type: ignore[arg-type]
                context=ctx,
                dependency_outputs=dep_outputs,
            )

            t0 = time.monotonic()
            last_exc: Exception | None = None
            for attempt in range(limits.max_retries + 1):
                if cancel_event and cancel_event.is_set():
                    metric.status = "cancelled"
                    metric.latency_ms = (time.monotonic() - t0) * 1000
                    return step.id, None, metric
                metric.attempts = attempt + 1
                try:
                    remaining_s = max(0.2, limits.max_time_s - (time.monotonic() - start_time))
                    out = await asyncio.wait_for(runner(agent_in), timeout=remaining_s)
                    metric.latency_ms = (time.monotonic() - t0) * 1000
                    metric.input_tokens = out.input_tokens
                    metric.output_tokens = out.output_tokens
                    metric.est_cost_usd = out.est_cost_usd
                    metric.status = "completed"
                    return step.id, out, metric
                except Exception as exc:
                    last_exc = exc
                    if attempt < limits.max_retries:
                        await asyncio.sleep(limits.base_backoff_s * (2 ** attempt))

            # Optional fallback model after retries are exhausted
            if fallback_runner is not None and last_exc is not None and not (cancel_event and cancel_event.is_set()):
                try:
                    out = await fallback_runner(agent_in, last_exc)
                    metric.latency_ms = (time.monotonic() - t0) * 1000
                    metric.input_tokens = out.input_tokens
                    metric.output_tokens = out.output_tokens
                    metric.est_cost_usd = out.est_cost_usd
                    metric.status = "completed"
                    return step.id, out, metric
                except Exception as fb_exc:
                    last_exc = fb_exc

            metric.latency_ms = (time.monotonic() - t0) * 1000
            metric.status = "failed"
            metric.error = redact_secrets(str(last_exc)) if last_exc else "Step failed"
            return step.id, None, metric

        await _persist("running")
        for layer in plan.topological_layers():
            if cancel_event and cancel_event.is_set():
                cancelled = True
                break
            results = await asyncio.gather(*(_exec_step(s) for s in layer), return_exceptions=True)
            for res in results:
                if isinstance(res, Exception):
                    logger.warning("Unexpected layer error: %s", redact_secrets(str(res)))
                    continue
                sid, out, metric = res
                metrics.append(metric)
                if metric.status == "completed" and out is not None:
                    completed_outputs[sid] = out.content
                    step_statuses[sid] = "completed"
                    total_cost += out.est_cost_usd
                    await _emit(sid, "completed")
                elif metric.status == "cancelled":
                    cancelled = True
                    step_statuses[sid] = "cancelled"
                    await _emit(sid, "cancelled")
                elif metric.status == "failed":
                    step_statuses[sid] = "failed"
                    errors[sid] = metric.error or "Failed"
                    await _emit(sid, "failed", errors[sid])
                elif metric.status == "skipped" and sid not in completed_outputs:
                    step_statuses[sid] = "skipped"
                    errors[sid] = metric.error or "Skipped"
                    await _emit(sid, "skipped", errors[sid])
            await _persist("running")

        overall = (
            "cancelled" if cancelled
            else ("partial" if errors and completed_outputs else ("failed" if errors else "completed"))
        )
        await _persist(overall)
        logger.info(
            "DAG run %s finished: status=%s completed=%d failed=%d cost=$%.5f elapsed=%.2fs",
            wf_run_id, overall, len(completed_outputs), len(errors), total_cost, time.monotonic() - start_time,
        )
        return {
            "run_id": wf_run_id,
            "status": overall,
            "results": completed_outputs,
            "step_statuses": step_statuses,
            "errors": errors,
            "partial": bool(errors and completed_outputs) or (cancelled and bool(completed_outputs)),
            "total_cost_usd": round(total_cost, 6),
            "metrics": [m.to_log_dict() for m in metrics],
        }


async def verify_and_revise_once(
    goal: str,
    draft_answer: str,
    verifier: Callable[[str, str], Awaitable[dict[str, Any]]],
    reviser: Callable[[str, str, str], Awaitable[str]],
) -> dict[str, Any]:
    """Check draft answer against goal; allow at most ONE revision pass."""
    check = await verifier(goal, draft_answer)
    if check.get("passed", True):
        return {"answer": draft_answer, "verified": True, "revised": False, "issues": []}

    issues = check.get("issues") or []
    feedback = "; ".join(str(i) for i in issues) if issues else str(check.get("feedback") or "Needs refinement.")
    revised_answer = await reviser(goal, draft_answer, feedback)
    return {
        "answer": revised_answer,
        "verified": True,
        "revised": True,
        "issues": issues,
    }


dag_executor = DAGExecutor()

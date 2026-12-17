from dataclasses import dataclass
import logging
import re
import time
from typing import Literal, Optional

logger = logging.getLogger(__name__)

_COMPLEX_INTENT_RE = re.compile(
    r"\b("
    r"architect(?:ure)?|system\s+design|microservice|distributed|database|"
    r"schema|migrat(?:e|ion)|refactor|debug(?:ging)?|traceback|stack\s*trace|"
    r"orchestrat(?:e|ion)|multi[- ]step|agent(?:ic)?|tool\s*call(?:ing)?|"
    r"security\s+audit|vulnerabilit(?:y|ies)|owasp|penetration|pipeline|"
    r"kubernetes|dockerfile|docker-compose|full[- ]stack|end[- ]to[- ]end|"
    r"implement\s+a\s+full|production[- ]grade"
    r")\b",
    re.IGNORECASE,
)


@dataclass(frozen=True)
class RouteDecision:
    target: Literal["local", "cloud"]
    reason: str
    estimated_tokens: int
    latency_ms: float


class TaskRouter:
    """Deterministic low-latency classifier routing simple tasks locally and complex ones to Cloud."""

    @staticmethod
    def estimate_tokens(prompt: str, history: Optional[list[dict]] = None) -> int:
        total_chars = len(prompt or "")
        if history:
            total_chars += sum(len(str(msg.get("content", ""))) for msg in history)
        return max(1, total_chars // 4) if total_chars > 0 else 0

    def route(
        self,
        prompt: str,
        *,
        history: Optional[list[dict]] = None,
        msg_type: str = "generate",
        plan_mode: bool = False,
        deep_mode: bool = False,
        file_ids: Optional[list[str]] = None,
        force_cloud: bool = False,
        force_local: bool = False,
        local_enabled: bool = True,
        token_threshold: int = 1500,
    ) -> RouteDecision:
        t0 = time.perf_counter()
        est_tokens = self.estimate_tokens(prompt, history)

        if force_cloud:
            decision = self._build("cloud", "override:force_cloud", est_tokens, t0)
        elif force_local and local_enabled:
            decision = self._build("local", "override:force_local", est_tokens, t0)
        elif not local_enabled:
            decision = self._build("cloud", "local_disabled", est_tokens, t0)
        elif deep_mode:
            decision = self._build("cloud", "mode:deep", est_tokens, t0)
        elif plan_mode:
            decision = self._build("cloud", "mode:plan", est_tokens, t0)
        elif file_ids:
            decision = self._build("cloud", "attachments_present", est_tokens, t0)
        elif msg_type in ("debug", "file_analysis", "file_debug"):
            decision = self._build("cloud", f"type:{msg_type}", est_tokens, t0)
        elif est_tokens > token_threshold:
            decision = self._build("cloud", "token_threshold_exceeded", est_tokens, t0)
        elif _COMPLEX_INTENT_RE.search(prompt or ""):
            decision = self._build("cloud", "complex_engineering_intent", est_tokens, t0)
        else:
            decision = self._build("local", "simple_task", est_tokens, t0)

        logger.info(
            f"🧭 [TASK ROUTER] target={decision.target} | reason={decision.reason} | "
            f"tokens={decision.estimated_tokens} | latency_ms={decision.latency_ms}"
        )
        return decision

    @staticmethod
    def _build(
        target: Literal["local", "cloud"],
        reason: str,
        est_tokens: int,
        start_perf: float,
    ) -> RouteDecision:
        latency_ms = round((time.perf_counter() - start_perf) * 1000.0, 3)
        return RouteDecision(
            target=target,
            reason=reason,
            estimated_tokens=est_tokens,
            latency_ms=latency_ms,
        )


task_router = TaskRouter()

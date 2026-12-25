"""
Orchestrator Service v2.0 — Collaborative Multi-Agent Engine
=============================================================
The central nervous system of Jinnling 2.0.

Replaces the old failover-based architecture with a parallel,
collaborative multi-LLM intelligence system where specialized
agents work together simultaneously.

Architecture:
1. Security Gateway scans the prompt
2. Task Analyzer classifies intent and selects expert team
3. Agents execute in parallel with role-specific system prompts
4. Synthesis Engine (Judge) merges outputs
5. Audit Logger records the entire workflow
"""

import asyncio
import logging
import time
import json
from typing import List, Dict, Any, Optional
from datetime import datetime, timezone

# Core Services
from . import gemini_service as gemini_mod
from . import groq_service as groq_mod
from . import openrouter_service as openrouter_mod
from .provider_limits import (
    get_unlocked_model_options,
    mark_model_unavailable,
)
from .subscriptions import get_user_subscription, is_model_allowed_for_plan
from app.config import get_settings

# 2.0 Modules
from .agent_roles import AgentRole, AGENT_PERSONAS, get_agent_config
from .task_analyzer import task_analyzer
from .security_gateway import security_gateway
from .synthesis_engine import synthesis_engine
from .audit_logger import audit_logger
from .agent_tools_service import agent_tools
from .context_manager import context_manager
from .tool_registry import fence_untrusted_data
from .indexer_service import indexer
from .redis_service import redis_service
from .tracing_service import trace_span
from .llm_logger import llm_request_scope, llm_stage
from ..prompts.templates import SYSTEM_INSTRUCTION

logger = logging.getLogger(__name__)


class AIOrchestrator:
    """
    Jinnling 2.0 — Collaborative Multi-Agent Orchestration Engine.

    Lifecycle: SCAN → ANALYZE → ROUTE → EXECUTE → SYNTHESIZE → AUDIT
    """

    def __init__(self):
        # Orchestration metrics
        self._total_orchestrations = 0
        self._total_agent_calls = 0

    # ============================================================
    # PRIMARY ENTRY POINT: Collaborative Response
    # ============================================================

    async def get_collaborative_response(
        self,
        prompt: str,
        history: List[Dict] = None,
        user_id: str = "anonymous",
        user_level: str = "intermediate",
    ) -> Dict[str, Any]:
        """
        The v2.0 orchestration pipeline:
        1. SECURITY SCAN → 2. TASK ANALYSIS → 3. RAG CONTEXT →
        4. PARALLEL AGENTS → 5. SYNTHESIS → 6. AUDIT
        """
        with llm_request_scope(stage="deep"):
            return await self._run_collaborative_response(
                prompt, history, user_id=user_id, user_level=user_level
            )

    async def _run_collaborative_response(
        self,
        prompt: str,
        history: List[Dict] = None,
        user_id: str = "anonymous",
        user_level: str = "intermediate",
    ) -> Dict[str, Any]:
        """Internal collaborative pipeline wrapped in llm_request_scope."""
        history = history or []
        workflow_id = f"wf_{int(time.time())}_{self._total_orchestrations}"
        self._total_orchestrations += 1
        start_time = time.time()

        await audit_logger.log("THINK", "orchestrator", "workflow_started",
                               {"prompt_length": len(prompt), "user_id": user_id},
                               user_id=user_id, workflow_id=workflow_id)

        # ── Step 0: Semantic Cache Check ──
        from app.services.socket_manager import manager as socket_manager
        await socket_manager.broadcast_to_user(user_id, {"type": "orchestration_state", "message": "Analyzing prompt intent..."})
        cache_key = f"cache:{user_id}:{prompt}"
        cached_res = await redis_service.get(cache_key)
        if cached_res:
            await audit_logger.log("OBSERVE", "orchestrator", "cache_hit", 
                                   {"prompt_preview": prompt[:30]}, user_id=user_id, workflow_id=workflow_id)
            cached_res["workflow_id"] = workflow_id
            cached_res["cached"] = True
            return cached_res

        # ── Step 1: Security Gateway ──
        security_result = await security_gateway.scan_prompt(prompt, user_id)
        if security_result["verdict"] == "BLOCKED":
            await audit_logger.log("SECURITY", "security_gateway", "prompt_blocked",
                                   {"threats": security_result["threats_detected"]},
                                   user_id=user_id, workflow_id=workflow_id)
            return {
                "answer": "⚠️ Your request was blocked by the Security Gateway due to potentially unsafe content.",
                "strategy": "blocked_by_security",
                "models_participated": [],
                "security_verdict": "BLOCKED",
                "workflow_id": workflow_id,
                "latency": round(time.time() - start_time, 2),
            }

        clean_prompt = security_result["cleaned_prompt"]

        # ── Step 2: Task Analysis ──
        await socket_manager.broadcast_to_user(user_id, {"type": "orchestration_state", "message": "Assembling specialized AI team..."})
        analysis = await task_analyzer.analyze(clean_prompt)
        task_type = analysis["task_type"]
        selected_agents = analysis["selected_agents"]

        await audit_logger.log("PLAN", "task_analyzer", f"classified_as_{task_type}",
                               {"agents": selected_agents, "confidence": analysis["confidence"]},
                               user_id=user_id, workflow_id=workflow_id)

        # ── Step 3: Route simple vs complex + Context Manager optimization ──
        if analysis.get("route") == "direct":
            await socket_manager.broadcast_to_user(user_id, {"type": "orchestration_state", "message": "Generating direct response..."})
            direct_answer = await self._emergency_fallback(clean_prompt, history)
            total_latency = round(time.time() - start_time, 2)
            direct_response = {
                "answer": direct_answer,
                "strategy": "direct_single_model",
                "models_participated": ["gemini-direct"],
                "task_type": task_type,
                "security_verdict": security_result["verdict"],
                "workflow_id": workflow_id,
                "latency": total_latency,
                "parallel_execution": False,
            }
            await redis_service.set(cache_key, direct_response, expire_seconds=21600)
            return direct_response

        await socket_manager.broadcast_to_user(user_id, {"type": "orchestration_state", "message": "Searching vector memory for context..."})
        context_snippets = await indexer.search_context(clean_prompt, user_id=user_id)
        raw_context = context_manager.optimize_context(context_snippets or [], clean_prompt, history)
        context_str = fence_untrusted_data("workspace_rag", raw_context) if raw_context else ""

        # ── Step 4: Parallel Agent Execution ──
        agent_tasks = []
        for agent_role_name in selected_agents:
            if agent_role_name == AgentRole.SYNTHESIZER.value:
                continue  # Synthesizer runs after all agents
            try:
                role_enum = AgentRole(agent_role_name)
                agent_tasks.append(
                    self._execute_agent(role_enum, clean_prompt, history, context_str, workflow_id, user_id=user_id)
                )
            except ValueError:
                logger.warning(f"Unknown agent role: {agent_role_name}")

        # Execute all agents in parallel with a global timeout
        await socket_manager.broadcast_to_user(user_id, {"type": "orchestration_state", "message": f"Agents executing in parallel: {', '.join(selected_agents)}..."})
        agent_outputs = []
        try:
            results = await asyncio.wait_for(
                asyncio.gather(*agent_tasks, return_exceptions=True),
                timeout=7.0,
            )
            for result in results:
                if isinstance(result, dict) and "error" not in result:
                    agent_outputs.append(result)
                elif isinstance(result, Exception):
                    logger.warning(f"⚠️ Agent failed: {result}")
        except asyncio.TimeoutError:
            logger.error("🛑 Agent parallel execution timed out after 7.0s.")
            await audit_logger.log("ERROR", "orchestrator", "parallel_timeout",
                                   workflow_id=workflow_id)

        # ── Step 5: Synthesis ──
        if agent_outputs:
            await socket_manager.broadcast_to_user(user_id, {"type": "orchestration_state", "message": "Synthesizing parallel agent outputs..."})
            synthesis_result = await synthesis_engine.synthesize(
                clean_prompt, agent_outputs, workflow_id
            )
            final_answer = synthesis_result["content"]
            strategy = synthesis_result["strategy"]
            agents_contributed = synthesis_result["agents_contributed"]
        else:
            # Emergency fallback: Direct Gemini call
            logger.warning("⚠️ No agent outputs. Falling back to direct Gemini.")
            final_answer = await self._emergency_fallback(clean_prompt, history)
            strategy = "emergency_gemini_fallback"
            agents_contributed = ["gemini-direct"]

        total_latency = round(time.time() - start_time, 2)

        await audit_logger.log("COMPLETE", "orchestrator", "workflow_finished",
                               {"latency": total_latency, "agents": agents_contributed,
                                "strategy": strategy},
                               user_id=user_id, workflow_id=workflow_id)

        final_response = {
            "answer": final_answer,
            "strategy": strategy,
            "models_participated": agents_contributed,
            "task_type": task_type,
            "security_verdict": security_result["verdict"],
            "workflow_id": workflow_id,
            "latency": total_latency,
            "parallel_execution": True,
        }

        # Store in cache (expire in 6 hours)
        await redis_service.set(cache_key, final_response, expire_seconds=21600)

        return final_response

    # Backward compatibility alias
    async def get_parallel_response(
        self,
        prompt: str,
        history=None,
        user_id: str = "anonymous",
        user_level: str = "intermediate",
    ):
        return await self.get_collaborative_response(
            prompt, history, user_id=user_id, user_level=user_level
        )

    async def stream_collaborative_response(
        self,
        prompt: str,
        history: List[Dict] = None,
        user_id: str = "anonymous",
        meta_out: Optional[Dict[str, Any]] = None,
        event_callback: Optional[Any] = None,
    ):
        """Stream-oriented collaborative pipeline emitting real per-role events."""
        history = history or []
        workflow_id = f"wf_{int(time.time())}_{self._total_orchestrations}"
        self._total_orchestrations += 1

        async def _emit(payload: Dict[str, Any]):
            if event_callback is not None:
                await event_callback(payload)

        # 1. Security scan
        await _emit({
            "type": "agent_status",
            "role": "security",
            "state": "working",
            "detail": "Scanning request for unsafe instructions",
        })
        security_result = await security_gateway.scan_prompt(prompt, user_id)
        if security_result["verdict"] == "BLOCKED":
            await _emit({
                "type": "agent_status",
                "role": "security",
                "state": "failed",
                "error": "Blocked by Security Gateway",
                "detail": "Request blocked due to unsafe content",
            })
            yield "⚠️ Your request was blocked by the Security Gateway due to potentially unsafe content."
            return
        await _emit({
            "type": "agent_status",
            "role": "security",
            "state": "done",
            "detail": "Passed safety check",
        })

        # 2 & 3. Run task analysis and workspace context search concurrently to cut TTFT
        clean_prompt = security_result["cleaned_prompt"]
        await _emit({
            "type": "agent_status",
            "role": "analyzer",
            "state": "working",
            "detail": "Classifying request and selecting specialist roles",
        })
        await _emit({
            "type": "agent_status",
            "role": "context",
            "state": "working",
            "detail": "Searching indexed workspace files for context",
        })
        analysis, context_snippets = await asyncio.gather(
            task_analyzer.analyze(clean_prompt),
            indexer.search_context(clean_prompt, user_id=user_id),
        )
        task_type = str(analysis.get("task_type") or "general")
        selected_agents = [
            r for r in analysis["selected_agents"] if r != AgentRole.SYNTHESIZER.value
        ]
        role_summary = ", ".join(r.replace("_", " ").title() for r in selected_agents) or "None"
        await _emit({
            "type": "agent_status",
            "role": "analyzer",
            "state": "done",
            "detail": f"Task: {task_type} · Selected: {role_summary}",
        })
        context_str = (
            fence_untrusted_data(
                "workspace_rag",
                "\n".join([f"--- FILE: {c['path']} ---\n{c['content']}" for c in context_snippets]),
            )
            if context_snippets
            else ""
        )
        if context_snippets:
            names = [str(c.get("path", "")).replace("\\", "/").split("/")[-1] for c in context_snippets[:3]]
            names_str = ", ".join(n for n in names if n)
            await _emit({
                "type": "agent_status",
                "role": "context",
                "state": "done",
                "detail": f"Loaded {len(context_snippets)} snippet(s){f': {names_str}' if names_str else ''}",
            })
        else:
            await _emit({
                "type": "agent_status",
                "role": "context",
                "state": "done",
                "detail": "No matching workspace files found",
            })

        # Emit initial waiting status for every selected role.
        role_enums: List[AgentRole] = []
        for agent_role_name in selected_agents:
            try:
                role_enum = AgentRole(agent_role_name)
                cfg = get_agent_config(role_enum) or {}
                model_hint = str(cfg.get("preferred_model_name") or "").strip()
                role_enums.append(role_enum)
                await _emit({
                    "type": "agent_status",
                    "role": role_enum.value,
                    "state": "waiting",
                    "detail": f"Queued{f' ({model_hint})' if model_hint else ''}",
                })
            except ValueError:
                continue

        async def _run_role(role_enum: AgentRole) -> Dict[str, Any]:
            cfg = get_agent_config(role_enum) or {}
            agent_label = str(cfg.get("name") or role_enum.value.replace("_", " ").title())
            model_hint = str(cfg.get("preferred_model_name") or "").strip()
            await _emit({
                "type": "agent_status",
                "role": role_enum.value,
                "state": "working",
                "detail": f"Processing as {agent_label}{f' via {model_hint}' if model_hint else ''}",
            })
            try:
                result = await self._execute_agent(
                    role_enum, clean_prompt, history, context_str, workflow_id, user_id=user_id
                )
                if isinstance(result, dict) and "error" not in result:
                    used_model = str(result.get("model") or model_hint or "").strip()
                    latency = result.get("latency")
                    out_len = len(str(result.get("content") or ""))
                    parts = []
                    if latency is not None:
                        parts.append(f"{latency}s")
                    if used_model:
                        parts.append(used_model)
                    if out_len:
                        parts.append(f"{out_len:,} chars")
                    detail_txt = "Completed" + (f" · {' · '.join(parts)}" if parts else "")
                    await _emit({
                        "type": "agent_status",
                        "role": role_enum.value,
                        "state": "done",
                        "detail": detail_txt,
                    })
                    return result
                err_msg = result.get("error", "failed") if isinstance(result, dict) else "failed"
                await _emit({
                    "type": "agent_status",
                    "role": role_enum.value,
                    "state": "failed",
                    "error": str(err_msg)[:120],
                    "detail": f"{agent_label} returned an error",
                })
                return {"error": str(err_msg), "role": role_enum.value}
            except asyncio.CancelledError:
                await _emit({
                    "type": "agent_status",
                    "role": role_enum.value,
                    "state": "failed",
                    "error": "cancelled",
                    "detail": f"{agent_label} stopped or timed out",
                })
                raise
            except Exception as exc:
                await _emit({
                    "type": "agent_status",
                    "role": role_enum.value,
                    "state": "failed",
                    "error": str(exc)[:120],
                    "detail": f"{agent_label} encountered an unexpected error",
                })
                return {"error": str(exc), "role": role_enum.value}

        tasks = {role: asyncio.create_task(_run_role(role)) for role in role_enums}
        agent_outputs: List[Dict[str, Any]] = []
        failed_roles: List[str] = []

        if tasks:
            done, pending = await asyncio.wait(tasks.values(), timeout=6.5)
            for p in pending:
                p.cancel()
            for role, task in tasks.items():
                if task in pending:
                    failed_roles.append(role.value)
                    await _emit({
                        "type": "agent_status",
                        "role": role.value,
                        "state": "failed",
                        "error": "timed out after 6.5s",
                        "detail": "Skipped after 6.5s timeout so response stays fast",
                    })
                    continue
                try:
                    res = task.result()
                    if isinstance(res, dict) and "error" not in res:
                        agent_outputs.append(res)
                    else:
                        failed_roles.append(role.value)
                except Exception:
                    failed_roles.append(role.value)

        if agent_outputs:
            if meta_out is not None:
                meta_out["agents"] = [o.get("agent_name", "agent") for o in agent_outputs]
                if failed_roles:
                    meta_out["failed_agents"] = failed_roles
            await _emit({
                "type": "agent_status",
                "role": "synthesizer",
                "state": "working",
                "detail": f"Merging outputs from {len(agent_outputs)} role(s) into one answer",
            })
            if failed_roles:
                yield f"*Note: Partial multi-role synthesis — unavailable role(s): {', '.join(failed_roles)}.*\n\n"
            async for chunk in synthesis_engine.stream_synthesize(
                clean_prompt, agent_outputs, workflow_id, meta_out=meta_out
            ):
                yield chunk
            await _emit({
                "type": "agent_status",
                "role": "synthesizer",
                "state": "done",
                "detail": f"Merged {len(agent_outputs)} role output(s)",
            })
        else:
            await _emit({
                "type": "agent_status",
                "role": "synthesizer",
                "state": "working",
                "detail": "All roles unavailable — streaming direct fallback response",
            })
            if failed_roles:
                yield f"*Note: Specialist role(s) failed ({', '.join(failed_roles)}); falling back to direct response.*\n\n"
            contents = [
                {
                    "role": "model" if msg.get("role") in ("ai", "assistant") else "user",
                    "parts": [{"text": msg.get("content", "")}],
                }
                for msg in history
            ] + [{"role": "user", "parts": [{"text": clean_prompt}]}]
            with llm_stage("deep/fallback"):
                async for chunk in gemini_mod.stream_generate(contents, meta_out=meta_out):
                    yield chunk
            await _emit({
                "type": "agent_status",
                "role": "synthesizer",
                "state": "done",
                "detail": "Completed via direct fallback",
            })

    # ============================================================
    # AGENT EXECUTION
    # ============================================================

    async def _execute_agent(
        self,
        role: AgentRole,
        prompt: str,
        history: List[Dict],
        context: str,
        workflow_id: str,
        *,
        user_id: str = "",
    ) -> Dict[str, Any]:
        """
        Executes a single agent with its role-specific system prompt,
        preferred model, and workspace context.
        """
        config = get_agent_config(role)
        if not config:
            return {"error": f"No config for role {role}"}

        agent_name = config["name"]
        model_provider = config["preferred_model"]
        model_name = config["preferred_model_name"]
        system_prompt = config["system_prompt"]

        with llm_stage(f"deep/{role.value}"), trace_span(
            f"orchestrator.agent.{agent_name}",
            {
                "openinference.span.kind": "AGENT",
                "llm.provider": model_provider,
                "llm.model_name": model_name,
                "jinnling.workflow_id": workflow_id,
            },
        ) as agent_span:
            self._total_agent_calls += 1
            start = time.time()

            await audit_logger.log("ACT", agent_name, f"executing_with_{model_provider}",
                                   {"model": model_name}, workflow_id=workflow_id)

            # Build the agent's enhanced prompt
            enhanced_prompt = f"{system_prompt}\n\n"
            if context:
                enhanced_prompt += f"WORKSPACE CONTEXT:\n{context}\n\n"
            enhanced_prompt += f"USER REQUEST:\n{prompt}"

            try:
                content = await asyncio.wait_for(
                    self._call_provider(model_provider, enhanced_prompt, history, model_name, user_id=user_id),
                    timeout=15.0,
                )

                latency = round(time.time() - start, 2)
                agent_span.set_attribute("llm.latency_s", latency)
                agent_span.set_attribute("llm.output_chars", len(content))

                await audit_logger.log("OBSERVE", agent_name, "execution_success",
                                       {"latency": latency, "content_length": len(content)},
                                       workflow_id=workflow_id)

                return {
                    "agent_name": agent_name,
                    "role": role.value,
                    "content": content,
                    "model": model_name,
                    "latency": latency,
                }

            except asyncio.TimeoutError:
                agent_span.set_attribute("error.type", "timeout")
                logger.warning(f"🕒 Agent {agent_name} timed out (15s)")
                await audit_logger.log("ERROR", agent_name, "timeout",
                                       workflow_id=workflow_id)
                return {"agent_name": agent_name, "error": "Timeout"}

            except Exception as e:
                agent_span.record_exception(e)
                logger.error(f"❌ Agent {agent_name} failed: {e}")
                await audit_logger.log("ERROR", agent_name, f"failed: {e}",
                                       workflow_id=workflow_id)
                return {"agent_name": agent_name, "error": str(e)}

    async def _call_provider(
        self, provider: str, prompt: str, history: List[Dict], model_name: str, *, user_id: str = ""
    ) -> str:
        """Routes to an unlocked, available LLM provider and raises on error."""
        settings = get_settings()
        sub = await get_user_subscription(user_id, settings=settings) if user_id else {"plan": "free"}
        user_plan = sub["plan"]
        if not is_model_allowed_for_plan(model_name, user_plan, settings):
            unlocked = get_unlocked_model_options(settings, plan=user_plan, include_frontier=False)
            if not unlocked:
                raise RuntimeError("No unlocked models available")
            provider, model_name = unlocked[0]["provider"], unlocked[0]["model"]

        if provider == "gemini":
            contents = []
            for msg in history:
                role = msg.get("role", "user")
                if role in ("ai", "assistant"):
                    role = "model"
                contents.append({"role": role, "parts": [{"text": msg["content"]}]})
            contents.append({"role": "user", "parts": [{"text": prompt}]})
            result = await gemini_mod.generate(contents, model=model_name)

        elif provider == "groq":
            messages = history + [{"role": "user", "content": prompt}]
            result = await groq_mod.generate(messages, model=model_name)

        elif provider == "openrouter":
            messages = history + [{"role": "user", "content": prompt}]
            result = await openrouter_mod.generate(messages, model=model_name)

        else:
            raise ValueError(f"Unknown provider: {provider}")

        if not result or not result.strip() or result.lstrip().startswith(("[Error:", "Error:")):
            if result and "404" in result:
                mark_model_unavailable(model_name, "HTTP 404 Not Found")
            raise RuntimeError(result or f"Empty response from {provider}")
        return result

    async def _emergency_fallback(self, prompt: str, history: List[Dict]) -> str:
        """Last-resort direct call to Gemini."""
        try:
            contents = []
            for msg in history:
                contents.append({"role": msg["role"], "parts": [{"text": msg["content"]}]})
            contents.append({"role": "user", "parts": [{"text": prompt}]})
            with llm_stage("deep/fallback"):
                answer = await gemini_mod.generate(contents)
            if answer and answer.strip():
                return answer
        except Exception as e:
            logger.error(f"Orchestrator emergency fallback failed: {e}")
        return "AI can't generate answer, please try later"

    # ============================================================
    # PLAN GENERATION (Preserved from v1)
    # ============================================================

    async def generate_plan(self, prompt: str, history: List[Dict] = None) -> Dict[str, Any]:
        """Decomposes a complex goal into a multi-step execution plan."""
        history = history or []

        context_snippets = await indexer.search_context(prompt)
        context_str = "\n".join([f"--- FILE: {c['path']} ---\n{c['content']}" for c in context_snippets])

        planning_prompt = f"""
        YOU ARE AN ADVANCED PROJECT ARCHITECT WITH AUTONOMOUS TOOLS AND WORKSPACE AWARENESS.
        GOAL: {prompt}
        
        WORKSPACE CONTEXT:
        {context_str}
        
        AVAILABLE TOOLS:
        - write_file(path, content): Create or update a file.
        - run_command(command): Execute a shell command in workspace.
        - read_file(path): Read existing code for context.
        - list_files(path): Explore directory structure.
        
        TASK: Decompose this goal into 3-6 actionable engineering steps.
        FORMAT: RETURN ONLY VALID JSON.
        JSON STRUCTURE:
        {{
            "goal": "{prompt}",
            "steps": [
                {{
                    "id": "step_1",
                    "title": "Short title",
                    "description": "Technical detail",
                    "status": "pending",
                    "tool_call": {{
                        "action": "write_file | run_command | read_file | list_files",
                        "path": "relative/path/to/file",
                        "content": "Full code content for write_file",
                        "command": "shell command for run_command"
                    }}
                }}
            ]
        }}
        """

        try:
            with llm_request_scope(stage="plan/generate"):
                raw_response = await self._call_provider(
                    "gemini",
                    planning_prompt,
                    history,
                    get_settings().GEMINI_MODEL,
                )
            content = raw_response

            if "```json" in content:
                content = content.split("```json")[1].split("```")[0].strip()
            elif "```" in content:
                content = content.split("```")[1].split("```")[0].strip()

            plan_data = json.loads(content)
            plan_data["id"] = f"plan_{int(time.time())}"
            plan_data["created_at"] = datetime.now(timezone.utc).isoformat()
            plan_data["is_approved"] = False
            return plan_data

        except Exception as e:
            logger.error(f"Planning Error: {e}")
            return {
                "id": f"plan_{int(time.time())}",
                "goal": prompt,
                "created_at": datetime.now(timezone.utc).isoformat(),
                "is_approved": False,
                "steps": [
                    {"id": "step_1", "title": "Analyze Requirements", "description": f"Decompose: {prompt}", "status": "pending"},
                    {"id": "step_2", "title": "Implementation Phase", "description": "Execute the core logic.", "status": "pending"},
                    {"id": "step_3", "title": "Verification & Tests", "description": "Verify code against goal.", "status": "pending"},
                ],
            }

    # ============================================================
    # AUTONOMOUS PLAN EXECUTION (Preserved from v1)
    # ============================================================

    async def run_autonomous_plan(self, user_id: str, plan_id: str, plan_data: Dict[str, Any]):
        """Executes a validated multi-step DAG plan using DAGExecutor and ToolRegistry."""
        from app.services.socket_manager import manager as socket_manager
        from app.database import get_db
        from app.services.dag_executor import AgentInput, AgentOutput, DAGExecutor, PlanStep, WorkflowPlan
        from app.services.tool_registry import fence_untrusted_data

        workflow_id = f"auto_{plan_id}"
        await audit_logger.log("ACT", "orchestrator", "autonomous_plan_started",
                               {"plan_id": plan_id}, user_id=user_id, workflow_id=workflow_id)

        raw_steps = plan_data.get("steps", [])
        raw_by_id = {str(s.get("id")): s for s in raw_steps if isinstance(s, dict) and s.get("id")}
        dag_steps = [
            PlanStep(
                id=str(s.get("id") or f"step_{i + 1}"),
                title=str(s.get("title") or s.get("name") or f"Step {i + 1}"),
                description=str(s.get("description") or ""),
                role=str(s.get("role") or "coder"),
                tool=s.get("tool"),
                depends_on=list(s.get("depends_on") or []),
            )
            for i, s in enumerate(raw_steps)
            if isinstance(s, dict)
        ]
        workflow_plan = WorkflowPlan(
            goal=str(plan_data.get("goal") or plan_data.get("title") or plan_id),
            steps=dag_steps,
        )

        # Sync initial state to MongoDB
        db = None
        try:
            db = await get_db()
            await db.plans.update_one(
                {"id": plan_id},
                {"$set": {"status": "running", "is_approved": True, "steps": raw_steps}},
                upsert=True
            )
        except Exception as e:
            logger.error(f"Failed to save initial plan state: {e}")

        async def _on_progress(event: Dict[str, Any]):
            step_id = event.get("step_id")
            status = event.get("status", "running")
            if not step_id:
                return
            await socket_manager.broadcast_to_user(user_id, {
                "type": "plan_step_update",
                "step_id": step_id,
                "status": status,
            })
            if db is not None:
                try:
                    await db.plans.update_one(
                        {"id": plan_id, "steps.id": step_id},
                        {"$set": {"steps.$.status": status}},
                    )
                except Exception as e:
                    logger.error(f"Failed to update step status ({status}): {e}")

        async def _run_step(agent_in: AgentInput) -> AgentOutput:
            step = raw_by_id.get(agent_in.step_id, {})
            tool_call = step.get("tool_call")
            output = ""
            diff = None

            if tool_call:
                action = tool_call.get("action")
                try:
                    if action == "write_file":
                        res = await agent_tools.write_file(tool_call.get("path"), tool_call.get("content", ""))
                        output = f"✅ File written: {tool_call.get('path')}" if res["status"] == "success" else f"❌ Error: {res['message']}"
                        diff = res.get("diff")
                    elif action == "run_command":
                        res = await agent_tools.run_command(tool_call.get("command", ""))
                        raw_out = (res.get("stdout", "") + res.get("stderr", ""))
                        output = fence_untrusted_data("command_output", raw_out) if raw_out else (
                            f"✅ Command finished (Code: {res['exit_code']})" if res["status"] == "success" else f"❌ Error: {res.get('message')}"
                        )
                    elif action == "read_file":
                        res = await agent_tools.read_file(tool_call.get("path"))
                        output = fence_untrusted_data("file_content", res["content"]) if "content" in res else f"❌ Error: {res.get('message')}"
                    elif action == "list_files":
                        res = await agent_tools.list_files(tool_call.get("path", "."))
                        output = str(res.get("items", f"❌ Error: {res.get('message')}"))
                except Exception as e:
                    output = f"⚠️ Tool Execution Error: {e}"

                await socket_manager.broadcast_to_user(user_id, {
                    "type": "execution_log",
                    "step_id": agent_in.step_id,
                    "output": output,
                })

            if db is not None:
                try:
                    await db.plans.update_one(
                        {"id": plan_id, "steps.id": agent_in.step_id},
                        {"$set": {
                            "steps.$.status": "completed",
                            "steps.$.output": output,
                            "steps.$.diff": diff,
                            "steps.$.logs": [output] if output else [],
                        }},
                    )
                except Exception as e:
                    logger.error(f"Failed to save step result: {e}")

            await socket_manager.broadcast_to_user(user_id, {
                "type": "plan_step_update",
                "step_id": agent_in.step_id,
                "status": "completed",
                "output": output,
                "diff": diff,
            })
            return AgentOutput(step_id=agent_in.step_id, role=agent_in.role, content=output)

        executor = DAGExecutor()
        with llm_request_scope(stage="plan/execute"):
            result = await executor.run(
                workflow_plan,
                _run_step,
                db=db,
                user_id=user_id,
                run_id=workflow_id,
                on_progress=_on_progress,
            )
        final_status = result.get("status", "completed")

        # Sync final plan status to MongoDB
        if db is not None:
            try:
                await db.plans.update_one(
                    {"id": plan_id},
                    {"$set": {"status": final_status}}
                )
            except Exception as e:
                logger.error(f"Failed to update final plan status: {e}")

        await audit_logger.log("COMPLETE", "orchestrator", "autonomous_plan_finished",
                               {"plan_id": plan_id}, user_id=user_id, workflow_id=workflow_id)

        await socket_manager.broadcast_to_user(user_id, {
            "type": "mission_complete",
            "title": "Mission Complete 🚀",
            "body": "AI has successfully finished the orchestration plan.",
            "plan_id": plan_id,
        })

    def get_orchestration_stats(self) -> Dict[str, Any]:
        """Returns live orchestration metrics and real configured provider status."""
        from ..config import get_settings
        s = get_settings()

        def _entry(name: str, configured: bool, limit: str, tier: str) -> Dict[str, Any]:
            return {
                "name": name,
                "limit": limit,
                "status": "Active" if configured else "Unconfigured",
                "color": "0xFF22C55E" if configured else "0xFF9A9A9A",
                "tier": tier,
            }

        return {
            "total_orchestrations": self._total_orchestrations,
            "total_agent_calls": self._total_agent_calls,
            "security_stats": security_gateway.get_stats(),
            "audit_stats": audit_logger.get_stats(),
            "synthesis_count": synthesis_engine.synthesis_count,
            "model_limits": [
                _entry(
                    f"Google Gemini ({s.GEMINI_MODEL})",
                    bool(s.gemini_keys),
                    f"{len(s.gemini_keys)} key(s) configured",
                    "Primary & synthesis engine",
                ),
                _entry(
                    f"Groq ({s.GROQ_MODEL})",
                    bool(s.groq_keys),
                    f"{len(s.groq_keys)} key(s) configured",
                    "Parallel specialist & failover",
                ),
                _entry(
                    f"OpenRouter ({s.OPENROUTER_MODEL})",
                    bool(s.openrouter_keys),
                    f"{len(s.openrouter_keys)} key(s) configured",
                    "Paid-tier specialist & failover",
                ),
            ],
        }


# Global instance
orchestrator = AIOrchestrator()

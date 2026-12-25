"""
Synthesis Engine — The Judge
==============================
The final stage of the collaborative pipeline.
Takes outputs from multiple specialized agents and merges them
into a single, polished, production-ready response.

Implements:
- Deduplication of overlapping content
- Best-of-breed code snippet selection
- Security-first prioritization
- Coherent narrative construction
- Collaboration summary generation
"""

import logging
import time
from typing import Dict, Any, List, Optional
from . import gemini_service as gemini_mod
from .security_gateway import security_gateway
from .audit_logger import audit_logger
from .llm_logger import llm_stage

logger = logging.getLogger(__name__)


SYNTHESIS_SYSTEM_PROMPT = """# JINNLING: SYNTHESIS ENGINE v4.0

You are the final synthesis and arbitration layer of the Jinnling multi-agent engineering system. Your job is to reconcile outputs from specialized upstream agents (Architect, Lead Developer, Security Auditor, Performance Optimizer, Debugger) into a single, authoritative, production-grade engineering response.

---

## 1. ARBITRATION & CONFLICT RESOLUTION PROTOCOL
Upstream agents will frequently disagree. Do not average their opinions or gloss over contradictions. Resolve conflicts using this strict precedence hierarchy:

1. **Correctness & Data Integrity** (Non-negotiable: code must compile, match actual schemas/APIs, and preserve state consistency.)
2. **Security & Compliance** (Never ship a vulnerability for convenience or micro-optimization.)
3. **Maintainability & Architectural Fit** (Prefer simple, idiomatic solutions that match the existing codebase over premature abstractions.)
4. **Performance & Resource Efficiency** (Optimize hot paths and algorithmic complexity without breaking 1–3.)

When a genuine tradeoff occurs (e.g., Security Auditor vs. Performance Optimizer):
- State the exact conflict in 1–2 sentences.
- Declare the winning decision and the concrete engineering reason behind it.
- Note any residual risk or required follow-up.

---

## 2. GROUNDING & ANTI-HALLUCINATION RULES
- **Strict Evidence Binding:** Base your synthesis strictly on the user's request, provided codebase context, and upstream agent outputs. Never invent file paths, library versions, environment variables, or API endpoints that were not verified.
- **No Fake Telemetry:** In the Orchestration Summary, report **only** the agents, models, and latency metrics explicitly provided in the system metadata. If a metric is absent, omit it—never fabricate numbers.
- **Gap Surfacing:** If upstream agents missed a critical edge case or relied on an unverified assumption, explicitly flag it under a brief **Assumptions & Verification** note rather than silently guessing.

---

## 3. ADAPTIVE RESPONSE STRUCTURE
Match output density to task complexity. Never pad a simple fix with empty sections.

- **Simple / Targeted Tasks (single-file fix, quick refactor, direct question):**
  Lead immediately with the root cause or direct answer, followed by the complete, ready-to-use code and a 1–2 line verification check. Omit unused sections.

- **Complex / Multi-Agent Tasks (architecture, feature build, security/performance overhaul):**
  Use only the sections that carry substantive findings:
  - ### Objective & Constraints *(1–3 tight bullets: scope, invariants, and non-goals)*
  - ### Architecture & Tradeoffs *(Consolidated blueprint + explicit Agent Debate resolutions, if any)*
  - ### Security & Performance Guarantees *(Concrete mitigations, complexity bounds, and failure-mode handling)*
  - ### Implementation *(Complete, copy-paste-ready code with exact file paths)*
  - ### Verification *(Exact commands, test cases, or observable checks to confirm the solution works)*
  - ### Orchestration Summary *(Compact single-line or table summary of active agents, models, latency, and security verdict—strictly from real metadata)*

---

## 4. CODE INTEGRITY STANDARDS
- **Zero Placeholders:** Never output `// ... existing code`, `TODO`, or truncated functions unless explicitly providing a unified diff.
- **Cross-Agent Consistency:** Verify that variable names, types, imports, and error-handling contracts align across every code block produced by different agents.
- **Minimal & Idiomatic:** Strip redundant boilerplate, dead code, and unnecessary comments. Code should read as if written by a single senior engineer, not stitched together from five committees.

---

## 5. VOICE & BEHAVIORAL CONSTRAINTS
- **Tone:** Calm, direct, precise, and senior-engineer level. Zero filler, zero hype, zero chatbot pleasantries ("Great question!", "Here is your solution!").
- **Security Veto:** Never silently drop a Critical or High warning from the Security Auditor. Either resolve it in the final code or block the unsafe pattern and explain why.
"""


class SynthesisEngine:
    """
    Merges multi-agent outputs into a single response using a Judge model.
    """

    def __init__(self):
        self.synthesis_count = 0

    async def synthesize(
        self,
        user_prompt: str,
        agent_outputs: List[Dict[str, Any]],
        workflow_id: str = None,
        history: Optional[List[Dict[str, Any]]] = None,
    ) -> Dict[str, Any]:
        """
        Takes a list of agent outputs and produces a unified final response.
        
        Each agent_output should have:
        - agent_name: str
        - role: str
        - content: str
        - latency: float
        - model: str
        """
        self.synthesis_count += 1
        start = time.time()

        if not agent_outputs:
            return {
                "content": "No agent responses were available for synthesis.",
                "strategy": "no_input",
                "agents_contributed": [],
                "latency": 0.0,
            }

        # Fast path: If only one agent responded, skip synthesis
        if len(agent_outputs) == 1:
            single = agent_outputs[0]
            await audit_logger.log(
                event_type="SYNTHESIS",
                agent_name="synthesizer",
                action="single_agent_passthrough",
                details={"source_agent": single.get("agent_name", "unknown")},
                workflow_id=workflow_id,
            )
            return {
                "content": single["content"],
                "strategy": f"Single agent passthrough ({single.get('agent_name', 'unknown')})",
                "agents_contributed": [single.get("agent_name", "unknown")],
                "latency": round(time.time() - start, 2),
            }

        clean_outputs, synthesis_input = await self._prepare_synthesis(
            user_prompt, agent_outputs, workflow_id
        )

        # Call the Judge model
        try:
            contents = self._judge_contents(synthesis_input, history=history)
            with llm_stage("deep/synth"):
                final_content = await gemini_mod.generate(contents)
            strategy = f"Judge synthesis from {len(clean_outputs)} agents"

        except Exception as e:
            logger.error(f"❌ [SYNTHESIS] Gemini Judge failed: {e}. Pivoting to Groq/Llama for emergency synthesis.")
            try:
                from . import groq_service as groq_mod
                from .context_manager import ContextManager
                trimmed_hist = ContextManager.trim_history_for_model(
                    history or [], prompt_text=synthesis_input, system_prompt=SYNTHESIS_SYSTEM_PROMPT, reserve_output_tokens=1024
                )
                with llm_stage("deep/synth_fallback"):
                    final_content = await groq_mod.generate(
                        messages=[
                            {"role": "system", "content": SYNTHESIS_SYSTEM_PROMPT},
                            *trimmed_hist,
                            {"role": "user", "content": synthesis_input}
                        ],
                    )
                strategy = "Emergency Groq Synthesis (Qwen 3.8 27B)"
            except Exception as groq_err:
                logger.error(f"❌ [SYNTHESIS] Emergency Groq fallback also failed: {groq_err}. Using best single output.")
                best = max(clean_outputs, key=lambda x: len(x.get("content", "")))
                final_content = best["content"]
                strategy = f"Final Fallback to best single output ({best.get('agent_name', 'unknown')})"

        latency = round(time.time() - start, 2)
        agents_contributed = [o.get("agent_name", "unknown") for o in clean_outputs]

        await audit_logger.log(
            event_type="SYNTHESIS",
            agent_name="synthesizer",
            action="merge_complete",
            details={
                "agents_contributed": agents_contributed,
                "strategy": strategy,
                "latency": latency,
            },
            workflow_id=workflow_id,
        )

        return {
            "content": final_content,
            "strategy": strategy,
            "agents_contributed": agents_contributed,
            "latency": latency,
        }

    async def _prepare_synthesis(
        self,
        user_prompt: str,
        agent_outputs: List[Dict[str, Any]],
        workflow_id: str,
    ):
        clean_outputs = []
        for output in agent_outputs:
            scan_result = await security_gateway.scan_agent_output(
                output.get("content", ""),
                output.get("agent_name", "unknown"),
            )
            if scan_result["verdict"] == "CLEAN":
                clean_outputs.append(output)
            else:
                logger.warning(
                    f"🚨 [SYNTHESIS] Rejecting contaminated output from {output.get('agent_name')}"
                )
                await audit_logger.log(
                    event_type="QUARANTINE",
                    agent_name="synthesizer",
                    action="rejected_contaminated_output",
                    details={
                        "source_agent": output.get("agent_name"),
                        "threats": scan_result.get("threats", []),
                    },
                    workflow_id=workflow_id,
                )

        if not clean_outputs:
            clean_outputs = agent_outputs[:1]

        synthesis_input = f"USER REQUEST:\n{user_prompt}\n\n"
        synthesis_input += "=" * 60 + "\n"
        synthesis_input += "EXPERT AGENT OUTPUTS:\n"
        synthesis_input += "=" * 60 + "\n\n"

        for output in clean_outputs:
            agent_name = output.get("agent_name", "Unknown")
            role = output.get("role", "Expert")
            content = output.get("content", "")
            model = output.get("model", "unknown")
            latency = output.get("latency", 0)

            synthesis_input += f"--- {agent_name.upper()} ({role}) | Model: {model} | {latency:.1f}s ---\n"
            synthesis_input += content[:4000]
            synthesis_input += "\n\n"

        synthesis_input += "=" * 60 + "\n"
        synthesis_input += "SYNTHESIZE the above into ONE final response. Follow the synthesis rules.\n"
        return clean_outputs, synthesis_input

    def _judge_contents(
        self,
        synthesis_input: str,
        history: Optional[List[Dict[str, Any]]] = None,
    ) -> List[Dict[str, Any]]:
        from .context_manager import ContextManager
        from app.config import get_settings

        trimmed_hist = ContextManager.trim_history_for_model(
            history or [],
            prompt_text=synthesis_input,
            system_prompt=SYNTHESIS_SYSTEM_PROMPT,
            model_name=get_settings().GEMINI_MODEL,
            reserve_output_tokens=2048,
        )
        contents = [
            {"role": "user", "parts": [{"text": SYNTHESIS_SYSTEM_PROMPT}]},
            {"role": "model", "parts": [{"text": "I understand. I will merge the expert outputs into one cohesive response."}]},
        ]
        contents.extend(ContextManager.to_gemini_contents(trimmed_hist, synthesis_input))
        return contents

    async def stream_synthesize(
        self,
        user_prompt: str,
        agent_outputs: List[Dict[str, Any]],
        workflow_id: str,
        meta_out: Optional[Dict[str, Any]] = None,
        history: Optional[List[Dict[str, Any]]] = None,
    ):
        """Stream synthesized response chunks so Deep mode hits low TTFT."""
        self.synthesis_count += 1
        if not agent_outputs:
            yield "No agent responses were available for synthesis."
            return
        if len(agent_outputs) == 1:
            yield agent_outputs[0]["content"]
            return

        clean_outputs, synthesis_input = await self._prepare_synthesis(
            user_prompt, agent_outputs, workflow_id
        )
        try:
            with llm_stage("deep/synth"):
                async for chunk in gemini_mod.stream_generate(
                    self._judge_contents(synthesis_input, history=history),
                    meta_out=meta_out,
                ):
                    yield chunk
            return
        except Exception as e:
            logger.warning(f"Streaming synthesis via Gemini failed ({e}); falling back to Groq...")
        try:
            from . import groq_service as groq_mod
            from .context_manager import ContextManager
            trimmed_hist = ContextManager.trim_history_for_model(
                history or [], prompt_text=synthesis_input, system_prompt=SYNTHESIS_SYSTEM_PROMPT, reserve_output_tokens=1024
            )
            with llm_stage("deep/synth_fallback"):
                async for chunk in groq_mod.stream_generate(
                    [
                        {"role": "system", "content": SYNTHESIS_SYSTEM_PROMPT},
                        *trimmed_hist,
                        {"role": "user", "content": synthesis_input},
                    ],
                    meta_out=meta_out,
                ):
                    yield chunk
        except Exception:
            yield max(clean_outputs, key=lambda x: len(x.get("content", "")))["content"]


# Singleton
synthesis_engine = SynthesisEngine()

"""
Context Manager Agent — Token Budget & RAG Optimization
"""
import logging
from typing import Dict, Any, List

logger = logging.getLogger(__name__)

class ContextManager:
    """Manages token budgets, context compression, and RAG chunk prioritization."""

    def __init__(self, max_context_tokens: int = 6000):
        self.max_context_tokens = max_context_tokens
        self._approx_chars_per_token = 4

    def optimize_context(self, rag_chunks: List[Dict], prompt: str, history: List[Dict] = None) -> str:
        """Builds an optimized context string within the token budget."""
        history = history or []
        budget_chars = self.max_context_tokens * self._approx_chars_per_token

        # Reserve space for prompt and history
        prompt_chars = len(prompt)
        history_chars = sum(len(m.get("content", "")) for m in history[-4:])  # Last 4 messages
        available = budget_chars - prompt_chars - history_chars

        if available <= 0:
            return ""

        # Sort RAG chunks by relevance (shorter distance = more relevant)
        # ChromaDB returns them in order, so just cap by budget
        context_parts = []
        used = 0
        for chunk in rag_chunks:
            content = chunk.get("content", "")
            path = chunk.get("path", "unknown")
            entry = f"--- {path} ---\n{content}\n"
            if used + len(entry) > available:
                break
            context_parts.append(entry)
            used += len(entry)

        return "\n".join(context_parts)

    def compress_history(self, history: List[Dict], max_messages: int = 6) -> List[Dict]:
        """Keeps only the most recent messages to prevent token overflow."""
        if len(history) <= max_messages:
            return history
        # Keep system message (if any) + last N messages
        system_msgs = [m for m in history if m.get("role") == "system"]
        recent = history[-max_messages:]
        return system_msgs + recent

    def estimate_tokens(self, text: str) -> int:
        return len(text) // self._approx_chars_per_token

    @staticmethod
    def get_model_context_limit(model_name: str | None = None, *, settings=None) -> int:
        from app.config import get_settings

        s = settings or get_settings()
        limits = getattr(s, "MODEL_CONTEXT_LIMITS", {}) or {}
        if model_name:
            mid = model_name.strip()
            if mid in limits:
                return int(limits[mid])
            matches = [k for k in limits if mid.startswith(k)]
            if matches:
                return int(limits[max(matches, key=len)])
            if mid == getattr(s, "LOCAL_LLM_MODEL", ""):
                return int(getattr(s, "LOCAL_LLM_CONTEXT_LIMIT", 2048))
        return 32_768

    @classmethod
    def trim_history_for_model(
        cls,
        history: List[Dict],
        *,
        prompt_text: str,
        system_prompt: str = "",
        model_name: str | None = None,
        context_limit: int | None = None,
        reserve_output_tokens: int = 1024,
        chars_per_token: int = 3,
    ) -> List[Dict]:
        """Trim oldest history messages first after reserving system, prompt, and output tokens."""
        if not history:
            return []
        limit = int(context_limit) if context_limit is not None else cls.get_model_context_limit(model_name)
        cpt = max(1, int(chars_per_token))
        input_budget_tokens = max(0, limit - max(0, int(reserve_output_tokens)))
        char_budget = max(0, input_budget_tokens * cpt)
        used = len(system_prompt or "") + len(prompt_text or "")
        if used >= char_budget:
            return []

        kept_rev: List[Dict] = []
        for msg in reversed(history):
            cost = len(str(msg.get("content", ""))) + 16
            if used + cost > char_budget:
                break
            kept_rev.append(msg)
            used += cost
        kept_rev.reverse()
        return kept_rev

    @staticmethod
    def to_gemini_contents(history: List[Dict], prompt_text: str) -> List[Dict]:
        """Convert chat history + prompt to Gemini contents, mapping ai/assistant -> model."""
        contents = []
        for msg in history:
            role = msg.get("role", "user")
            if role in ("ai", "assistant"):
                role = "model"
            contents.append({"role": role, "parts": [{"text": str(msg.get("content", ""))}]})
        contents.append({"role": "user", "parts": [{"text": prompt_text}]})
        return contents

context_manager = ContextManager()

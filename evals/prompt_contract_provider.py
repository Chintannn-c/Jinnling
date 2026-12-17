"""Offline promptfoo custom provider that validates Code Genie prompt rendering & optionally calls local Ollama."""

import json
import os
import sys
import urllib.request
from pathlib import Path

BACKEND_DIR = Path(__file__).resolve().parent.parent / "backend"
if str(BACKEND_DIR) not in sys.path:
    sys.path.insert(0, str(BACKEND_DIR))

from app.prompts.templates import SYSTEM_INSTRUCTION, build_prompt  # noqa: E402


def call_api(prompt: str, options: dict, context: dict) -> dict:
    vars_data = context.get("vars") or {}
    rendered = build_prompt(
        prompt=vars_data.get("user_prompt", prompt),
        language=vars_data.get("language", "python"),
        difficulty=vars_data.get("difficulty", "intermediate"),
        type=vars_data.get("intent", "generate"),
        code=vars_data.get("code", ""),
        error=vars_data.get("error", ""),
    )

    if os.environ.get("PROMPTFOO_OLLAMA", "0") == "1":
        base_url = os.environ.get("OLLAMA_BASE_URL", "http://localhost:11434").rstrip("/")
        model = (options.get("config") or {}).get("model", os.environ.get("OLLAMA_MODEL", "qwen2.5-coder:7b"))
        payload = json.dumps({
            "model": model,
            "stream": False,
            "messages": [
                {"role": "system", "content": SYSTEM_INSTRUCTION},
                {"role": "user", "content": rendered},
            ],
        }).encode("utf-8")
        req = urllib.request.Request(
            f"{base_url}/api/chat",
            data=payload,
            headers={"Content-Type": "application/json"},
            method="POST",
        )
        with urllib.request.urlopen(req, timeout=120) as resp:
            body = json.loads(resp.read().decode("utf-8"))
        return {"output": (body.get("message") or {}).get("content", "")}

    # Zero-cost offline deterministic mode: return rendered prompt + system rules for contract verification
    return {
        "output": json.dumps({
            "system_instruction": SYSTEM_INSTRUCTION.strip(),
            "rendered_prompt": rendered,
        })
    }

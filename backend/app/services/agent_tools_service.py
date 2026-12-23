import os
import shlex
import subprocess
import asyncio
import logging
import re
import difflib
from typing import Dict, Any, List
from app.config import get_settings

logger = logging.getLogger(__name__)


# ============================================================
# ENVIRONMENT SCRUBBING — Keys that must NEVER leak to agents
# ============================================================
SCRUBBED_ENV_KEYS = {
    "GEMINI_API_KEY", "OPENROUTER_API_KEY", "GROQ_API_KEY",
    "GITHUB_TOKEN", "MISTRAL_API_KEY", "JWT_SECRET",
    "MONGODB_URI", "REDIS_URL", "DATABASE_URL",
    "SECRET_KEY", "AWS_SECRET_ACCESS_KEY", "AWS_ACCESS_KEY_ID",
    "STRIPE_SECRET_KEY", "SENDGRID_API_KEY", "TWILIO_AUTH_TOKEN",
    "RAILWAY_TOKEN", "DOCKER_PASSWORD",
}

# ============================================================
# COMMAND BLOCKLIST — Patterns always denied (case-insensitive)
# Includes shell obfuscation countermeasures
# ============================================================
BLOCKED_COMMAND_PATTERNS = [
    # Destructive filesystem ops
    r"rm\s+(-\w+\s+)*-r",          # rm -rf, rm -r, rm --recursive
    r"rmdir\s+/s",                  # Windows rmdir /s
    r"del\s+/[sfq]",               # Windows del /s /f /q
    r"format\s+[a-z]:",            # format C:
    r"mkfs\b",                      # mkfs.*
    r"dd\s+if=",                    # dd if=
    # System disruption
    r"\bshutdown\b",
    r"\breboot\b",
    r"\binit\s+[06]\b",
    # Fork bombs / resource exhaustion
    r":\(\)\s*\{",                  # :(){ :|:& };:
    r"while\s+true.*fork",
    # Reverse shells / C2
    r"\bnc\s+-[elp]",              # netcat
    r"\bncat\b",
    r"reverse.?shell",
    r"bind.?shell",
    r"bash\s+-i\s+>&",             # bash -i >& /dev/tcp
    r"/dev/tcp/",
    # Credential harvesting
    r"\bprintenv\b",               # printenv
    r"\benv\b\s*$",                # bare 'env' to list all env vars
    r"\bset\b\s*$",                # bare 'set' to list all env vars (Windows)
    r"echo\s+\$\w*(KEY|SECRET|TOKEN|PASSWORD|URI|MONGO|REDIS|JWT)",
    r"echo\s+%\w*(KEY|SECRET|TOKEN|PASSWORD|URI|MONGO|REDIS|JWT)%",
    r"cat\s+.*\.(env|pem|key|crt|p12)",
    r"type\s+.*\.(env|pem|key|crt|p12)",
    # Package injection / supply chain
    r"curl\s+.*\|\s*(ba)?sh",      # curl | bash
    r"wget\s+.*\|\s*(ba)?sh",      # wget | sh
    r"pip\s+install\s+--index-url", # PyPI typosquat vector
    # Privilege escalation
    r"\bsudo\b",
    r"\bsu\s+-",
    r"\bchmod\s+[0-7]*7",          # world-writable
    r"\bchown\b",
]

COMPILED_BLOCKED = [re.compile(p, re.IGNORECASE) for p in BLOCKED_COMMAND_PATTERNS]

# File extensions that agents must never write to
PROTECTED_EXTENSIONS = {".env", ".pem", ".key", ".crt", ".p12", ".pfx", ".jks"}

# Explicit executable allowlist for agent commands (executed with no shell).
ALLOWED_COMMAND_BINARIES = {
    "python", "python3", "pytest", "node", "npm", "dart", "flutter",
    "git", "flake8", "ruff", "mypy", "black", "ls", "dir", "pwd", "echo",
}
_INLINE_CODE_FLAGS = {"-c", "-e", "--eval"}

# Directories agents cannot touch (relative to workspace root)
PROTECTED_DIRS = {".git", ".ssh", ".gnupg", "node_modules", "__pycache__", ".venv", "venv"}


class AgentToolsService:
    def __init__(self):
        self.settings = get_settings()
        # Isolate autonomous agent file writes to a dedicated sandbox directory
        # so plan execution can never overwrite Jinnling's own source code.
        env_root = os.getenv("AGENT_WORKSPACE_ROOT", "").strip()
        if env_root:
            self.workspace_root = os.path.abspath(env_root)
        else:
            self.workspace_root = os.path.abspath(
                os.path.join(os.path.dirname(__file__), "..", "..", "data", "agent_workspace")
            )
        os.makedirs(self.workspace_root, exist_ok=True)
        logger.info(f"📁 Agent Workspace Root Initialized: {self.workspace_root}")

    # ============================================================
    # PATH SECURITY
    # ============================================================

    def _get_safe_path(self, relative_path: str, base_root: str | None = None) -> str:
        """Ensures the path is relative and within the workspace root (no absolute paths, .., or symlink escapes)."""
        if not relative_path or "\x00" in relative_path:
            raise PermissionError("Access denied: invalid path.")
        raw = str(relative_path).strip().replace("\\", "/")
        # Explicitly reject absolute POSIX/Windows paths and drive letters
        if os.path.isabs(relative_path) or raw.startswith("/") or re.match(r"^[a-zA-Z]:", raw):
            logger.warning(f"🚨 [ABSOLUTE PATH] Blocked: {relative_path}")
            raise PermissionError("Access denied: absolute paths are not allowed.")
        path_parts = [p for p in raw.split("/") if p]
        if any(p == ".." for p in path_parts):
            logger.warning(f"🚨 [PATH TRAVERSAL] Blocked '..' in: {relative_path}")
            raise PermissionError("Access denied: parent directory traversal ('..') is not allowed.")

        root = os.path.realpath(os.path.abspath(base_root or self.workspace_root))
        candidate = os.path.abspath(os.path.join(root, *path_parts)) if path_parts else root
        full_path = os.path.realpath(candidate)

        try:
            inside_workspace = (
                os.path.commonpath([os.path.normcase(root), os.path.normcase(full_path)])
                == os.path.normcase(root)
            )
        except ValueError:
            inside_workspace = False

        if not inside_workspace:
            logger.warning(f"🚨 [PATH TRAVERSAL] Blocked: {relative_path}")
            raise PermissionError("Access denied: path traversal detected.")

        # Security: Block protected directories
        for part in path_parts:
            if part in PROTECTED_DIRS:
                logger.warning(f"🚨 [PROTECTED DIR] Blocked access to: {part}")
                raise PermissionError(f"Access denied: '{part}' is a protected directory.")

        return full_path

    def get_project_root(self, project_id: str) -> str:
        """Return a safe isolated subdirectory inside workspace_root for a single plan/project."""
        safe_id = re.sub(r"[^a-zA-Z0-9_\-]", "_", str(project_id or "default")).strip("._-") or "default"
        proj_root = self._get_safe_path(f"projects/{safe_id}")
        os.makedirs(proj_root, exist_ok=True)
        return proj_root

    def _check_protected_extension(self, path: str):
        """Blocks writes to sensitive file types and filenames."""
        basename = os.path.basename(path).lower()
        _, ext = os.path.splitext(path)

        # Block by extension
        if ext.lower() in PROTECTED_EXTENSIONS:
            logger.warning(f"🚨 [PROTECTED FILE] Blocked write to: {path}")
            raise PermissionError(f"Access denied: writing to '{ext}' files is prohibited.")

        # Block by exact filename (catches .env, .gitignore, etc.)
        protected_filenames = {".env", ".env.local", ".env.production", ".env.staging",
                               ".gitignore", ".npmrc", ".pypirc", "id_rsa", "id_ed25519",
                               ".htpasswd", ".htaccess", "shadow", "passwd"}
        if basename in protected_filenames:
            logger.warning(f"🚨 [PROTECTED FILE] Blocked write to protected filename: {basename}")
            raise PermissionError(f"Access denied: writing to '{basename}' is prohibited.")

    # ============================================================
    # COMMAND SECURITY
    # ============================================================

    def _sanitize_command(self, command: str) -> List[str]:
        """
        Validate an agent command strictly before direct exec (no shell):
        1. Block null bytes, newlines, shell metacharacters, and substitutions
        2. Enforce compiled blocklist patterns
        3. Tokenize via shlex.split and enforce executable allowlist
        4. Block inline eval flags (-c / -e / --eval) on interpreters
        """
        if not command or not command.strip():
            raise PermissionError("Command blocked: empty command.")

        command = command.replace("\x00", "")
        if any(tok in command for tok in ("\n", "\r", "`", "$(", "|", ";", "&", "<", ">")):
            logger.warning(f"🚨 [COMMAND METACHAR] Blocked shell metacharacter in: {command[:80]}")
            raise PermissionError("Command blocked: shell metacharacters are not permitted.")

        # Check against compiled blocklist patterns
        for i, pattern in enumerate(COMPILED_BLOCKED):
            if pattern.search(command):
                blocked_desc = BLOCKED_COMMAND_PATTERNS[i]
                logger.warning(f"🚨 [COMMAND BLOCKED] Pattern '{blocked_desc}' matched in: {command[:80]}")
                raise PermissionError("Command blocked: matches dangerous pattern.")

        try:
            argv = shlex.split(command, posix=(os.name != "nt"))
        except ValueError as exc:
            raise PermissionError(f"Command blocked: invalid quoting ({exc}).") from exc

        if not argv:
            raise PermissionError("Command blocked: empty command.")

        exe = os.path.basename(argv[0]).lower()
        if exe.endswith(".exe"):
            exe = exe[:-4]
        if exe not in ALLOWED_COMMAND_BINARIES:
            logger.warning(f"🚨 [COMMAND ALLOWLIST] Blocked executable: {exe}")
            raise PermissionError(f"Command blocked: '{exe}' is not in the allowed command list.")

        if exe in {"python", "python3", "node"} and any(a in _INLINE_CODE_FLAGS for a in argv[1:]):
            raise PermissionError("Command blocked: inline code execution flags are not permitted.")

        return argv

    def _build_scrubbed_env(self) -> Dict[str, str]:
        """
        Creates a copy of the environment with all sensitive keys removed.
        This prevents agents from accessing secrets via subprocess inheritance.
        """
        clean_env = dict(os.environ)

        # Remove explicitly listed keys
        for key in SCRUBBED_ENV_KEYS:
            clean_env.pop(key, None)

        # Also scrub any key containing these substrings
        sensitive_substrings = ["_KEY", "_SECRET", "_TOKEN", "_PASSWORD", "_URI", "MONGO", "REDIS", "JWT"]
        keys_to_remove = [
            k for k in clean_env
            if any(sub in k.upper() for sub in sensitive_substrings)
        ]
        for k in keys_to_remove:
            del clean_env[k]

        return clean_env

    # ============================================================
    # FILE OPERATIONS
    # ============================================================

    async def write_file(
        self,
        path: str,
        content: str,
        *,
        base_root: str | None = None,
        max_bytes: int | None = None,
    ) -> Dict[str, Any]:
        """Creates or updates a file safely."""
        try:
            max_limit = max_bytes if max_bytes is not None else int(getattr(self.settings, "PLAN_MAX_FILE_BYTES", 200_000))
            encoded_len = len(content.encode("utf-8"))
            if encoded_len > max_limit:
                return {
                    "status": "error",
                    "message": f"File '{path}' exceeds max size limit ({encoded_len} > {max_limit} bytes).",
                }
            full_path = self._get_safe_path(path, base_root=base_root)
            self._check_protected_extension(path)

            # 1. Capture old content & write new content off the event loop
            def _write_sync() -> tuple[str, bool]:
                existed = os.path.exists(full_path)
                prev = ""
                if existed:
                    with open(full_path, "r", encoding="utf-8", errors="ignore") as f:
                        prev = f.read()
                os.makedirs(os.path.dirname(full_path), exist_ok=True)
                with open(full_path, "w", encoding="utf-8") as f:
                    f.write(content)
                return prev, existed

            old_content, existed = await asyncio.to_thread(_write_sync)

            # 3. Generate Unified Diff
            diff = ""
            if existed:
                diff_lines = difflib.unified_diff(
                    old_content.splitlines(),
                    content.splitlines(),
                    fromfile=f"a/{path}",
                    tofile=f"b/{path}",
                    lineterm=""
                )
                diff = "\n".join(diff_lines)

            logger.info(f"💾 File written: {path} (Diff size: {len(diff)})")
            return {
                "status": "success",
                "path": path.replace("\\", "/"),
                "diff": diff,
                "is_new": not existed,
                "size": encoded_len,
            }
        except PermissionError as e:
            logger.error(f"🚨 Write blocked: {e}")
            return {"status": "error", "message": str(e)}
        except Exception as e:
            logger.error(f"❌ Write error: {e}")
            return {"status": "error", "message": str(e)}

    async def read_file(self, path: str, *, base_root: str | None = None) -> Dict[str, Any]:
        """Reads content from a workspace file."""
        try:
            full_path = self._get_safe_path(path, base_root=base_root)
            if not os.path.exists(full_path):
                return {"status": "error", "message": f"File {path} does not exist."}

            def _read_sync() -> str:
                with open(full_path, "r", encoding="utf-8", errors="ignore") as f:
                    return f.read()

            content = await asyncio.to_thread(_read_sync)
            return {"status": "success", "content": content}
        except PermissionError as e:
            return {"status": "error", "message": str(e)}
        except Exception as e:
            return {"status": "error", "message": str(e)}

    async def list_files(self, path: str = ".") -> Dict[str, Any]:
        """Lists directory contents within the workspace."""
        try:
            full_path = self._get_safe_path(path)
            if not os.path.isdir(full_path):
                return {"status": "error", "message": f"{path} is not a directory."}

            items = []
            for item in os.listdir(full_path):
                # Skip hidden files and common ignore folders
                if item.startswith('.') or item in ['node_modules', 'build', '__pycache__']:
                    continue
                items.append(item)
            return {"status": "success", "items": items}
        except PermissionError as e:
            return {"status": "error", "message": str(e)}
        except Exception as e:
            return {"status": "error", "message": str(e)}

    # ============================================================
    # COMMAND EXECUTION (Hardened)
    # ============================================================

    async def run_command(self, command: str) -> Dict[str, Any]:
        """
        Executes a terminal command in the workspace root with:
        - Pattern-based command blocklist
        - Command chaining prevention
        - Environment secret scrubbing
        - Output size capping
        - Timeout enforcement
        """
        try:
            # Phase 1: Validate & tokenize (no shell)
            argv = self._sanitize_command(command)

            # Phase 2: Build a scrubbed environment
            clean_env = self._build_scrubbed_env()

            # Redact command in logs (don't log raw user input verbatim)
            safe_log = command[:100] + ("..." if len(command) > 100 else "")
            logger.info(f"🐚 Agent command (exec, sanitized): {safe_log}")

            # Phase 3: Execute directly without a shell
            process = await asyncio.create_subprocess_exec(
                *argv,
                stdout=asyncio.subprocess.PIPE,
                stderr=asyncio.subprocess.PIPE,
                cwd=self.workspace_root,
                env=clean_env,
            )

            # Phase 4: Timeout enforcement
            try:
                stdout, stderr = await asyncio.wait_for(process.communicate(), timeout=30.0)
            except asyncio.TimeoutError:
                process.kill()
                return {"status": "error", "message": "Command timed out after 30s"}

            # Phase 5: Cap output size to prevent memory bombs
            max_output = 50000  # 50KB max
            stdout_str = stdout.decode(errors="ignore")[:max_output]
            stderr_str = stderr.decode(errors="ignore")[:max_output]

            return {
                "status": "success",
                "stdout": stdout_str,
                "stderr": stderr_str,
                "exit_code": process.returncode
            }
        except PermissionError as e:
            logger.warning(f"🚨 Command denied: {e}")
            return {"status": "error", "message": str(e)}
        except Exception as e:
            logger.error(f"❌ Command failed: {e}")
            return {"status": "error", "message": str(e)}

    # ============================================================
    # PROJECT RULES, CHECKPOINTS & PRE-WRITE DIFF APPROVAL (Phase 5)
    # ============================================================

    def load_project_rules(self, *, base_root: str | None = None, max_bytes: int = 8192) -> str:
        """Read optional `.jinnlingrules` inside the workspace root, fenced as untrusted data."""
        from app.services.tool_registry import fence_untrusted_data

        try:
            rules_path = self._get_safe_path(".jinnlingrules", base_root=base_root)
        except PermissionError:
            return ""
        if not os.path.isfile(rules_path):
            return ""
        try:
            with open(rules_path, "rb") as f:
                raw = f.read(max_bytes)
            text = raw.decode("utf-8", errors="ignore").replace("\x00", "").strip()
            if not text:
                return ""
            return fence_untrusted_data("project_rules", text)
        except Exception as exc:
            logger.warning("Failed to read .jinnlingrules: %s", exc)
            return ""

    def _checkpoint_dir(self, project_id: str, step_id: str) -> str:
        safe_step = re.sub(r"[^a-zA-Z0-9_\-]", "_", str(step_id or "step")).strip("._-") or "step"
        proj_root = self.get_project_root(project_id)
        cp_dir = os.path.join(proj_root, ".jinnling_checkpoints", safe_step)
        return cp_dir

    def save_checkpoint(self, project_id: str, step_id: str, paths: List[str]) -> Dict[str, Any]:
        """Snapshot current contents (or non-existence) of target files before a step writes them."""
        import json as _json

        proj_root = self.get_project_root(project_id)
        cp_dir = self._checkpoint_dir(project_id, step_id)
        os.makedirs(cp_dir, exist_ok=True)
        entries: List[Dict[str, Any]] = []
        for idx, rel in enumerate(paths):
            full_path = self._get_safe_path(rel, base_root=proj_root)
            existed = os.path.isfile(full_path)
            backup_name = f"{idx}.bak" if existed else None
            if existed and backup_name:
                with open(full_path, "rb") as src, open(os.path.join(cp_dir, backup_name), "wb") as dst:
                    dst.write(src.read())
            entries.append({"path": rel.replace("\\", "/"), "existed": existed, "backup": backup_name})
        manifest = {"project_id": project_id, "step_id": step_id, "files": entries}
        with open(os.path.join(cp_dir, "manifest.json"), "w", encoding="utf-8") as mf:
            _json.dump(manifest, mf)
        return manifest

    def rollback_checkpoint(self, project_id: str, step_id: str) -> Dict[str, Any]:
        """Restore files from a saved step checkpoint (or remove files newly created by that step)."""
        import json as _json
        import shutil as _shutil

        proj_root = self.get_project_root(project_id)
        cp_dir = self._checkpoint_dir(project_id, step_id)
        manifest_path = os.path.join(cp_dir, "manifest.json")
        if not os.path.isfile(manifest_path):
            raise FileNotFoundError(f"Checkpoint not found for step '{step_id}'.")
        with open(manifest_path, "r", encoding="utf-8") as mf:
            manifest = _json.load(mf)
        restored: List[str] = []
        removed: List[str] = []
        for entry in manifest.get("files", []):
            rel = entry["path"]
            full_path = self._get_safe_path(rel, base_root=proj_root)
            if entry.get("existed") and entry.get("backup"):
                bak_path = os.path.join(cp_dir, os.path.basename(entry["backup"]))
                if os.path.isfile(bak_path):
                    os.makedirs(os.path.dirname(full_path), exist_ok=True)
                    with open(bak_path, "rb") as src, open(full_path, "wb") as dst:
                        dst.write(src.read())
                    restored.append(rel)
            else:
                if os.path.isfile(full_path):
                    os.remove(full_path)
                    removed.append(rel)
        _shutil.rmtree(cp_dir, ignore_errors=True)
        return {"step_id": step_id, "restored": restored, "removed": removed}

    async def preview_write_diff(
        self,
        path: str,
        content: str,
        *,
        base_root: str | None = None,
    ) -> Dict[str, Any]:
        """Compute unified diff for a proposed write without touching disk."""
        full_path = self._get_safe_path(path, base_root=base_root)
        self._check_protected_extension(path)

        def _diff_sync() -> tuple[str, bool]:
            existed = os.path.isfile(full_path)
            prev = ""
            if existed:
                with open(full_path, "r", encoding="utf-8", errors="ignore") as f:
                    prev = f.read()
            diff_lines = difflib.unified_diff(
                prev.splitlines(),
                content.splitlines(),
                fromfile=f"a/{path}" if existed else "/dev/null",
                tofile=f"b/{path}",
                lineterm="",
            )
            return "\n".join(diff_lines), existed

        diff, existed = await asyncio.to_thread(_diff_sync)
        return {"path": path.replace("\\", "/"), "is_new": not existed, "diff": diff}

    async def write_file_with_approval(
        self,
        path: str,
        content: str,
        *,
        user_id: str,
        agent: str = "coder",
        base_root: str | None = None,
        project_id: str | None = None,
        checkpoint_step_id: str | None = None,
        require_approval: bool = True,
        timeout_s: float = 120.0,
    ) -> Dict[str, Any]:
        """Preview diff, optionally block on user approval, snapshot checkpoint, then write."""
        preview = await self.preview_write_diff(path, content, base_root=base_root)
        if require_approval:
            from app.services.approval_gates import approval_gate_manager

            req = await approval_gate_manager.request_approval(
                action="write_file",
                agent=agent,
                description=f"Apply proposed changes to {preview['path']}",
                affected_files=[preview["path"]],
                user_id=user_id,
                metadata={"diff": preview["diff"], "is_new": preview["is_new"]},
            )
            approved = await approval_gate_manager.wait_for_decision(req.request_id, timeout_s=timeout_s)
            if not approved:
                return {
                    "status": "rejected",
                    "path": preview["path"],
                    "request_id": req.request_id,
                    "message": "Write rejected or approval timed out.",
                }
        if project_id and checkpoint_step_id:
            self.save_checkpoint(project_id, checkpoint_step_id, [preview["path"]])
        return await self.write_file(path, content, base_root=base_root)


# Singleton instance
agent_tools = AgentToolsService()

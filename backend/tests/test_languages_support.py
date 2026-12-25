from app.prompts.templates import LOCAL_CODE_SYSTEM_INSTRUCTION, SYSTEM_INSTRUCTION
from app.routes.execution import _run_in_tmpdir
from app.services.file_service import get_language_from_ext

EXPECTED_EXTENSIONS = {
    "a.py": "python",
    "a.js": "javascript",
    "a.ts": "typescript",
    "a.java": "java",
    "a.c": "c",
    "a.cpp": "cpp",
    "a.cs": "csharp",
    "a.go": "go",
    "a.rs": "rust",
    "a.php": "php",
    "a.dart": "dart",
    "a.r": "r",
    "a.asm": "assembly",
    "a.kt": "kotlin",
    "a.swift": "swift",
    "a.sql": "sql",
    "a.rb": "ruby",
    "a.scala": "scala",
    "a.bash": "bash",
    "a.mat": "matlab",
    "a.m": "matlab",
}


def test_all_20_language_extensions_detected():
    assert len(set(EXPECTED_EXTENSIONS.values())) == 20
    for filename, expected in EXPECTED_EXTENSIONS.items():
        assert get_language_from_ext(filename) == expected, f"{filename} != {expected}"


def test_assembly_prompt_asks_for_target_architecture():
    for prompt in (SYSTEM_INSTRUCTION, LOCAL_CODE_SYSTEM_INSTRUCTION):
        assert "Assembly" in prompt
        assert "x86-64" in prompt and "ARM" in prompt and "RISC-V" in prompt


def test_non_runnable_languages_rejected_clearly():
    for lang in ("typescript", "java", "c", "cpp", "csharp", "go", "rust", "php", "dart", "r", "assembly", "kotlin", "swift", "sql", "ruby", "scala", "bash", "matlab"):
        res = _run_in_tmpdir("code", lang, 0.0)
        assert res.error and "Only Python and JavaScript" in res.error

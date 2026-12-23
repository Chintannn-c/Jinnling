import asyncio
import io
import json
import os
import zipfile

import pytest

from app.services.agent_tools_service import AgentToolsService
from app.services.plan_build_service import (
    PlanBuildService,
    validate_step_output,
    verify_files_syntax,
)


def test_path_safety_rejects_absolute_traversal_and_symlink(tmp_path):
    svc = AgentToolsService()
    svc.workspace_root = str(tmp_path / "ws")
    os.makedirs(svc.workspace_root, exist_ok=True)
    proj = svc.get_project_root("plan_safe")

    for bad in ["/etc/passwd", "C:\\Windows\\System32\\cmd.exe", "../escape.py", "a/../../escape.py"]:
        with pytest.raises(PermissionError):
            svc._get_safe_path(bad, base_root=proj)

    safe = svc._get_safe_path("src/app.py", base_root=proj)
    assert safe.startswith(os.path.realpath(proj))


def test_validate_step_output_blocks_bad_json_placeholders_oversize_and_test_delete():
    # Bad JSON
    res, err = validate_step_output("not json", existing_files={}, max_file_bytes=5000)
    assert res is None and "JSON" in err

    # Placeholder stub
    payload = json.dumps({
        "approach": "stub",
        "files": [{"path": "app.py", "content": "def run():\n    raise NotImplementedError\n"}],
    })
    res, err = validate_step_output(payload, existing_files={}, max_file_bytes=5000)
    assert res is None and "placeholder" in err.lower()

    # Oversize
    big = json.dumps({
        "approach": "big",
        "files": [{"path": "big.txt", "content": "x" * 200}],
    })
    res, err = validate_step_output(big, existing_files={}, max_file_bytes=50)
    assert res is None and "exceeds" in err.lower()

    # Deleting existing test file
    del_test = json.dumps({
        "approach": "remove failing test",
        "files": [],
        "delete_requests": ["tests/test_app.py"],
    })
    res, err = validate_step_output(
        del_test,
        existing_files={"tests/test_app.py": "def test_ok(): assert True\n"},
        max_file_bytes=5000,
    )
    assert res is None and "test file" in err.lower()


def test_verify_files_syntax_zero_execution():
    checks = verify_files_syntax(
        [
            {"path": "ok.py", "content": "def add(a, b):\n    return a + b\n"},
            {"path": "bad.py", "content": "def broken(:\n    pass\n"},
            {"path": "bad.json", "content": "{not valid}"},
            {"path": "bad.js", "content": "function x() { return (1 + 2; }"},
        ],
        docker_available=False,
    )
    by_path = {c["path"]: c for c in checks}
    assert by_path["ok.py"]["status"] == "passed"
    assert by_path["bad.py"]["status"] == "failed"
    assert by_path["bad.json"]["status"] == "failed"
    assert by_path["bad.js"]["status"] == "failed"
    assert by_path["*"]["type"] == "sandbox"
    assert by_path["*"]["status"] == "skipped"


def test_dag_validation_rejects_cycles_and_unknown_deps():
    svc = PlanBuildService()
    with pytest.raises(ValueError, match="cycle"):
        svc.validate_plan_dag({
            "goal": "cycle test",
            "steps": [
                {"id": "a", "title": "A", "depends_on": ["b"]},
                {"id": "b", "title": "B", "depends_on": ["a"]},
            ],
        })
    with pytest.raises(ValueError, match="unknown"):
        svc.validate_plan_dag({
            "goal": "unknown dep",
            "steps": [{"id": "a", "title": "A", "depends_on": ["ghost"]}],
        })


@pytest.mark.asyncio
async def test_e2e_successful_plan_followup_zip_and_event_replay(tmp_path, monkeypatch):
    monkeypatch.setenv("AGENT_WORKSPACE_ROOT", str(tmp_path / "ws"))
    from app.services import agent_tools_service
    monkeypatch.setattr(agent_tools_service.agent_tools, "workspace_root", str(tmp_path / "ws"))
    os.makedirs(str(tmp_path / "ws"), exist_ok=True)

    svc = PlanBuildService()
    plan = {
        "id": "plan_ok_1",
        "run_id": "run_ok_1",
        "title": "Demo Adder",
        "goal": "Build add helper",
        "success_criteria": ["add(1, 2) works"],
        "steps": [
            {"id": "s1", "title": "Create math helper", "role": "coder", "depends_on": [], "expected_files": ["math_util.py"]},
            {"id": "s2", "title": "Update math helper", "role": "coder", "depends_on": ["s1"], "expected_files": ["math_util.py"]},
        ],
    }

    async def _exec(doc, step, prev, existing):
        if step["id"] == "s1":
            return json.dumps({
                "approach": "Create add function",
                "summary": "Created math_util.py",
                "files": [{"path": "math_util.py", "content": "def add(a, b):\n    return a + b\n"}],
                "run_instructions": "python -c 'import math_util; print(math_util.add(1,2))'",
            })
        assert "math_util.py" in existing
        return json.dumps({
            "approach": "Add multiply function",
            "summary": "Added mul to math_util.py",
            "files": [{"path": "math_util.py", "content": "def add(a, b):\n    return a + b\n\ndef mul(a, b):\n    return a * b\n"}],
        })

    result = await svc.run_plan(
        user_id="u1",
        plan_id=plan["id"],
        plan_data=plan,
        step_executor=_exec,
        docker_available=False,
    )
    assert result["run_state"] == "completed"
    assert result["files"][0]["badge"] == "modified"
    assert "+def mul(a, b):" in result["files"][0]["diff"]

    # Event replay deduplication
    all_events = await svc.get_events_since(plan["id"], since_seq=0, run_id=plan["run_id"])
    names = [e["event"] for e in all_events]
    for required in ("plan_ready", "step_started", "log", "file_changed", "step_done", "run_done"):
        assert required in names
    seqs = [e["seq"] for e in all_events]
    assert seqs == sorted(seqs) and len(seqs) == len(set(seqs))

    replayed = await svc.get_events_since(plan["id"], since_seq=all_events[2]["seq"], run_id=plan["run_id"])
    assert all(e["seq"] > all_events[2]["seq"] for e in replayed)

    # ZIP export contains generated file
    zbytes = svc.build_project_zip(plan["id"])
    with zipfile.ZipFile(io.BytesIO(zbytes)) as zf:
        assert "math_util.py" in zf.namelist()


@pytest.mark.asyncio
async def test_e2e_failing_step_recovers_on_second_attempt(tmp_path, monkeypatch):
    from app.services import agent_tools_service
    monkeypatch.setattr(agent_tools_service.agent_tools, "workspace_root", str(tmp_path / "ws2"))
    os.makedirs(str(tmp_path / "ws2"), exist_ok=True)

    svc = PlanBuildService()
    plan = {
        "id": "plan_recover",
        "run_id": "run_recover",
        "goal": "Recover from syntax error",
        "steps": [{"id": "s1", "title": "Write helper", "role": "coder", "depends_on": []}],
    }
    seen_prev_counts = []

    async def _exec(doc, step, prev, existing):
        seen_prev_counts.append(len(prev))
        if len(prev) == 0:
            return json.dumps({
                "approach": "First try",
                "summary": "Broken syntax",
                "files": [{"path": "helper.py", "content": "def f(:\n    return 1\n"}],
            })
        assert "Syntax check failed" in prev[0]["error"]
        return json.dumps({
            "approach": "Fixed function signature syntax",
            "summary": "Valid helper.py",
            "files": [{"path": "helper.py", "content": "def f():\n    return 1\n"}],
        })

    result = await svc.run_plan(
        user_id="u1",
        plan_id=plan["id"],
        plan_data=plan,
        step_executor=_exec,
        docker_available=False,
    )
    assert result["run_state"] == "completed"
    assert result["retry_count"] == 1
    assert seen_prev_counts == [0, 1]
    assert len(result["steps"][0]["attempts"]) == 2
    assert result["steps"][0]["attempts"][0]["status"] == "failed"
    assert result["steps"][0]["attempts"][1]["status"] == "done"


@pytest.mark.asyncio
async def test_e2e_pauses_after_three_failed_attempts(tmp_path, monkeypatch):
    from app.services import agent_tools_service
    monkeypatch.setattr(agent_tools_service.agent_tools, "workspace_root", str(tmp_path / "ws3"))
    os.makedirs(str(tmp_path / "ws3"), exist_ok=True)

    svc = PlanBuildService()
    plan = {
        "id": "plan_pause3",
        "run_id": "run_pause3",
        "goal": "Unrecoverable step",
        "steps": [{"id": "s1", "title": "Always fails", "role": "coder", "depends_on": []}],
    }
    calls = 0

    async def _exec(doc, step, prev, existing):
        nonlocal calls
        calls += 1
        return json.dumps({
            "approach": f"Try {calls}",
            "summary": "Still broken",
            "files": [{"path": "bad.py", "content": f"def broken_{calls}(:\n    pass\n"}],
        })

    result = await svc.run_plan(
        user_id="u1",
        plan_id=plan["id"],
        plan_data=plan,
        step_executor=_exec,
        docker_available=False,
    )
    assert calls == 3
    assert result["run_state"] == "paused"
    assert result["steps"][0]["status"] == "failed"
    paused = result["paused_info"]
    assert paused["step_id"] == "s1"
    assert len(paused["tried"]) == 3
    assert "Syntax" in paused["why_failed"]
    assert paused["what_needed"]


@pytest.mark.asyncio
async def test_e2e_stop_halts_build_cleanly(tmp_path, monkeypatch):
    from app.services import agent_tools_service
    monkeypatch.setattr(agent_tools_service.agent_tools, "workspace_root", str(tmp_path / "ws4"))
    os.makedirs(str(tmp_path / "ws4"), exist_ok=True)

    svc = PlanBuildService()
    plan = {
        "id": "plan_stop",
        "run_id": "run_stop",
        "goal": "Stop mid-run",
        "steps": [
            {"id": "s1", "title": "Step 1", "role": "coder", "depends_on": []},
            {"id": "s2", "title": "Step 2", "role": "coder", "depends_on": ["s1"]},
        ],
    }

    async def _exec(doc, step, prev, existing):
        if step["id"] == "s1":
            await svc.stop_plan(plan["id"])
        return json.dumps({
            "approach": "Write file",
            "summary": "Done",
            "files": [{"path": f"{step['id']}.py", "content": "x = 1\n"}],
        })

    result = await svc.run_plan(
        user_id="u1",
        plan_id=plan["id"],
        plan_data=plan,
        step_executor=_exec,
        docker_available=False,
    )
    assert result["run_state"] == "stopped"
    assert result["steps"][1]["status"] == "pending"

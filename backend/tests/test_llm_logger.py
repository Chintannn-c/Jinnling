import json
import logging
from types import SimpleNamespace
from unittest.mock import MagicMock, patch

import pytest

from app.services import gemini_service, groq_service, llm_logger


class _ListHandler(logging.Handler):
    def __init__(self):
        super().__init__(level=logging.INFO)
        self.lines: list[str] = []

    def emit(self, record: logging.LogRecord) -> None:
        self.lines.append(self.format(record))


@pytest.fixture
def capture_llm_logs(monkeypatch):
    monkeypatch.setenv("LLM_LOG", "true")
    handler = _ListHandler()
    llm_logger.logger.addHandler(handler)
    try:
        yield handler.lines
    finally:
        llm_logger.logger.removeHandler(handler)


def test_format_reported_model_tokens_fallback_retry_and_summary(capture_llm_logs):
    with llm_logger.llm_request_scope(req_id="a1b2", stage="deep"):
        with llm_logger.llm_stage("deep/reviewer"):
            llm_logger.log_llm_call(
                provider="gemini",
                model_requested="gemini-2.5-flash",
                model_reported="gemini-2.5-flash-001",
                input_tokens=1240,
                output_tokens=356,
                total_tokens=1596,
                elapsed_s=2.4,
                status="ok",
            )
        with llm_logger.llm_stage("deep/coder"):
            llm_logger.log_llm_call(
                provider="gemini",
                model_requested="gemini-2.5-pro",
                elapsed_s=0.6,
                status="error",
                status_code=429,
                error="quota exceeded key gsk_1234567890abcdefghij",
            )
            llm_logger.log_llm_call(
                provider="gemini",
                model_requested="gemini-2.5-flash",
                model_reported="gemini-2.5-flash-001",
                fallback_from="gemini-2.5-pro",
                retry=1,
                input_tokens=100,
                output_tokens=50,
                total_tokens=150,
                elapsed_s=1.2,
                status="ok",
            )

    assert len(capture_llm_logs) == 4
    assert "req=a1b2 | deep/reviewer | provider=gemini | model=gemini-2.5-flash-001 (req=gemini-2.5-flash) | in=1240 out=356 total=1596 | 2.4s | ok" in capture_llm_logs[0]
    assert "http=429" in capture_llm_logs[1]
    assert "gsk_1234567890" not in capture_llm_logs[1]
    assert "[REDACTED]" in capture_llm_logs[1]
    assert "model=gemini-2.5-pro->gemini-2.5-flash-001 (req=gemini-2.5-flash)" in capture_llm_logs[2]
    assert "retry=1" in capture_llm_logs[2]
    assert "req=a1b2 | summary | calls=3 | in=1340 out=406 total=1746 |" in capture_llm_logs[3]

    print("\n--- SAMPLE [LLM] OUTPUT ---")
    for line in capture_llm_logs:
        print(line)


def test_na_and_estimated_tokens(capture_llm_logs):
    llm_logger.log_llm_call(
        provider="huggingface",
        model_requested="mistralai/Mistral-7B-Instruct-v0.3",
        elapsed_s=0.9,
        status="ok",
    )
    llm_logger.log_llm_call(
        provider="ollama",
        model_requested="qwen2.5-coder:7b",
        input_tokens=120,
        output_tokens=40,
        elapsed_s=1.5,
        status="ok",
        estimated=True,
    )
    assert "in=n/a out=n/a total=n/a" in capture_llm_logs[0]
    assert "in=~120 out=~40 total=~160" in capture_llm_logs[1]


def test_llm_log_env_false_suppresses_output(monkeypatch):
    monkeypatch.setenv("LLM_LOG", "false")
    handler = _ListHandler()
    llm_logger.logger.addHandler(handler)
    try:
        with llm_logger.llm_request_scope(req_id="off1", stage="chat"):
            llm_logger.log_llm_call(
                provider="gemini",
                model_requested="gemini-2.5-flash",
                input_tokens=10,
                output_tokens=20,
                total_tokens=30,
                elapsed_s=0.1,
                status="ok",
            )
        assert handler.lines == []
    finally:
        llm_logger.logger.removeHandler(handler)


@pytest.mark.asyncio
async def test_groq_stream_enables_include_usage_and_logs_reported_model(capture_llm_logs):
    captured_payload = {}

    class _FakeResponse:
        status_code = 200

        async def __aenter__(self):
            return self

        async def __aexit__(self, *args):
            return False

        async def aiter_lines(self):
            yield "data: " + json.dumps({
                "model": "qwen-3.8-27b-prod",
                "choices": [{"delta": {"content": "Hello "}}],
            })
            yield "data: " + json.dumps({
                "model": "qwen-3.8-27b-prod",
                "choices": [],
                "usage": {"prompt_tokens": 42, "completion_tokens": 11, "total_tokens": 53},
            })
            yield "data: [DONE]"

    class _FakeClient:
        def __init__(self, *args, **kwargs):
            pass

        async def __aenter__(self):
            return self

        async def __aexit__(self, *args):
            return False

        def stream(self, method, url, headers=None, json=None):
            captured_payload.update(json or {})
            return _FakeResponse()

    meta: dict = {}
    with patch.object(groq_service.httpx, "AsyncClient", _FakeClient):
        with llm_logger.llm_request_scope(req_id="grq1", stage="fallback/groq"):
            chunks = [
                c async for c in groq_service.stream_generate(
                    [{"role": "user", "content": "SECRET_PROMPT_TEXT"}],
                    model="qwen/qwen3.8-27b",
                    api_key="gsk_fake_test_key_1234567890",
                    meta_out=meta,
                )
            ]

    assert chunks == ["Hello "]
    assert captured_payload["stream_options"] == {"include_usage": True}
    assert meta["model"] == "qwen-3.8-27b-prod"
    assert meta["total_tokens"] == 53
    assert len(capture_llm_logs) == 2
    joined = "\n".join(capture_llm_logs)
    assert "provider=groq | model=qwen-3.8-27b-prod (req=qwen/qwen3.8-27b) | in=42 out=11 total=53" in joined
    assert "SECRET_PROMPT_TEXT" not in joined
    assert "gsk_fake_test_key" not in joined


@pytest.mark.asyncio
async def test_gemini_generate_logs_fallback_and_retry(capture_llm_logs):
    calls = {"n": 0}

    async def _fake_generate_content(model, contents, config):
        calls["n"] += 1
        if calls["n"] == 1:
            raise RuntimeError("429 RESOURCE_EXHAUSTED quota")
        return SimpleNamespace(
            text="ok-answer",
            model_version="gemini-2.5-flash-001",
            usage_metadata=SimpleNamespace(
                prompt_token_count=88,
                candidates_token_count=17,
                total_token_count=105,
            ),
        )

    fake_client = MagicMock()
    fake_client.aio.models.generate_content = _fake_generate_content

    with patch.object(gemini_service, "get_gemini_clients", return_value=[fake_client]):
        with llm_logger.llm_request_scope(req_id="gem1", stage="plan/generate"):
            out = await gemini_service.generate(
                [{"role": "user", "parts": [{"text": "SECRET_PLAN_PROMPT"}]}],
                model="gemini-2.5-pro",
            )

    assert out == "ok-answer"
    assert len(capture_llm_logs) == 3
    assert "status=" not in capture_llm_logs[0]
    assert "http=429" in capture_llm_logs[0]
    assert "model=gemini-2.5-pro->gemini-2.5-flash-001 (req=gemini-2.5-flash)" in capture_llm_logs[1]
    assert "retry=1" in capture_llm_logs[1]
    assert "in=88 out=17 total=105" in capture_llm_logs[1]
    assert "req=gem1 | summary | calls=2 | in=88 out=17 total=105 |" in capture_llm_logs[2]
    assert "SECRET_PLAN_PROMPT" not in "\n".join(capture_llm_logs)

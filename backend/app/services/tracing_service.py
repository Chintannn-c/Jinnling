"""Local OpenTelemetry tracing compatible with Arize Phoenix (100% free & offline)."""

import logging
from contextlib import contextmanager
from typing import Any, Dict, Iterator, Optional

from app.config import get_settings

logger = logging.getLogger(__name__)

try:
    from opentelemetry import trace
    from opentelemetry.sdk.resources import Resource
    from opentelemetry.sdk.trace import TracerProvider
    from opentelemetry.sdk.trace.export import BatchSpanProcessor
    from opentelemetry.exporter.otlp.proto.http.trace_exporter import OTLPSpanExporter
except ImportError:  # pragma: no cover - optional in minimal test envs
    trace = None
    Resource = None
    TracerProvider = None
    BatchSpanProcessor = None
    OTLPSpanExporter = None

_provider: Any = None
_initialized = False


class _NoOpSpan:
    def set_attribute(self, key: str, value: Any) -> None:
        pass

    def record_exception(self, exc: BaseException) -> None:
        pass


def init_tracing() -> bool:
    """Initialize OTLP tracing to local Arize Phoenix when PHOENIX_ENABLED=true."""
    global _provider, _initialized
    if _initialized:
        return _provider is not None

    _initialized = True
    settings = get_settings()
    if not settings.PHOENIX_ENABLED:
        logger.info("Phoenix tracing disabled (PHOENIX_ENABLED=false).")
        return False

    if not all((trace, Resource, TracerProvider, BatchSpanProcessor, OTLPSpanExporter)):
        logger.warning("OpenTelemetry SDK not installed; Phoenix tracing disabled.")
        return False

    try:
        resource = Resource.create({"service.name": "code-genie-backend", "openinference.project.name": "code-genie"})
        _provider = TracerProvider(resource=resource)
        exporter = OTLPSpanExporter(endpoint=settings.PHOENIX_COLLECTOR_ENDPOINT)
        _provider.add_span_processor(BatchSpanProcessor(exporter))
        trace.set_tracer_provider(_provider)
        logger.info("🔭 [PHOENIX] OpenTelemetry tracing active -> %s", settings.PHOENIX_COLLECTOR_ENDPOINT)
        return True
    except Exception as exc:
        logger.warning("Failed to initialize Phoenix tracing: %s", exc)
        _provider = None
        return False


def shutdown_tracing() -> None:
    """Flush and shut down the active TracerProvider."""
    global _provider, _initialized
    if _provider is not None:
        try:
            _provider.shutdown()
        except Exception as exc:
            logger.warning("Error shutting down tracing provider: %s", exc)
    _provider = None
    _initialized = False


@contextmanager
def trace_span(name: str, attributes: Optional[Dict[str, Any]] = None) -> Iterator[Any]:
    """Start an OpenTelemetry span when Phoenix tracing is enabled, else a zero-cost no-op."""
    if _provider is None or trace is None:
        yield _NoOpSpan()
        return

    tracer = trace.get_tracer("code-genie")
    with tracer.start_as_current_span(name) as span:
        if attributes:
            for k, v in attributes.items():
                if v is not None:
                    span.set_attribute(k, v)
        yield span

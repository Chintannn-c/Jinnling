import logging
import re
import sys
from datetime import datetime, timezone
from pythonjsonlogger import jsonlogger

_TOKEN_QS_RE = re.compile(r"([?&](?:token|access_token|refresh_token)=)[^&\s\"]+", re.IGNORECASE)


def redact_tokens(text: str) -> str:
    """Redact token query parameters (e.g. WebSocket ?token=...) from log strings."""
    return _TOKEN_QS_RE.sub(r"\1[REDACTED]", text)


class TokenRedactionFilter(logging.Filter):
    def filter(self, record: logging.LogRecord) -> bool:
        if isinstance(record.msg, str) and "token=" in record.msg.lower():
            record.msg = redact_tokens(record.msg)
        if record.args:
            if isinstance(record.args, tuple):
                record.args = tuple(
                    redact_tokens(a) if isinstance(a, str) and "token=" in a.lower() else a
                    for a in record.args
                )
            elif isinstance(record.args, dict):
                record.args = {
                    k: redact_tokens(v) if isinstance(v, str) and "token=" in v.lower() else v
                    for k, v in record.args.items()
                }
        return True


class CustomJsonFormatter(jsonlogger.JsonFormatter):
    def add_fields(self, log_record, record, message_dict):
        super(CustomJsonFormatter, self).add_fields(log_record, record, message_dict)
        if not log_record.get('timestamp'):
            now = datetime.now(timezone.utc).strftime('%Y-%m-%dT%H:%M:%S.%fZ')
            log_record['timestamp'] = now
        if log_record.get('level'):
            log_record['level'] = log_record['level'].upper()
        else:
            log_record['level'] = record.levelname


def setup_logging():
    redactor = TokenRedactionFilter()
    handler = logging.StreamHandler(sys.stdout)
    formatter = CustomJsonFormatter('%(timestamp)s %(level)s %(name)s %(message)s')
    handler.setFormatter(formatter)
    handler.addFilter(redactor)

    # Configure root logger
    root_logger = logging.getLogger()
    root_logger.setLevel(logging.INFO)
    root_logger.addHandler(handler)

    # Redact ?token=... on uvicorn.access request lines as well
    access_logger = logging.getLogger("uvicorn.access")
    access_logger.setLevel(logging.INFO)
    access_logger.addFilter(redactor)
    logging.getLogger("uvicorn.error").setLevel(logging.INFO)

    logging.info("🚀 Structured logging initialized.")

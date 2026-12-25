"""Jinnling Agent shared 5-hour token window (SQLite-backed) and error helpers."""

from __future__ import annotations

import math
import os
import re
import sqlite3
import threading
import time
from dataclasses import dataclass
from datetime import datetime, timezone
from typing import Any, Optional

from app.services.subscriptions import (
    get_model_display_name,
    get_model_tier,
    get_model_weight,
    get_plan_monthly_limit,
    get_plan_token_limit,
    get_user_subscription,
    is_model_allowed_for_plan,
    required_plan_for_model,
)

_DURATION_PART_RE = re.compile(r"(\d+(?:\.\d+)?)(ms|h|m|s)")


class ProviderRateLimitError(RuntimeError):
    """Raised when a provider rejects a request with 429 / quota exhaustion."""

    def __init__(
        self,
        provider: str,
        message: str,
        *,
        retry_after_seconds: Optional[float] = None,
        window: Optional[str] = None,
        status_code: int = 429,
    ) -> None:
        super().__init__(message)
        self.provider = provider
        self.retry_after_seconds = retry_after_seconds
        self.window = window
        self.status_code = status_code


class ProviderRequestError(RuntimeError):
    """Raised when a provider fails with a non-rate-limit HTTP or transport error."""

    def __init__(
        self,
        provider: str,
        message: str,
        *,
        status_code: Optional[int] = None,
    ) -> None:
        super().__init__(message)
        self.provider = provider
        self.status_code = status_code


def sanitize_error_text(text: str, *, secrets_to_mask: tuple[str, ...] = ()) -> str:
    """Strip any raw secret material and cap error text length."""
    cleaned = (text or "").strip()
    for secret in secrets_to_mask:
        if secret and len(secret) >= 6:
            cleaned = cleaned.replace(secret, f"...{secret[-4:]}")
    return re.sub(
        r"\b(AIza[0-9A-Za-z_\-]{8,}|gsk_[0-9A-Za-z_\-]{8,}|sk-or-[0-9A-Za-z_\-]{8,})\b",
        "[REDACTED]",
        cleaned,
    )[:240]


def parse_duration_seconds(raw: Any) -> Optional[float]:
    """Parse duration strings like '2m59.56s', '7.66s', '500ms', or '42'."""
    if raw is None:
        return None
    if isinstance(raw, (int, float)):
        return max(0.0, float(raw))
    s = str(raw).strip().lower()
    if not s:
        return None
    try:
        return max(0.0, float(s))
    except ValueError:
        pass
    parts = _DURATION_PART_RE.findall(s)
    if not parts:
        return None
    scales = {"ms": 0.001, "s": 1.0, "m": 60.0, "h": 3600.0}
    return max(0.0, sum(float(v) * scales[u] for v, u in parts))


def _iso_utc(ts: Optional[float]) -> Optional[str]:
    return datetime.fromtimestamp(ts, tz=timezone.utc).isoformat() if ts is not None else None


def _month_key_utc(ts: float) -> str:
    return datetime.fromtimestamp(ts, tz=timezone.utc).strftime("%Y-%m")


def _next_month_start_ts(ts: float) -> float:
    dt = datetime.fromtimestamp(ts, tz=timezone.utc)
    year = dt.year + (1 if dt.month == 12 else 0)
    month = 1 if dt.month == 12 else dt.month + 1
    return datetime(year, month, 1, tzinfo=timezone.utc).timestamp()


@dataclass
class QuotaReservation:
    user_id: str
    reserved_tokens: int
    capped_max_tokens: int
    opened_window: bool = False
    is_deep: bool = False
    month_key: str = ""
    weight: float = 1.0
    settled: bool = False


class AgentQuotaStore:
    """Atomic SQLite-backed shared token window per user (starts on first request)."""

    def __init__(self, *, db_path: Optional[str] = None) -> None:
        # ponytail: SQLite fallback for unit tests/offline dev; MongoDB atomic updates handle prod.
        self._lock = threading.Lock()
        self._is_default_db = db_path is None
        data_dir = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", "data"))
        self._db_path = db_path or os.path.join(data_dir, "genie_settings.db")
        self._init_db()

    def _active_mongo_db(self):
        if not self._is_default_db:
            return None
        from app import database
        return database._database

    def _get_conn(self) -> sqlite3.Connection:
        os.makedirs(os.path.dirname(self._db_path), exist_ok=True)
        conn = sqlite3.connect(self._db_path, timeout=10.0, isolation_level=None)
        conn.execute("PRAGMA journal_mode=WAL")
        return conn

    def _init_db(self) -> None:
        conn = self._get_conn()
        try:
            conn.execute(
                """
                CREATE TABLE IF NOT EXISTS agent_window_usage (
                    user_id TEXT PRIMARY KEY,
                    window_start_ts REAL,
                    window_reset_ts REAL,
                    tokens_used INTEGER NOT NULL DEFAULT 0,
                    updated_at TEXT NOT NULL
                )
                """
            )
            conn.execute(
                """
                CREATE TABLE IF NOT EXISTS agent_monthly_usage (
                    user_id TEXT NOT NULL,
                    month_key TEXT NOT NULL,
                    tokens_used INTEGER NOT NULL DEFAULT 0,
                    updated_at TEXT NOT NULL,
                    PRIMARY KEY (user_id, month_key)
                )
                """
            )
        finally:
            conn.close()

    @staticmethod
    def _build_snapshot(
        start_ts: Optional[float],
        reset_ts: Optional[float],
        tokens_used: int,
        tok_limit: int,
        window_hours: float,
        deep_min_tokens: int,
        now_ts: float,
        *,
        monthly_used: int = 0,
        monthly_limit: Optional[int] = None,
    ) -> dict[str, Any]:
        tok_lim = max(0, int(tok_limit))
        tok_u = max(0, int(tokens_used))
        rem_5h = max(0, tok_lim - tok_u)
        m_used = max(0, int(monthly_used))
        m_lim = max(0, int(monthly_limit)) if monthly_limit is not None else None
        rem_m = max(0, m_lim - m_used) if m_lim is not None else None
        remaining = min(rem_5h, rem_m) if rem_m is not None else rem_5h
        ratio = min(1.0, tok_u / tok_lim) if tok_lim > 0 else 1.0
        monthly_limit_reached = m_lim is not None and m_used >= m_lim
        limit_reached = (tok_u >= tok_lim) or monthly_limit_reached
        eff_reset_ts = _next_month_start_ts(now_ts) if monthly_limit_reached else reset_ts
        return {
            "tokens_used": tok_u,
            "tokens_limit": tok_lim,
            "tokens_remaining": remaining,
            "tokens_ratio": round(ratio, 4),
            "tokens_percent": min(100, int(round(ratio * 100))),
            "monthly_tokens_used": m_used,
            "monthly_tokens_limit": m_lim,
            "monthly_limit_reached": monthly_limit_reached,
            "limit_reached": limit_reached,
            "window_hours": float(window_hours),
            "window_started_at": _iso_utc(start_ts),
            "reset_at": _iso_utc(eff_reset_ts),
            "retry_after_seconds": max(1, int(round(eff_reset_ts - now_ts))) if eff_reset_ts is not None else None,
            "deep_available": (not limit_reached) and (remaining >= max(1, int(deep_min_tokens))),
            "deep_min_tokens": int(deep_min_tokens),
        }

    def get_snapshot(
        self,
        user_id: str,
        *,
        tok_limit: int,
        window_hours: float = 5.0,
        deep_min_tokens: int = 8_000,
        monthly_limit: Optional[int] = None,
        now_ts: Optional[float] = None,
    ) -> dict[str, Any]:
        ts = now_ts if now_ts is not None else time.time()
        m_key = _month_key_utc(ts)
        with self._lock:
            conn = self._get_conn()
            try:
                row = conn.execute(
                    "SELECT window_start_ts, window_reset_ts, tokens_used FROM agent_window_usage WHERE user_id = ?",
                    (user_id,),
                ).fetchone()
                if row and row[1] is not None and float(row[1]) > ts:
                    start_ts, reset_ts, tok_u = float(row[0]), float(row[1]), int(row[2])
                else:
                    start_ts, reset_ts, tok_u = None, None, 0
                m_row = conn.execute(
                    "SELECT tokens_used FROM agent_monthly_usage WHERE user_id = ? AND month_key = ?",
                    (user_id, m_key),
                ).fetchone()
                m_used = int(m_row[0]) if m_row else 0
            finally:
                conn.close()
        return self._build_snapshot(
            start_ts,
            reset_ts,
            tok_u,
            tok_limit,
            window_hours,
            deep_min_tokens,
            ts,
            monthly_used=m_used,
            monthly_limit=monthly_limit,
        )

    def reserve(
        self,
        user_id: str,
        *,
        estimated_input_tokens: int,
        requested_max_tokens: Optional[int],
        tok_limit: int,
        window_hours: float = 5.0,
        deep_min_tokens: int = 8_000,
        is_deep: bool = False,
        num_deep_calls: int = 3,
        monthly_limit: Optional[int] = None,
        weight: float = 1.0,
        now_ts: Optional[float] = None,
    ) -> tuple[Optional[QuotaReservation], dict[str, Any], Optional[str]]:
        """Atomically reserve weighted tokens before model calls; starts window on first request."""
        ts = now_ts if now_ts is not None else time.time()
        m_key = _month_key_utc(ts)
        tok_lim = max(0, int(tok_limit))
        m_lim = max(0, int(monthly_limit)) if monthly_limit is not None else None
        w = max(1.0, float(weight or 1.0))
        est_in = max(1, int(estimated_input_tokens))
        want_out = max(1, int(requested_max_tokens or 1024))
        win_sec = max(60.0, float(window_hours) * 3600.0)

        def _snap(st_ts, rst_ts, t_u, m_u):
            return self._build_snapshot(
                st_ts, rst_ts, t_u, tok_lim, window_hours, deep_min_tokens, ts,
                monthly_used=m_u, monthly_limit=m_lim,
            )

        with self._lock:
            conn = self._get_conn()
            try:
                conn.execute("BEGIN IMMEDIATE")
                row = conn.execute(
                    "SELECT window_start_ts, window_reset_ts, tokens_used FROM agent_window_usage WHERE user_id = ?",
                    (user_id,),
                ).fetchone()
                if row and row[1] is not None and float(row[1]) > ts:
                    start_ts, reset_ts, tok_u = float(row[0]), float(row[1]), int(row[2])
                    opened = False
                else:
                    start_ts, reset_ts, tok_u = ts, ts + win_sec, 0
                    opened = True

                m_row = conn.execute(
                    "SELECT tokens_used FROM agent_monthly_usage WHERE user_id = ? AND month_key = ?",
                    (user_id, m_key),
                ).fetchone()
                m_used = int(m_row[0]) if m_row else 0

                if m_lim is not None and m_used >= m_lim:
                    conn.execute("ROLLBACK")
                    return None, _snap(None if opened else start_ts, None if opened else reset_ts, tok_u, m_used), "monthly_limit_reached"

                rem_5h = max(0, tok_lim - tok_u)
                remaining = min(rem_5h, max(0, m_lim - m_used)) if m_lim is not None else rem_5h
                raw_remaining = int(remaining // w)
                if remaining <= 0 or raw_remaining <= 0:
                    conn.execute("ROLLBACK")
                    reason = "monthly_limit_reached" if (m_lim is not None and rem_5h > 0 and (m_lim - m_used) < w) else "limit_reached"
                    return None, _snap(None if opened else start_ts, None if opened else reset_ts, tok_u, m_used), reason

                if is_deep and remaining < max(1, int(deep_min_tokens)):
                    conn.execute("ROLLBACK")
                    return None, _snap(None if opened else start_ts, None if opened else reset_ts, tok_u, m_used), "deep_insufficient_tokens"

                if is_deep:
                    total_calls = max(2, int(num_deep_calls) + 1)
                    per_call = max(1, raw_remaining // total_calls)
                    in_budget = min(est_in, max(0, per_call - 1))
                    cap_out = min(want_out, max(1, per_call - in_budget))
                    reserve_tok = min(remaining, int(math.ceil((in_budget + cap_out) * total_calls * w)))
                else:
                    in_budget = min(est_in, max(0, raw_remaining - 1))
                    cap_out = min(want_out, max(1, raw_remaining - in_budget))
                    reserve_tok = min(remaining, int(math.ceil((in_budget + cap_out) * w)))

                new_tok = tok_u + reserve_tok
                new_m_used = m_used + reserve_tok
                iso_ts = _iso_utc(ts)
                conn.execute(
                    """
                    INSERT INTO agent_window_usage (user_id, window_start_ts, window_reset_ts, tokens_used, updated_at)
                    VALUES (?, ?, ?, ?, ?)
                    ON CONFLICT(user_id) DO UPDATE SET
                        window_start_ts = excluded.window_start_ts,
                        window_reset_ts = excluded.window_reset_ts,
                        tokens_used = excluded.tokens_used,
                        updated_at = excluded.updated_at
                    """,
                    (user_id, start_ts, reset_ts, new_tok, iso_ts),
                )
                conn.execute(
                    """
                    INSERT INTO agent_monthly_usage (user_id, month_key, tokens_used, updated_at)
                    VALUES (?, ?, ?, ?)
                    ON CONFLICT(user_id, month_key) DO UPDATE SET
                        tokens_used = excluded.tokens_used,
                        updated_at = excluded.updated_at
                    """,
                    (user_id, m_key, new_m_used, iso_ts),
                )
                conn.execute("COMMIT")
                res = QuotaReservation(
                    user_id=user_id,
                    reserved_tokens=reserve_tok,
                    capped_max_tokens=cap_out,
                    opened_window=opened,
                    is_deep=is_deep,
                    month_key=m_key,
                    weight=w,
                )
                return res, _snap(start_ts, reset_ts, new_tok, new_m_used), None
            except Exception:
                try:
                    conn.execute("ROLLBACK")
                except Exception:
                    pass
                raise
            finally:
                conn.close()

    def settle(
        self,
        reservation: Optional[QuotaReservation],
        *,
        actual_tokens: Optional[int],
        used_model: bool,
        tok_limit: int,
        window_hours: float = 5.0,
        deep_min_tokens: int = 8_000,
        monthly_limit: Optional[int] = None,
        now_ts: Optional[float] = None,
    ) -> Optional[dict[str, Any]]:
        """Replace reserved tokens with actual usage, or release if none were used."""
        if reservation is None or reservation.settled:
            return None
        reservation.settled = True
        ts = now_ts if now_ts is not None else time.time()
        m_key = reservation.month_key or _month_key_utc(ts)
        release = (not used_model) or (actual_tokens is None) or (int(actual_tokens) <= 0)
        delta = -reservation.reserved_tokens if release else (int(actual_tokens) - reservation.reserved_tokens)

        with self._lock:
            conn = self._get_conn()
            try:
                conn.execute("BEGIN IMMEDIATE")
                row = conn.execute(
                    "SELECT window_start_ts, window_reset_ts, tokens_used FROM agent_window_usage WHERE user_id = ?",
                    (reservation.user_id,),
                ).fetchone()
                m_row = conn.execute(
                    "SELECT tokens_used FROM agent_monthly_usage WHERE user_id = ? AND month_key = ?",
                    (reservation.user_id, m_key),
                ).fetchone()
                m_used = max(0, (int(m_row[0]) if m_row else 0) + delta)
                iso_ts = _iso_utc(ts)
                conn.execute(
                    """
                    INSERT INTO agent_monthly_usage (user_id, month_key, tokens_used, updated_at)
                    VALUES (?, ?, ?, ?)
                    ON CONFLICT(user_id, month_key) DO UPDATE SET
                        tokens_used = excluded.tokens_used,
                        updated_at = excluded.updated_at
                    """,
                    (reservation.user_id, m_key, m_used, iso_ts),
                )
                if not row or row[1] is None or float(row[1]) <= ts:
                    # Window already expired (or missing); never mutate an expired window row.
                    conn.execute("COMMIT")
                    return self._build_snapshot(
                        None,
                        None,
                        0,
                        tok_limit,
                        window_hours,
                        deep_min_tokens,
                        ts,
                        monthly_used=m_used,
                        monthly_limit=monthly_limit,
                    )
                start_ts, reset_ts = row[0], row[1]
                new_tok = max(0, int(row[2]) + delta)
                if release and new_tok == 0 and reservation.opened_window:
                    start_ts, reset_ts = None, None
                conn.execute(
                    """
                    UPDATE agent_window_usage
                    SET window_start_ts = ?, window_reset_ts = ?, tokens_used = ?, updated_at = ?
                    WHERE user_id = ?
                    """,
                    (start_ts, reset_ts, new_tok, iso_ts, reservation.user_id),
                )
                conn.execute("COMMIT")
                return self._build_snapshot(
                    float(start_ts) if start_ts is not None else None,
                    float(reset_ts) if reset_ts is not None else None,
                    new_tok,
                    tok_limit,
                    window_hours,
                    deep_min_tokens,
                    ts,
                    monthly_used=m_used,
                    monthly_limit=monthly_limit,
                )
            except Exception:
                try:
                    conn.execute("ROLLBACK")
                except Exception:
                    pass
                raise
            finally:
                conn.close()

    def delete_user_data(self, user_id: str) -> None:
        """Delete quota usage rows for a permanently deleted account."""
        with self._lock:
            conn = self._get_conn()
            try:
                conn.execute("DELETE FROM agent_window_usage WHERE user_id = ?", (user_id,))
                conn.execute("DELETE FROM agent_monthly_usage WHERE user_id = ?", (user_id,))
                conn.commit()
            finally:
                conn.close()

    async def aget_snapshot(
        self,
        user_id: str,
        *,
        tok_limit: int,
        window_hours: float = 5.0,
        deep_min_tokens: int = 8_000,
        monthly_limit: Optional[int] = None,
        now_ts: Optional[float] = None,
    ) -> dict[str, Any]:
        mdb = self._active_mongo_db()
        if mdb is None:
            import asyncio
            return await asyncio.to_thread(
                self.get_snapshot,
                user_id,
                tok_limit=tok_limit,
                window_hours=window_hours,
                deep_min_tokens=deep_min_tokens,
                monthly_limit=monthly_limit,
                now_ts=now_ts,
            )
        ts = now_ts if now_ts is not None else time.time()
        m_key = _month_key_utc(ts)
        row = await mdb.agent_window_usage.find_one({"_id": user_id})
        if row and row.get("window_reset_ts") is not None and float(row["window_reset_ts"]) > ts:
            start_ts, reset_ts, tok_u = float(row["window_start_ts"]), float(row["window_reset_ts"]), int(row.get("tokens_used", 0))
        else:
            start_ts, reset_ts, tok_u = None, None, 0
        m_row = await mdb.agent_monthly_usage.find_one({"user_id": user_id, "month_key": m_key})
        m_used = int(m_row.get("tokens_used", 0)) if m_row else 0
        return self._build_snapshot(
            start_ts, reset_ts, tok_u, tok_limit, window_hours, deep_min_tokens, ts,
            monthly_used=m_used, monthly_limit=monthly_limit,
        )

    async def areserve(
        self,
        user_id: str,
        *,
        estimated_input_tokens: int,
        requested_max_tokens: Optional[int],
        tok_limit: int,
        window_hours: float = 5.0,
        deep_min_tokens: int = 8_000,
        is_deep: bool = False,
        num_deep_calls: int = 3,
        monthly_limit: Optional[int] = None,
        weight: float = 1.0,
        now_ts: Optional[float] = None,
    ) -> tuple[Optional[QuotaReservation], dict[str, Any], Optional[str]]:
        mdb = self._active_mongo_db()
        if mdb is None:
            import asyncio
            return await asyncio.to_thread(
                self.reserve,
                user_id,
                estimated_input_tokens=estimated_input_tokens,
                requested_max_tokens=requested_max_tokens,
                tok_limit=tok_limit,
                window_hours=window_hours,
                deep_min_tokens=deep_min_tokens,
                is_deep=is_deep,
                num_deep_calls=num_deep_calls,
                monthly_limit=monthly_limit,
                weight=weight,
                now_ts=now_ts,
            )
        from pymongo import ReturnDocument

        ts = now_ts if now_ts is not None else time.time()
        m_key = _month_key_utc(ts)
        tok_lim = max(0, int(tok_limit))
        m_lim = max(0, int(monthly_limit)) if monthly_limit is not None else None
        w = max(1.0, float(weight or 1.0))
        est_in = max(1, int(estimated_input_tokens))
        want_out = max(1, int(requested_max_tokens or 1024))
        win_sec = max(60.0, float(window_hours) * 3600.0)
        iso_ts = _iso_utc(ts)

        def _snap(st_ts, rst_ts, t_u, m_u):
            return self._build_snapshot(
                st_ts, rst_ts, t_u, tok_lim, window_hours, deep_min_tokens, ts,
                monthly_used=m_u, monthly_limit=m_lim,
            )

        # Reset an expired window atomically before computing the reservation.
        await mdb.agent_window_usage.update_one(
            {"_id": user_id, "window_reset_ts": {"$lte": ts}},
            {"$set": {"window_start_ts": None, "window_reset_ts": None, "tokens_used": 0, "updated_at": iso_ts}},
        )
        row = await mdb.agent_window_usage.find_one({"_id": user_id})
        if row and row.get("window_reset_ts") is not None and float(row["window_reset_ts"]) > ts:
            start_ts, reset_ts, tok_u = float(row["window_start_ts"]), float(row["window_reset_ts"]), int(row.get("tokens_used", 0))
            opened = False
        else:
            start_ts, reset_ts, tok_u = ts, ts + win_sec, 0
            opened = True
        m_row = await mdb.agent_monthly_usage.find_one({"user_id": user_id, "month_key": m_key})
        m_used = int(m_row.get("tokens_used", 0)) if m_row else 0

        if m_lim is not None and m_used >= m_lim:
            return None, _snap(None if opened else start_ts, None if opened else reset_ts, tok_u, m_used), "monthly_limit_reached"
        rem_5h = max(0, tok_lim - tok_u)
        remaining = min(rem_5h, max(0, m_lim - m_used)) if m_lim is not None else rem_5h
        raw_remaining = int(remaining // w)
        if remaining <= 0 or raw_remaining <= 0:
            reason = "monthly_limit_reached" if (m_lim is not None and rem_5h > 0 and (m_lim - m_used) < w) else "limit_reached"
            return None, _snap(None if opened else start_ts, None if opened else reset_ts, tok_u, m_used), reason
        if is_deep and remaining < max(1, int(deep_min_tokens)):
            return None, _snap(None if opened else start_ts, None if opened else reset_ts, tok_u, m_used), "deep_insufficient_tokens"

        if is_deep:
            total_calls = max(2, int(num_deep_calls) + 1)
            per_call = max(1, raw_remaining // total_calls)
            in_budget = min(est_in, max(0, per_call - 1))
            cap_out = min(want_out, max(1, per_call - in_budget))
            reserve_tok = min(remaining, int(math.ceil((in_budget + cap_out) * total_calls * w)))
        else:
            in_budget = min(est_in, max(0, raw_remaining - 1))
            cap_out = min(want_out, max(1, raw_remaining - in_budget))
            reserve_tok = min(remaining, int(math.ceil((in_budget + cap_out) * w)))

        # Atomic $inc reservation in MongoDB with limit re-check.
        win_doc = await mdb.agent_window_usage.find_one_and_update(
            {"_id": user_id},
            {
                "$inc": {"tokens_used": reserve_tok},
                "$set": {"updated_at": iso_ts},
                "$setOnInsert": {"window_start_ts": start_ts, "window_reset_ts": reset_ts},
            },
            upsert=True,
            return_document=ReturnDocument.AFTER,
        )
        if win_doc.get("window_reset_ts") is None:
            win_doc = await mdb.agent_window_usage.find_one_and_update(
                {"_id": user_id},
                {"$set": {"window_start_ts": start_ts, "window_reset_ts": reset_ts}},
                return_document=ReturnDocument.AFTER,
            )
        new_tok = int(win_doc.get("tokens_used", reserve_tok))
        if new_tok > tok_lim:
            await mdb.agent_window_usage.update_one({"_id": user_id}, {"$inc": {"tokens_used": -reserve_tok}})
            return None, _snap(start_ts, reset_ts, max(0, new_tok - reserve_tok), m_used), "limit_reached"

        m_doc = await mdb.agent_monthly_usage.find_one_and_update(
            {"user_id": user_id, "month_key": m_key},
            {"$inc": {"tokens_used": reserve_tok}, "$set": {"updated_at": iso_ts}},
            upsert=True,
            return_document=ReturnDocument.AFTER,
        )
        new_m_used = int(m_doc.get("tokens_used", reserve_tok))
        if m_lim is not None and new_m_used > m_lim:
            await mdb.agent_monthly_usage.update_one(
                {"user_id": user_id, "month_key": m_key},
                {"$inc": {"tokens_used": -reserve_tok}},
            )
            await mdb.agent_window_usage.update_one({"_id": user_id}, {"$inc": {"tokens_used": -reserve_tok}})
            return None, _snap(start_ts, reset_ts, max(0, new_tok - reserve_tok), max(0, new_m_used - reserve_tok)), "monthly_limit_reached"

        res = QuotaReservation(
            user_id=user_id,
            reserved_tokens=reserve_tok,
            capped_max_tokens=cap_out,
            opened_window=opened,
            is_deep=is_deep,
            month_key=m_key,
            weight=w,
        )
        return res, _snap(win_doc.get("window_start_ts") or start_ts, win_doc.get("window_reset_ts") or reset_ts, new_tok, new_m_used), None

    async def asettle(
        self,
        reservation: Optional[QuotaReservation],
        *,
        actual_tokens: Optional[int],
        used_model: bool,
        tok_limit: int,
        window_hours: float = 5.0,
        deep_min_tokens: int = 8_000,
        monthly_limit: Optional[int] = None,
        now_ts: Optional[float] = None,
    ) -> Optional[dict[str, Any]]:
        if reservation is None or reservation.settled:
            return None
        mdb = self._active_mongo_db()
        if mdb is None:
            import asyncio
            return await asyncio.to_thread(
                self.settle,
                reservation,
                actual_tokens=actual_tokens,
                used_model=used_model,
                tok_limit=tok_limit,
                window_hours=window_hours,
                deep_min_tokens=deep_min_tokens,
                monthly_limit=monthly_limit,
                now_ts=now_ts,
            )
        from pymongo import ReturnDocument

        reservation.settled = True
        ts = now_ts if now_ts is not None else time.time()
        m_key = reservation.month_key or _month_key_utc(ts)
        release = (not used_model) or (actual_tokens is None) or (int(actual_tokens) <= 0)
        delta = -reservation.reserved_tokens if release else (int(actual_tokens) - reservation.reserved_tokens)
        iso_ts = _iso_utc(ts)

        m_doc = await mdb.agent_monthly_usage.find_one_and_update(
            {"user_id": reservation.user_id, "month_key": m_key},
            {"$inc": {"tokens_used": delta}, "$set": {"updated_at": iso_ts}},
            upsert=True,
            return_document=ReturnDocument.AFTER,
        )
        m_used = max(0, int((m_doc or {}).get("tokens_used", 0)))
        row = await mdb.agent_window_usage.find_one({"_id": reservation.user_id})
        if not row or row.get("window_reset_ts") is None or float(row["window_reset_ts"]) <= ts:
            return self._build_snapshot(
                None, None, 0, tok_limit, window_hours, deep_min_tokens, ts,
                monthly_used=m_used, monthly_limit=monthly_limit,
            )
        win_doc = await mdb.agent_window_usage.find_one_and_update(
            {"_id": reservation.user_id},
            {"$inc": {"tokens_used": delta}, "$set": {"updated_at": iso_ts}},
            return_document=ReturnDocument.AFTER,
        )
        new_tok = max(0, int((win_doc or {}).get("tokens_used", 0)))
        start_ts = win_doc.get("window_start_ts")
        reset_ts = win_doc.get("window_reset_ts")
        if release and new_tok == 0 and reservation.opened_window:
            await mdb.agent_window_usage.update_one(
                {"_id": reservation.user_id},
                {"$set": {"window_start_ts": None, "window_reset_ts": None, "tokens_used": 0}},
            )
            start_ts, reset_ts = None, None
        return self._build_snapshot(
            float(start_ts) if start_ts is not None else None,
            float(reset_ts) if reset_ts is not None else None,
            new_tok, tok_limit, window_hours, deep_min_tokens, ts,
            monthly_used=m_used, monthly_limit=monthly_limit,
        )

    async def adelete_user_data(self, user_id: str) -> None:
        mdb = self._active_mongo_db()
        if mdb is not None:
            await mdb.agent_window_usage.delete_one({"_id": user_id})
            await mdb.agent_monthly_usage.delete_many({"user_id": user_id})
        import asyncio
        await asyncio.to_thread(self.delete_user_data, user_id)


_unavailable_models: dict[str, str] = {}


def mark_model_unavailable(model_id: str, reason: str = "HTTP 404 Not Found") -> None:
    """Mark a model unavailable (e.g. HTTP 404) so future calls skip retrying it."""
    if model_id:
        # ponytail: in-memory process registry; share via Redis if multi-instance.
        _unavailable_models[model_id] = reason


def is_model_unavailable(model_id: str) -> bool:
    return model_id in _unavailable_models


def clear_unavailable_models() -> None:
    _unavailable_models.clear()


def get_unlocked_model_options(
    settings: Any,
    *,
    plan: Optional[str] = None,
    paid: bool = False,
    include_frontier: bool = True,
) -> list[dict[str, Any]]:
    """Return usable (available & unlocked) model descriptors for a plan."""
    effective_plan = plan if plan is not None else ("pro" if paid else "free")
    return [
        m for m in _build_model_options(settings, plan=effective_plan)
        if m["available"]
        and not m["locked"]
        and (include_frontier or m["tier"] != "frontier")
    ]


def _has_provider_key(settings: Any, provider: str, model: str) -> bool:
    if provider == "local":
        if not getattr(settings, "LOCAL_LLM_ENABLED", False):
            return False
        from app.services.local_inference_provider import local_inference_provider
        return local_inference_provider.is_cached_available()
    if provider == "gemini":
        return bool(getattr(settings, "gemini_keys", None))
    if provider == "groq":
        if model == getattr(settings, "GROQ_MODEL_2", ""):
            return bool((getattr(settings, "GROQ_API_KEY_2", "") or "").strip())
        return bool((getattr(settings, "GROQ_API_KEY", "") or "").strip())
    if provider == "openrouter":
        or_k1 = bool(
            (
                getattr(settings, "openrouter_key_1", "")
                or getattr(settings, "OPENROUTER_API_KEY_1", "")
                or getattr(settings, "OPENROUTER_API_KEY", "")
                or ""
            ).strip()
        )
        or_k2 = bool((getattr(settings, "OPENROUTER_API_KEY_2", "") or "").strip())
        if model == getattr(settings, "OPENROUTER_MODEL_2", ""):
            return or_k2
        return or_k1 or or_k2
    return False


def _build_model_options(settings: Any, *, plan: str = "free") -> list[dict[str, Any]]:
    tiers = getattr(settings, "MODEL_TIERS", None) or {}
    providers = getattr(settings, "MODEL_PROVIDERS", None) or {}
    out: list[dict[str, Any]] = []
    for model, tier in tiers.items():
        if not model:
            continue
        provider = providers.get(model, "openrouter")
        has_key = _has_provider_key(settings, provider, model)
        allowed = is_model_allowed_for_plan(model, plan, settings)
        out.append({
            "id": model,
            "provider": provider,
            "model": model,
            "display_name": get_model_display_name(model, settings),
            "tier": str(tier or get_model_tier(model, settings)),
            "weight": get_model_weight(model, settings),
            "required_plan": required_plan_for_model(model, settings),
            "available": has_key and not is_model_unavailable(model),
            "locked": not allowed,
        })
    return out


def build_agent_status(
    user_id: str,
    settings: Any,
    *,
    window_snapshot: Optional[dict[str, Any]] = None,
    quota_store: Optional[AgentQuotaStore] = None,
    now_ts: Optional[float] = None,
    is_paid: bool = False,
    plan: Optional[str] = None,
    subscription: Optional[dict[str, Any]] = None,
) -> dict[str, Any]:
    """Single shared builder for Jinnling Agent status (never exposes API keys)."""
    ts = now_ts if now_ts is not None else time.time()
    effective_plan = (
        plan
        if plan is not None
        else (subscription.get("plan") if isinstance(subscription, dict) else ("pro" if is_paid else "free"))
    ) or "free"
    tok_limit = get_plan_token_limit(effective_plan, settings)
    monthly_limit = get_plan_monthly_limit(effective_plan, settings)
    store = quota_store or agent_quota_store
    window = window_snapshot or store.get_snapshot(
        user_id,
        tok_limit=tok_limit,
        window_hours=settings.AGENT_WINDOW_HOURS,
        deep_min_tokens=settings.AGENT_DEEP_MIN_TOKENS,
        monthly_limit=monthly_limit,
        now_ts=ts,
    )
    # Return only models included in the user's current plan (hide locked ones from the picker).
    model_options = [
        m for m in _build_model_options(settings, plan=effective_plan)
        if not m["locked"]
    ]
    return {
        "name": "Jinnling Agent",
        "plan": effective_plan,
        "subscription": subscription,
        "status": "limit_reached" if window["limit_reached"] else "available",
        "status_label": "Limit reached" if window["limit_reached"] else "Available",
        "next_refresh_at": window["reset_at"],
        "server_time": _iso_utc(ts),
        "models": [m["model"] for m in model_options],
        "model_options": model_options,
        "deep_available": bool(window["deep_available"]),
        "window_limit": window,
    }


agent_quota_store = AgentQuotaStore()


async def reserve_quota_or_429(
    user_id: str,
    prompt_text: str,
    requested_max_tokens: Optional[int],
    *,
    is_deep: bool = False,
    plan: Optional[str] = None,
    model_name: Optional[str] = None,
    settings: Any = None,
    quota_store: Optional[AgentQuotaStore] = None,
):
    """Atomically reserve weighted tokens for any LLM endpoint or return HTTP 429 JSONResponse."""
    from fastapi.responses import JSONResponse
    from app.config import get_settings

    s = settings or get_settings()
    store = quota_store or agent_quota_store
    sub = None
    if plan is None:
        sub = await get_user_subscription(user_id, settings=s)
        plan = sub["plan"]
    tok_limit = get_plan_token_limit(plan, s)
    monthly_limit = get_plan_monthly_limit(plan, s)
    weight = get_model_weight(model_name, s) if (model_name and not is_deep) else 1.0
    est_in = max(1, len(prompt_text or "") // 4)
    configured_count = sum(
        1 for ok in (bool(getattr(s, "gemini_keys", None)), bool(getattr(s, "groq_keys", None)), bool(getattr(s, "openrouter_keys", None)))
        if ok
    ) or 1
    reservation, window_snap, reason = await store.areserve(
        user_id,
        estimated_input_tokens=est_in,
        requested_max_tokens=requested_max_tokens,
        tok_limit=tok_limit,
        window_hours=s.AGENT_WINDOW_HOURS,
        deep_min_tokens=s.AGENT_DEEP_MIN_TOKENS,
        is_deep=is_deep,
        num_deep_calls=configured_count,
        monthly_limit=monthly_limit,
        weight=weight,
    )
    if reservation is None:
        status_snap = build_agent_status(
            user_id,
            s,
            window_snapshot=window_snap,
            quota_store=store,
            plan=plan,
            subscription=sub,
        )
        is_limit = reason in ("limit_reached", "monthly_limit_reached")
        retry_s = int(window_snap["retry_after_seconds"] or 1)
        detail = (
            "Monthly limit reached"
            if reason == "monthly_limit_reached"
            else "Limit reached"
            if is_limit
            else "Not enough tokens remaining for Deep mode. Pick a single model."
        )
        return None, JSONResponse(
            status_code=429,
            headers={"Retry-After": str(retry_s)},
            content={
                "error": detail,
                "detail": detail,
                "limit_reached": is_limit,
                "deep_unavailable": not is_limit,
                "next_refresh_at": window_snap["reset_at"],
                "retry_after_seconds": retry_s,
                "agent_status": status_snap,
            },
        )
    return reservation, None


async def settle_quota(
    reservation: Optional[QuotaReservation],
    *,
    prompt_text: str,
    output_text: str,
    is_deep: bool = False,
    plan: Optional[str] = None,
    model_name: Optional[str] = None,
    settings: Any = None,
    quota_store: Optional[AgentQuotaStore] = None,
) -> None:
    """Settle a non-streaming quota reservation (applying model weight & Deep multiplier)."""
    if reservation is None or reservation.settled:
        return
    from app.config import get_settings

    s = settings or get_settings()
    store = quota_store or agent_quota_store
    if plan is None:
        sub = await get_user_subscription(reservation.user_id, settings=s)
        plan = sub["plan"]
    tok_limit = get_plan_token_limit(plan, s)
    monthly_limit = get_plan_monthly_limit(plan, s)
    if output_text:
        w = max(getattr(reservation, "weight", 1.0), get_model_weight(model_name, s))
        base_tok = max(1, (len(prompt_text) + len(output_text)) // 4)
        actual = int(round(base_tok * w * (s.AGENT_DEEP_TOKEN_MULTIPLIER if is_deep else 1.0)))
    else:
        actual = 0
    await store.asettle(
        reservation,
        actual_tokens=actual,
        used_model=bool(output_text),
        tok_limit=tok_limit,
        window_hours=s.AGENT_WINDOW_HOURS,
        deep_min_tokens=s.AGENT_DEEP_MIN_TOKENS,
        monthly_limit=monthly_limit,
    )
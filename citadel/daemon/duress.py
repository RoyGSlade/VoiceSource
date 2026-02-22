"""Phase 6: duress PIN, decoy-mode, and silent signal controls."""

from __future__ import annotations

import hashlib
import hmac
import time
from dataclasses import dataclass
from typing import Any


class DuressError(RuntimeError):
    """Base duress runtime error."""


class DuressConfigurationError(DuressError):
    """Raised when duress pin configuration is invalid."""


class DuressInvalidPin(DuressError):
    """Raised when submitted pin does not match configured pins."""


class DuressLockedOut(DuressError):
    """Raised when too many failed attempts trigger temporary lockout."""


@dataclass(frozen=True)
class DuressPolicy:
    max_failed_attempts: int = 3
    lockout_seconds: int = 300
    min_pin_length: int = 4
    max_audit_events: int = 256
    max_silent_signals: int = 256


@dataclass(frozen=True)
class DuressSignal:
    session_id: str
    source: str
    timestamp_unix_ms: int

    def to_payload(self) -> dict[str, Any]:
        return {
            "session_id": self.session_id,
            "source": self.source,
            "timestamp_unix_ms": self.timestamp_unix_ms,
        }


class DuressController:
    _MODE_LOCKED = "locked"
    _MODE_NORMAL = "normal"
    _MODE_DECOY = "decoy"
    _DECOY_ALLOWED_COMMANDS = frozenset(
        {
            "duress.configure",
            "duress.submit_pin",
            "duress.status",
            "duress.audit",
            "line_health.snapshot",
            "daemon.status",
        }
    )

    def __init__(
        self,
        *,
        policy: DuressPolicy | None = None,
        now_provider: callable | None = None,
    ) -> None:
        self._policy = policy or DuressPolicy()
        self._now_provider = now_provider or time.time
        self._real_pin_hash: str | None = None
        self._duress_pin_hash: str | None = None
        self._mode = self._MODE_LOCKED
        self._failed_attempts = 0
        self._lockout_until_unix: int | None = None
        self._audit_log: list[dict[str, Any]] = []
        self._silent_signals: list[DuressSignal] = []
        self._record_audit_event(event="duress_controller_init", details={})

    @property
    def decoy_mode_active(self) -> bool:
        return self._mode == self._MODE_DECOY

    @property
    def configured(self) -> bool:
        return self._real_pin_hash is not None and self._duress_pin_hash is not None

    def configure_pins(self, *, real_pin: str, duress_pin: str, configured_by: str) -> None:
        normalized_real = real_pin.strip()
        normalized_duress = duress_pin.strip()
        if len(normalized_real) < self._policy.min_pin_length:
            raise DuressConfigurationError(
                f"real pin must be at least {self._policy.min_pin_length} characters"
            )
        if len(normalized_duress) < self._policy.min_pin_length:
            raise DuressConfigurationError(
                f"duress pin must be at least {self._policy.min_pin_length} characters"
            )
        if normalized_real == normalized_duress:
            raise DuressConfigurationError("real pin and duress pin must differ")

        self._real_pin_hash = _hash_pin(normalized_real)
        self._duress_pin_hash = _hash_pin(normalized_duress)
        self._mode = self._MODE_LOCKED
        self._failed_attempts = 0
        self._lockout_until_unix = None
        self._record_audit_event(
            event="duress_configured",
            details={"configured_by": configured_by.strip() or "unknown"},
        )

    def submit_pin(self, *, pin: str, session_id: str, source: str) -> dict[str, Any]:
        if not self.configured:
            raise DuressConfigurationError("duress pins are not configured")

        self._assert_not_locked_out()
        normalized_pin = pin.strip()
        if not normalized_pin:
            raise DuressInvalidPin("pin must be non-empty")

        candidate_hash = _hash_pin(normalized_pin)
        if self._real_pin_hash and hmac.compare_digest(candidate_hash, self._real_pin_hash):
            self._mode = self._MODE_NORMAL
            self._failed_attempts = 0
            self._lockout_until_unix = None
            self._record_audit_event(
                event="duress_real_unlock",
                details={
                    "session_id": session_id,
                    "source": source,
                },
            )
            return {
                "duress_mode": self._mode,
                "silent_signal_emitted": False,
            }

        if self._duress_pin_hash and hmac.compare_digest(candidate_hash, self._duress_pin_hash):
            self._mode = self._MODE_DECOY
            self._failed_attempts = 0
            self._lockout_until_unix = None
            signal = DuressSignal(
                session_id=session_id.strip() or "unknown",
                source=source.strip() or "unknown",
                timestamp_unix_ms=_now_unix_ms(self._now_provider),
            )
            self._silent_signals.append(signal)
            if len(self._silent_signals) > self._policy.max_silent_signals:
                self._silent_signals = self._silent_signals[-self._policy.max_silent_signals :]
            self._record_audit_event(
                event="duress_signal_emitted",
                details=signal.to_payload(),
            )
            return {
                "duress_mode": self._mode,
                "silent_signal_emitted": True,
                "silent_signal": signal.to_payload(),
            }

        self._failed_attempts += 1
        if self._failed_attempts >= self._policy.max_failed_attempts:
            self._lockout_until_unix = _now_unix(self._now_provider) + self._policy.lockout_seconds
            self._record_audit_event(
                event="duress_lockout_applied",
                details={
                    "session_id": session_id,
                    "source": source,
                    "failed_attempts": self._failed_attempts,
                    "lockout_until_unix": self._lockout_until_unix,
                },
            )
            raise DuressLockedOut("duress pin entry locked out")

        self._record_audit_event(
            event="duress_invalid_pin",
            details={
                "session_id": session_id,
                "source": source,
                "failed_attempts": self._failed_attempts,
            },
        )
        raise DuressInvalidPin("duress pin invalid")

    def status_snapshot(self) -> dict[str, Any]:
        lockout_until = self._lockout_until_unix
        if lockout_until is not None and lockout_until <= _now_unix(self._now_provider):
            lockout_until = None
        return {
            "configured": self.configured,
            "duress_mode": self._mode,
            "decoy_mode_active": self.decoy_mode_active,
            "failed_attempts": self._failed_attempts,
            "lockout_until_unix": lockout_until,
            "silent_signal_count": len(self._silent_signals),
            "last_silent_signal": None
            if not self._silent_signals
            else self._silent_signals[-1].to_payload(),
        }

    def audit_snapshot(self, *, limit: int = 64) -> list[dict[str, Any]]:
        bounded_limit = max(1, min(limit, self._policy.max_audit_events))
        return list(self._audit_log[-bounded_limit:])

    def is_command_allowed(self, command: str) -> bool:
        if not self.decoy_mode_active:
            return True
        normalized_command = command.strip()
        return normalized_command in self._DECOY_ALLOWED_COMMANDS

    def _assert_not_locked_out(self) -> None:
        lockout_until = self._lockout_until_unix
        if lockout_until is None:
            return
        if lockout_until <= _now_unix(self._now_provider):
            self._lockout_until_unix = None
            self._failed_attempts = 0
            return
        raise DuressLockedOut("duress pin entry locked out")

    def _record_audit_event(self, *, event: str, details: dict[str, Any]) -> None:
        self._audit_log.append(
            {
                "event": event.strip() or "unknown",
                "timestamp_unix_ms": _now_unix_ms(self._now_provider),
                "details": dict(details),
            }
        )
        if len(self._audit_log) > self._policy.max_audit_events:
            self._audit_log = self._audit_log[-self._policy.max_audit_events :]


def _hash_pin(pin: str) -> str:
    normalized = pin.strip().encode("utf-8")
    return hashlib.sha256(normalized).hexdigest()


def _now_unix(now_provider: callable) -> int:
    return int(float(now_provider()))


def _now_unix_ms(now_provider: callable) -> int:
    return int(float(now_provider()) * 1000)

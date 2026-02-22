"""Phase 7 anti-abuse economics controls."""

from __future__ import annotations

import hashlib
import secrets
import time
from dataclasses import dataclass
from typing import Any


class AntiAbuseError(ValueError):
    """Raised when anti-abuse policy checks fail."""


@dataclass
class InviteRecord:
    invite_id: str
    code: str
    created_at_unix: int
    expires_at_unix: int
    consumed: bool = False

    def to_payload(self) -> dict[str, Any]:
        return {
            "invite_id": self.invite_id,
            "code": self.code,
            "created_at_unix": self.created_at_unix,
            "expires_at_unix": self.expires_at_unix,
            "consumed": self.consumed,
        }


class InviteEconomicsPolicy:
    """High-entropy, TTL-bound, single-use invite controls."""

    def __init__(
        self,
        *,
        default_ttl_seconds: int = 300,
        max_verification_attempts: int = 6,
        lockout_seconds: int = 120,
    ) -> None:
        self._default_ttl_seconds = max(30, int(default_ttl_seconds))
        self._max_verification_attempts = max(1, int(max_verification_attempts))
        self._lockout_seconds = max(5, int(lockout_seconds))
        self._records_by_code: dict[str, InviteRecord] = {}
        self._attempts_by_actor: dict[str, int] = {}
        self._lockout_until_by_actor: dict[str, int] = {}
        self._audit_log: list[dict[str, Any]] = []
        self._counter = 0

    def issue(self, *, ttl_seconds: int | None = None) -> InviteRecord:
        now = int(time.time())
        ttl = self._default_ttl_seconds if ttl_seconds is None else max(30, int(ttl_seconds))
        self._counter += 1
        invite = InviteRecord(
            invite_id=f"inv-{self._counter}",
            code=f"VSP-{secrets.token_urlsafe(16)}",
            created_at_unix=now,
            expires_at_unix=now + ttl,
        )
        self._records_by_code[invite.code] = invite
        self._audit("invite_issued", actor="issuer", reason="ok")
        return invite

    def verify(self, *, actor_id: str, candidate_code: str) -> dict[str, Any]:
        actor = actor_id.strip().lower()
        if not actor:
            raise AntiAbuseError("actor_id must be non-empty")
        now = int(time.time())
        lockout_until = self._lockout_until_by_actor.get(actor, 0)
        if lockout_until > now:
            return {
                "accepted": False,
                "reason": "invite_locked_out",
                "retry_after_seconds": lockout_until - now,
            }

        record = self._records_by_code.get(candidate_code.strip())
        if record is None:
            return self._register_failure(actor=actor, reason="invite_not_found")
        if record.expires_at_unix <= now:
            return self._register_failure(actor=actor, reason="invite_expired")
        if record.consumed:
            return self._register_failure(actor=actor, reason="invite_consumed")

        record.consumed = True
        self._attempts_by_actor.pop(actor, None)
        self._lockout_until_by_actor.pop(actor, None)
        self._audit("invite_verified", actor=actor, reason="ok")
        return {
            "accepted": True,
            "reason": "ok",
            "invite_id": record.invite_id,
        }

    def snapshot(self) -> dict[str, Any]:
        return {
            "active_invites": sum(1 for invite in self._records_by_code.values() if not invite.consumed),
            "attempts_by_actor": dict(self._attempts_by_actor),
            "lockout_until_by_actor": dict(self._lockout_until_by_actor),
        }

    def audit_snapshot(self, limit: int = 64) -> list[dict[str, Any]]:
        bounded = max(1, min(1024, int(limit)))
        return list(self._audit_log[-bounded:])

    def _register_failure(self, *, actor: str, reason: str) -> dict[str, Any]:
        failures = self._attempts_by_actor.get(actor, 0) + 1
        self._attempts_by_actor[actor] = failures
        retry_after_seconds = 0
        if failures >= self._max_verification_attempts:
            lockout_until = int(time.time()) + self._lockout_seconds
            self._lockout_until_by_actor[actor] = lockout_until
            retry_after_seconds = self._lockout_seconds
        self._audit("invite_verify_failed", actor=actor, reason=reason)
        return {
            "accepted": False,
            "reason": reason,
            "retry_after_seconds": retry_after_seconds,
        }

    def _audit(self, event: str, *, actor: str, reason: str) -> None:
        self._audit_log.append(
            {
                "event": event,
                "actor_hash": _hash_actor(actor),
                "reason": reason,
                "timestamp_unix": int(time.time()),
            }
        )
        if len(self._audit_log) > 2048:
            self._audit_log = self._audit_log[-2048:]


class HandshakeThrottle:
    """Progressive friction before expensive crypto work."""

    def __init__(
        self,
        *,
        max_burst: int = 8,
        burst_window_seconds: int = 10,
        proof_difficulty: int = 3,
    ) -> None:
        self._max_burst = max(1, int(max_burst))
        self._burst_window_seconds = max(1, int(burst_window_seconds))
        self._proof_difficulty = max(1, min(6, int(proof_difficulty)))
        self._attempt_timestamps: dict[str, list[int]] = {}

    def assess(self, *, actor_id: str, proof_nonce: str, proof_hash: str) -> dict[str, Any]:
        actor = actor_id.strip().lower()
        if not actor:
            raise AntiAbuseError("actor_id must be non-empty")
        now = int(time.time())
        history = self._attempt_timestamps.setdefault(actor, [])
        history.append(now)
        history[:] = [stamp for stamp in history if now - stamp <= self._burst_window_seconds]
        overloaded = len(history) > self._max_burst

        proof_ok = verify_pow(actor, proof_nonce, proof_hash, self._proof_difficulty)
        if overloaded or not proof_ok:
            return {
                "accepted": False,
                "reason": "handshake_throttled",
                "requires_pow": True,
                "proof_difficulty": self._proof_difficulty,
                "burst_count": len(history),
            }
        return {
            "accepted": True,
            "reason": "ok",
            "requires_pow": False,
            "proof_difficulty": self._proof_difficulty,
            "burst_count": len(history),
        }


def mint_pow(actor_id: str, nonce: str) -> str:
    return hashlib.sha256(f"{actor_id.strip().lower()}::{nonce}".encode("utf-8")).hexdigest()


def verify_pow(actor_id: str, nonce: str, digest_hex: str, difficulty: int) -> bool:
    expected = mint_pow(actor_id, nonce)
    if expected != digest_hex.strip().lower():
        return False
    return expected.startswith("0" * max(1, int(difficulty)))


def _hash_actor(actor_id: str) -> str:
    digest = hashlib.blake2s(actor_id.encode("utf-8"), digest_size=8).hexdigest()
    return f"actor:{digest}"

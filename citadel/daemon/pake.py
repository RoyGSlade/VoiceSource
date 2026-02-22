"""PAKE handshake orchestration for Phase 4 pairing ceremony."""

from __future__ import annotations

import hashlib
import secrets
from dataclasses import dataclass
from datetime import datetime, timezone
from typing import Callable


_PAKE_PROTOCOL_ID = "voicesource-pake-v1"


class PairingPakeError(RuntimeError):
    """Base PAKE orchestration error."""


class PairingPakeSessionNotFound(PairingPakeError):
    """Raised when a PAKE session id cannot be resolved."""


class PairingPakeSessionExpired(PairingPakeError):
    """Raised when a PAKE session has timed out."""


class PairingPakeSessionCompleted(PairingPakeError):
    """Raised when attempting to finish an already-completed PAKE session."""


class PairingPakeSessionConflict(PairingPakeError):
    """Raised when begin handshake races with an active unresolved session."""


class PairingPakeProofInvalid(PairingPakeError):
    """Raised when provided client proof does not match transcript."""


@dataclass(frozen=True)
class PairingPakeChallenge:
    pake_session_id: str
    server_nonce: str
    expires_at_unix: int
    transcript_commitment: str

    def to_payload(self) -> dict[str, object]:
        return {
            "pake_session_id": self.pake_session_id,
            "server_nonce": self.server_nonce,
            "expires_at_unix": self.expires_at_unix,
            "transcript_commitment": self.transcript_commitment,
        }


@dataclass
class PairingPakeSession:
    pake_session_id: str
    ticket_id: str
    ticket_code: str
    pake_context: str
    issuer_node_id: str
    device_id: str
    device_label: str
    device_fingerprint: str
    device_public_key: str
    device_public_key_hash: str
    client_nonce: str
    server_nonce: str
    created_at_unix: int
    expires_at_unix: int
    completed_at_unix: int | None = None

    @property
    def completed(self) -> bool:
        return self.completed_at_unix is not None


def derive_client_proof(
    *,
    ticket_id: str,
    ticket_code: str,
    pake_context: str,
    issuer_node_id: str,
    device_id: str,
    device_fingerprint: str,
    device_public_key: str,
    client_nonce: str,
    server_nonce: str,
) -> str:
    """Derive deterministic PAKE client proof from transcript inputs."""

    transcript = _build_transcript_material(
        ticket_id=ticket_id,
        ticket_code=ticket_code,
        pake_context=pake_context,
        issuer_node_id=issuer_node_id,
        device_id=device_id,
        device_fingerprint=device_fingerprint,
        device_public_key_hash=_hash_public_key(device_public_key),
        client_nonce=client_nonce,
        server_nonce=server_nonce,
    )
    return hashlib.sha256(transcript.encode("utf-8")).hexdigest()


def _hash_public_key(device_public_key: str) -> str:
    return hashlib.sha256(device_public_key.strip().encode("utf-8")).hexdigest()


def _build_transcript_material(
    *,
    ticket_id: str,
    ticket_code: str,
    pake_context: str,
    issuer_node_id: str,
    device_id: str,
    device_fingerprint: str,
    device_public_key_hash: str,
    client_nonce: str,
    server_nonce: str,
) -> str:
    return "|".join(
        (
            _PAKE_PROTOCOL_ID,
            ticket_id.strip(),
            ticket_code.strip(),
            pake_context.strip(),
            issuer_node_id.strip(),
            device_id.strip(),
            device_fingerprint.strip(),
            device_public_key_hash.strip(),
            client_nonce.strip(),
            server_nonce.strip(),
        )
    )


class PairingPakeManager:
    """Stateful PAKE challenge manager for ticket-bound pairing sessions."""

    def __init__(self, now_provider: Callable[[], datetime] | None = None) -> None:
        self._now_provider = now_provider or (lambda: datetime.now(timezone.utc))
        self._sessions: dict[str, PairingPakeSession] = {}

    def begin_handshake(
        self,
        *,
        ticket_id: str,
        ticket_code: str,
        pake_context: str,
        issuer_node_id: str,
        device_id: str,
        device_label: str,
        device_fingerprint: str,
        device_public_key: str,
        client_nonce: str,
        ttl_seconds: int = 90,
    ) -> PairingPakeChallenge:
        normalized_ticket_id = ticket_id.strip()
        normalized_ticket_code = ticket_code.strip()
        normalized_pake_context = pake_context.strip()
        normalized_issuer_node_id = issuer_node_id.strip()
        normalized_device_id = device_id.strip()
        normalized_device_label = device_label.strip()
        normalized_fingerprint = device_fingerprint.strip()
        normalized_device_public_key = device_public_key.strip()
        normalized_client_nonce = client_nonce.strip()
        if not normalized_ticket_id:
            raise PairingPakeError("ticket_id must be non-empty")
        if not normalized_ticket_code:
            raise PairingPakeError("ticket_code must be non-empty")
        if not normalized_pake_context:
            raise PairingPakeError("pake_context must be non-empty")
        if not normalized_issuer_node_id:
            raise PairingPakeError("issuer_node_id must be non-empty")
        if not normalized_device_id:
            raise PairingPakeError("device_id must be non-empty")
        if not normalized_device_label:
            raise PairingPakeError("device_label must be non-empty")
        if not normalized_fingerprint:
            raise PairingPakeError("device_fingerprint must be non-empty")
        if not normalized_device_public_key:
            raise PairingPakeError("device_public_key must be non-empty")
        if not normalized_client_nonce:
            raise PairingPakeError("client_nonce must be non-empty")
        if ttl_seconds <= 0:
            raise PairingPakeError("ttl_seconds must be greater than zero")

        self.prune_expired()
        for existing in self._sessions.values():
            if existing.completed:
                continue
            if (
                existing.ticket_code == normalized_ticket_code
                or existing.device_id == normalized_device_id
            ):
                raise PairingPakeSessionConflict(
                    "active pake session already exists for this ticket/device"
                )
        now_unix = self._unix_now()
        server_nonce = secrets.token_urlsafe(24)
        session = PairingPakeSession(
            pake_session_id=f"pake-{secrets.token_urlsafe(16)}",
            ticket_id=normalized_ticket_id,
            ticket_code=normalized_ticket_code,
            pake_context=normalized_pake_context,
            issuer_node_id=normalized_issuer_node_id,
            device_id=normalized_device_id,
            device_label=normalized_device_label,
            device_fingerprint=normalized_fingerprint,
            device_public_key=normalized_device_public_key,
            device_public_key_hash=_hash_public_key(normalized_device_public_key),
            client_nonce=normalized_client_nonce,
            server_nonce=server_nonce,
            created_at_unix=now_unix,
            expires_at_unix=now_unix + ttl_seconds,
        )
        self._sessions[session.pake_session_id] = session

        transcript_commitment = hashlib.sha256(
            _build_transcript_material(
                ticket_id=session.ticket_id,
                ticket_code=session.ticket_code,
                pake_context=session.pake_context,
                issuer_node_id=session.issuer_node_id,
                device_id=session.device_id,
                device_fingerprint=session.device_fingerprint,
                device_public_key_hash=session.device_public_key_hash,
                client_nonce=session.client_nonce,
                server_nonce=session.server_nonce,
            ).encode("utf-8")
        ).hexdigest()
        return PairingPakeChallenge(
            pake_session_id=session.pake_session_id,
            server_nonce=session.server_nonce,
            expires_at_unix=session.expires_at_unix,
            transcript_commitment=transcript_commitment,
        )

    def finalize_handshake(
        self,
        *,
        pake_session_id: str,
        client_proof: str,
    ) -> PairingPakeSession:
        session = self._sessions.get(pake_session_id.strip())
        if session is None:
            raise PairingPakeSessionNotFound(
                f"pake session not found: {pake_session_id}"
            )
        if session.expires_at_unix <= self._unix_now():
            self._sessions.pop(session.pake_session_id, None)
            raise PairingPakeSessionExpired(
                f"pake session expired: {session.pake_session_id}"
            )
        if session.completed:
            raise PairingPakeSessionCompleted(
                f"pake session already completed: {session.pake_session_id}"
            )

        expected_proof = hashlib.sha256(
            _build_transcript_material(
                ticket_id=session.ticket_id,
                ticket_code=session.ticket_code,
                pake_context=session.pake_context,
                issuer_node_id=session.issuer_node_id,
                device_id=session.device_id,
                device_fingerprint=session.device_fingerprint,
                device_public_key_hash=session.device_public_key_hash,
                client_nonce=session.client_nonce,
                server_nonce=session.server_nonce,
            ).encode("utf-8")
        ).hexdigest()
        if not secrets.compare_digest(expected_proof, client_proof.strip()):
            raise PairingPakeProofInvalid("client proof mismatch")

        session.completed_at_unix = self._unix_now()
        return session

    def prune_expired(self) -> int:
        now_unix = self._unix_now()
        expired_ids = [
            session_id
            for session_id, session in self._sessions.items()
            if session.expires_at_unix <= now_unix
        ]
        for session_id in expired_ids:
            self._sessions.pop(session_id, None)
        return len(expired_ids)

    def _unix_now(self) -> int:
        return int(self._now_provider().timestamp())

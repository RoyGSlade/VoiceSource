"""Pair ticket registry for Phase 4.1 QR ceremony bootstrap."""

from __future__ import annotations

import secrets
from dataclasses import dataclass
from datetime import datetime, timezone
from typing import Callable
from uuid import uuid4


class PairingTicketError(RuntimeError):
    """Base pairing ticket error."""


class PairingTicketNotFound(PairingTicketError):
    """Raised when ticket lookup fails."""


class PairingTicketExpired(PairingTicketError):
    """Raised when ticket has expired."""


class PairingTicketConsumed(PairingTicketError):
    """Raised when ticket has already been consumed."""


class PairingTicketFingerprintMismatch(PairingTicketError):
    """Raised when consume fingerprint does not match issued fingerprint."""


@dataclass
class PairingTicket:
    ticket_id: str
    ticket_code: str
    device_label: str
    relay_hint: str
    pake_context: str
    fingerprint: str
    created_at_unix: int
    expires_at_unix: int
    consumed: bool = False
    consumed_by_device_id: str | None = None
    consumed_fingerprint: str | None = None
    consumed_at_unix: int | None = None

    def to_qr_payload(self) -> dict[str, object]:
        return {
            "ticket_id": self.ticket_id,
            "ticket_code": self.ticket_code,
            "pake_context": self.pake_context,
            "fingerprint": self.fingerprint,
            "relay_hint": self.relay_hint,
            "expires_at_unix": self.expires_at_unix,
        }

    def to_audit_payload(self) -> dict[str, object]:
        payload = self.to_qr_payload()
        payload.update(
            {
                "device_label": self.device_label,
                "created_at_unix": self.created_at_unix,
                "consumed": self.consumed,
                "consumed_by_device_id": self.consumed_by_device_id,
                "consumed_fingerprint": self.consumed_fingerprint,
                "consumed_at_unix": self.consumed_at_unix,
            }
        )
        return payload


class PairingTicketRegistry:
    """In-memory ticket registry with strict TTL and single-use semantics."""

    def __init__(self, now_provider: Callable[[], datetime] | None = None) -> None:
        self._now_provider = now_provider or (lambda: datetime.now(timezone.utc))
        self._by_code: dict[str, PairingTicket] = {}
        self._by_id: dict[str, PairingTicket] = {}

    def issue_ticket(
        self,
        *,
        device_label: str,
        relay_hint: str,
        fingerprint: str,
        ttl_seconds: int = 180,
    ) -> PairingTicket:
        normalized_label = device_label.strip()
        normalized_relay = relay_hint.strip()
        normalized_fingerprint = fingerprint.strip()
        if not normalized_label:
            raise PairingTicketError("device_label must be non-empty")
        if not normalized_relay:
            raise PairingTicketError("relay_hint must be non-empty")
        if not normalized_fingerprint:
            raise PairingTicketError("fingerprint must be non-empty")
        if ttl_seconds <= 0:
            raise PairingTicketError("ttl_seconds must be greater than zero")

        self.prune_expired()
        now_unix = self._unix_now()
        ticket = PairingTicket(
            ticket_id=str(uuid4()),
            ticket_code=f"VSP-{secrets.token_urlsafe(12)}",
            device_label=normalized_label,
            relay_hint=normalized_relay,
            pake_context=secrets.token_urlsafe(16),
            fingerprint=normalized_fingerprint,
            created_at_unix=now_unix,
            expires_at_unix=now_unix + ttl_seconds,
        )
        self._by_code[ticket.ticket_code] = ticket
        self._by_id[ticket.ticket_id] = ticket
        return ticket

    def consume_ticket(
        self,
        *,
        ticket_code: str,
        consumer_device_id: str,
        consumer_fingerprint: str,
    ) -> PairingTicket:
        normalized_code = ticket_code.strip()
        normalized_device_id = consumer_device_id.strip()
        normalized_fingerprint = consumer_fingerprint.strip()
        if not normalized_code:
            raise PairingTicketError("ticket_code must be non-empty")
        if not normalized_device_id:
            raise PairingTicketError("consumer_device_id must be non-empty")
        if not normalized_fingerprint:
            raise PairingTicketError("consumer_fingerprint must be non-empty")

        ticket = self._by_code.get(normalized_code)
        if ticket is None:
            raise PairingTicketNotFound(f"ticket not found: {normalized_code}")
        if ticket.consumed:
            raise PairingTicketConsumed(f"ticket already consumed: {normalized_code}")
        if ticket.expires_at_unix <= self._unix_now():
            self._delete_ticket(ticket)
            raise PairingTicketExpired(f"ticket expired: {normalized_code}")
        if ticket.fingerprint != normalized_fingerprint:
            raise PairingTicketFingerprintMismatch(
                "consume fingerprint does not match issued ticket fingerprint"
            )

        ticket.consumed = True
        ticket.consumed_by_device_id = normalized_device_id
        ticket.consumed_fingerprint = normalized_fingerprint
        ticket.consumed_at_unix = self._unix_now()
        return ticket

    def lookup_ticket(self, ticket_code: str) -> PairingTicket | None:
        ticket = self._by_code.get(ticket_code.strip())
        if ticket is None:
            return None
        if ticket.expires_at_unix <= self._unix_now():
            self._delete_ticket(ticket)
            return None
        return ticket

    def prune_expired(self) -> int:
        now_unix = self._unix_now()
        expired_codes = [
            code
            for code, ticket in self._by_code.items()
            if ticket.expires_at_unix <= now_unix
        ]
        for code in expired_codes:
            ticket = self._by_code.get(code)
            if ticket is not None:
                self._delete_ticket(ticket)
        return len(expired_codes)

    def snapshot(self) -> dict[str, object]:
        self.prune_expired()
        return {
            "total_tickets": len(self._by_code),
            "consumed_tickets": sum(1 for ticket in self._by_code.values() if ticket.consumed),
        }

    def _unix_now(self) -> int:
        return int(self._now_provider().timestamp())

    def _delete_ticket(self, ticket: PairingTicket) -> None:
        self._by_code.pop(ticket.ticket_code, None)
        self._by_id.pop(ticket.ticket_id, None)

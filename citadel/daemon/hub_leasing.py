"""Phase 7 local hub leasing policy for Citadel daemon command flow."""

from __future__ import annotations

import time
from dataclasses import dataclass
from typing import Any


class HubLeasingError(ValueError):
    """Raised when local hub lease policy checks fail."""


@dataclass
class HubLease:
    lease_id: str
    session_id: str
    model_id: str
    expires_at_unix: int

    def to_payload(self) -> dict[str, Any]:
        return {
            "lease_id": self.lease_id,
            "session_id": self.session_id,
            "model_id": self.model_id,
            "expires_at_unix": self.expires_at_unix,
        }


class HubLeaseRegistry:
    """Deny-by-default local model lease registry with per-session capabilities."""

    def __init__(self, *, max_ttl_seconds: int = 300) -> None:
        self._max_ttl_seconds = max(10, int(max_ttl_seconds))
        self._leases_by_id: dict[str, HubLease] = {}
        self._lease_by_model: dict[str, str] = {}
        self._lease_counter = 0

    def request(
        self,
        *,
        session_id: str,
        model_id: str,
        ttl_seconds: int,
    ) -> HubLease:
        session = session_id.strip()
        model = model_id.strip().lower()
        if not session or not model:
            raise HubLeasingError("session_id and model_id must be non-empty")
        now = int(time.time())
        self._expire_stale(now)
        current_lease_id = self._lease_by_model.get(model)
        if current_lease_id is not None:
            current = self._leases_by_id.get(current_lease_id)
            if current is not None and current.session_id != session:
                raise HubLeasingError(f"model `{model}` lease is already held")

        self._lease_counter += 1
        ttl = max(1, min(int(ttl_seconds), self._max_ttl_seconds))
        lease = HubLease(
            lease_id=f"hub-lease-{self._lease_counter}",
            session_id=session,
            model_id=model,
            expires_at_unix=now + ttl,
        )
        self._leases_by_id[lease.lease_id] = lease
        self._lease_by_model[model] = lease.lease_id
        return lease

    def renew(self, *, lease_id: str, session_id: str, ttl_seconds: int) -> HubLease:
        session = session_id.strip()
        lease = self._leases_by_id.get(lease_id.strip())
        if lease is None:
            raise HubLeasingError(f"unknown lease `{lease_id}`")
        if lease.session_id != session:
            raise HubLeasingError("lease does not belong to session")
        now = int(time.time())
        ttl = max(1, min(int(ttl_seconds), self._max_ttl_seconds))
        lease.expires_at_unix = now + ttl
        return lease

    def release(self, *, lease_id: str, session_id: str) -> None:
        session = session_id.strip()
        lease = self._leases_by_id.get(lease_id.strip())
        if lease is None:
            raise HubLeasingError(f"unknown lease `{lease_id}`")
        if lease.session_id != session:
            raise HubLeasingError("lease does not belong to session")
        self._leases_by_id.pop(lease.lease_id, None)
        self._lease_by_model.pop(lease.model_id, None)

    def snapshot(self) -> dict[str, Any]:
        now = int(time.time())
        self._expire_stale(now)
        return {
            "leases": [lease.to_payload() for lease in self._leases_by_id.values()],
            "active_models": sorted(self._lease_by_model.keys()),
        }

    def _expire_stale(self, now_unix: int) -> None:
        expired = [
            lease_id
            for lease_id, lease in self._leases_by_id.items()
            if lease.expires_at_unix <= now_unix
        ]
        for lease_id in expired:
            lease = self._leases_by_id.pop(lease_id, None)
            if lease is not None:
                self._lease_by_model.pop(lease.model_id, None)

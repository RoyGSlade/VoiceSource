"""Device revocation coordinator for Phase 4.3 controls."""

from __future__ import annotations

from dataclasses import dataclass
from datetime import datetime, timezone
from typing import Callable

from citadel.daemon.allowlist import DeviceAllowlist
from citadel.daemon.certs import DeviceCertificateRegistry


class DeviceRevocationError(RuntimeError):
    """Base revocation flow error."""


@dataclass(frozen=True)
class DeviceRevocationResult:
    device_id: str
    reason: str
    revoked_at_unix: int
    revoked_certificate_serials: tuple[str, ...]
    torn_down_sessions: tuple[str, ...]

    def to_payload(self) -> dict[str, object]:
        return {
            "device_id": self.device_id,
            "reason": self.reason,
            "revoked_at_unix": self.revoked_at_unix,
            "revoked_certificate_serials": list(self.revoked_certificate_serials),
            "torn_down_sessions": list(self.torn_down_sessions),
        }


class DeviceRevocationCoordinator:
    """Coordinates allowlist and certificate revocation side-effects."""

    def __init__(self, now_provider: Callable[[], datetime] | None = None) -> None:
        self._now_provider = now_provider or (lambda: datetime.now(timezone.utc))

    def revoke_device(
        self,
        *,
        allowlist: DeviceAllowlist,
        certificate_registry: DeviceCertificateRegistry,
        device_id: str,
        reason: str,
        torn_down_sessions: list[str],
    ) -> DeviceRevocationResult:
        normalized_device_id = device_id.strip()
        normalized_reason = reason.strip() or "revoked"
        if not normalized_device_id:
            raise DeviceRevocationError("device_id must be non-empty")
        revoked_at_unix = int(self._now_provider().timestamp())
        allowlist.revoke_device(device_id=normalized_device_id, reason=normalized_reason)
        revoked_certificate_serials = certificate_registry.revoke_device(
            device_id=normalized_device_id,
            reason=normalized_reason,
            revoked_at_unix=revoked_at_unix,
        )
        return DeviceRevocationResult(
            device_id=normalized_device_id,
            reason=normalized_reason,
            revoked_at_unix=revoked_at_unix,
            revoked_certificate_serials=tuple(sorted(revoked_certificate_serials)),
            torn_down_sessions=tuple(sorted(set(torn_down_sessions))),
        )

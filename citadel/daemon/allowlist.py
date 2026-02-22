"""Device allowlist controls for pairing trust enforcement."""

from __future__ import annotations

from dataclasses import dataclass
from datetime import datetime, timezone
from typing import Callable


class DeviceAllowlistError(RuntimeError):
    """Base allowlist operation error."""


class DeviceAllowlistNotFound(DeviceAllowlistError):
    """Raised when a device is missing from allowlist."""


@dataclass
class DeviceAllowlistEntry:
    device_id: str
    device_label: str
    fingerprint: str
    certificate_serial: str
    trust_state: str
    added_at_unix: int
    updated_at_unix: int
    revoked_reason: str | None = None

    def to_payload(self) -> dict[str, object]:
        return {
            "device_id": self.device_id,
            "device_label": self.device_label,
            "fingerprint": self.fingerprint,
            "certificate_serial": self.certificate_serial,
            "trust_state": self.trust_state,
            "added_at_unix": self.added_at_unix,
            "updated_at_unix": self.updated_at_unix,
            "revoked_reason": self.revoked_reason,
        }


class DeviceAllowlist:
    """In-memory allowlist registry for paired devices."""

    def __init__(self, now_provider: Callable[[], datetime] | None = None) -> None:
        self._now_provider = now_provider or (lambda: datetime.now(timezone.utc))
        self._entries: dict[str, DeviceAllowlistEntry] = {}

    def approve_device(
        self,
        *,
        device_id: str,
        device_label: str,
        fingerprint: str,
        certificate_serial: str,
    ) -> DeviceAllowlistEntry:
        normalized_device_id = device_id.strip()
        normalized_label = device_label.strip()
        normalized_fingerprint = fingerprint.strip()
        normalized_certificate_serial = certificate_serial.strip()
        if not normalized_device_id:
            raise DeviceAllowlistError("device_id must be non-empty")
        if not normalized_label:
            raise DeviceAllowlistError("device_label must be non-empty")
        if not normalized_fingerprint:
            raise DeviceAllowlistError("fingerprint must be non-empty")
        if not normalized_certificate_serial:
            raise DeviceAllowlistError("certificate_serial must be non-empty")

        now_unix = self._unix_now()
        existing = self._entries.get(normalized_device_id)
        if existing is None:
            entry = DeviceAllowlistEntry(
                device_id=normalized_device_id,
                device_label=normalized_label,
                fingerprint=normalized_fingerprint,
                certificate_serial=normalized_certificate_serial,
                trust_state="approved",
                added_at_unix=now_unix,
                updated_at_unix=now_unix,
            )
            self._entries[normalized_device_id] = entry
            return entry

        existing.device_label = normalized_label
        existing.fingerprint = normalized_fingerprint
        existing.certificate_serial = normalized_certificate_serial
        existing.trust_state = "approved"
        existing.updated_at_unix = now_unix
        existing.revoked_reason = None
        return existing

    def revoke_device(self, *, device_id: str, reason: str) -> DeviceAllowlistEntry:
        normalized_device_id = device_id.strip()
        normalized_reason = reason.strip() or "revoked"
        entry = self._entries.get(normalized_device_id)
        if entry is None:
            raise DeviceAllowlistNotFound(f"device is not allowlisted: {normalized_device_id}")
        entry.trust_state = "revoked"
        entry.updated_at_unix = self._unix_now()
        entry.revoked_reason = normalized_reason
        return entry

    def quarantine_device(self, *, device_id: str, reason: str) -> DeviceAllowlistEntry:
        normalized_device_id = device_id.strip()
        normalized_reason = reason.strip() or "quarantined"
        entry = self._entries.get(normalized_device_id)
        if entry is None:
            raise DeviceAllowlistNotFound(f"device is not allowlisted: {normalized_device_id}")
        entry.trust_state = "quarantined"
        entry.updated_at_unix = self._unix_now()
        entry.revoked_reason = normalized_reason
        return entry

    def is_authorized(
        self,
        *,
        device_id: str,
        fingerprint: str,
        certificate_serial: str,
    ) -> tuple[bool, str]:
        normalized_device_id = device_id.strip()
        normalized_fingerprint = fingerprint.strip()
        normalized_certificate_serial = certificate_serial.strip()
        entry = self._entries.get(normalized_device_id)
        if entry is None:
            return False, "device_not_allowlisted"
        if entry.trust_state == "revoked":
            return False, "device_revoked"
        if entry.trust_state == "quarantined":
            return False, "device_quarantined"
        if entry.fingerprint != normalized_fingerprint:
            return False, "fingerprint_mismatch"
        if entry.certificate_serial != normalized_certificate_serial:
            return False, "certificate_mismatch"
        return True, "ok"

    def get_entry(self, *, device_id: str) -> DeviceAllowlistEntry | None:
        return self._entries.get(device_id.strip())

    def snapshot(self) -> dict[str, object]:
        return {
            "total_devices": len(self._entries),
            "approved_devices": sum(
                1 for entry in self._entries.values() if entry.trust_state == "approved"
            ),
            "revoked_devices": sum(
                1 for entry in self._entries.values() if entry.trust_state == "revoked"
            ),
            "quarantined_devices": sum(
                1 for entry in self._entries.values() if entry.trust_state == "quarantined"
            ),
            "entries": [
                entry.to_payload()
                for entry in sorted(
                    self._entries.values(),
                    key=lambda item: (item.device_id, item.updated_at_unix),
                )
            ],
        }

    def _unix_now(self) -> int:
        return int(self._now_provider().timestamp())

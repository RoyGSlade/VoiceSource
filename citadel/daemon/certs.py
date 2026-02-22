"""Per-device certificate issuance and validation for pairing trust."""

from __future__ import annotations

import hashlib
from dataclasses import dataclass
from datetime import datetime, timezone
from typing import Callable
from uuid import uuid4


class DeviceCertificateError(RuntimeError):
    """Base certificate lifecycle error."""


class DeviceCertificateNotFound(DeviceCertificateError):
    """Raised when certificate lookup fails."""


@dataclass
class DeviceCertificate:
    certificate_serial: str
    device_id: str
    device_label: str
    fingerprint: str
    public_key_hash: str
    issued_by_node_id: str
    issued_at_unix: int
    expires_at_unix: int
    revoked_at_unix: int | None = None
    revoked_reason: str | None = None

    @property
    def revoked(self) -> bool:
        return self.revoked_at_unix is not None

    def to_payload(self) -> dict[str, object]:
        return {
            "certificate_serial": self.certificate_serial,
            "device_id": self.device_id,
            "device_label": self.device_label,
            "fingerprint": self.fingerprint,
            "public_key_hash": self.public_key_hash,
            "issued_by_node_id": self.issued_by_node_id,
            "issued_at_unix": self.issued_at_unix,
            "expires_at_unix": self.expires_at_unix,
            "revoked_at_unix": self.revoked_at_unix,
            "revoked_reason": self.revoked_reason,
        }


class DeviceCertificateRegistry:
    """In-memory certificate store with validation and revocation controls."""

    def __init__(self, now_provider: Callable[[], datetime] | None = None) -> None:
        self._now_provider = now_provider or (lambda: datetime.now(timezone.utc))
        self._by_serial: dict[str, DeviceCertificate] = {}

    def issue_certificate(
        self,
        *,
        device_id: str,
        device_label: str,
        fingerprint: str,
        device_public_key: str,
        issued_by_node_id: str,
        ttl_seconds: int = 86_400,
    ) -> DeviceCertificate:
        normalized_device_id = device_id.strip()
        normalized_label = device_label.strip()
        normalized_fingerprint = fingerprint.strip()
        normalized_public_key = device_public_key.strip()
        normalized_issuer = issued_by_node_id.strip()
        if not normalized_device_id:
            raise DeviceCertificateError("device_id must be non-empty")
        if not normalized_label:
            raise DeviceCertificateError("device_label must be non-empty")
        if not normalized_fingerprint:
            raise DeviceCertificateError("fingerprint must be non-empty")
        if not normalized_public_key:
            raise DeviceCertificateError("device_public_key must be non-empty")
        if not normalized_issuer:
            raise DeviceCertificateError("issued_by_node_id must be non-empty")
        if ttl_seconds <= 0:
            raise DeviceCertificateError("ttl_seconds must be greater than zero")

        now_unix = self._unix_now()
        certificate = DeviceCertificate(
            certificate_serial=f"CERT-{uuid4().hex}",
            device_id=normalized_device_id,
            device_label=normalized_label,
            fingerprint=normalized_fingerprint,
            public_key_hash=_hash_public_key(normalized_public_key),
            issued_by_node_id=normalized_issuer,
            issued_at_unix=now_unix,
            expires_at_unix=now_unix + ttl_seconds,
        )
        self._by_serial[certificate.certificate_serial] = certificate
        return certificate

    def get_certificate(self, certificate_serial: str) -> DeviceCertificate:
        certificate = self._by_serial.get(certificate_serial.strip())
        if certificate is None:
            raise DeviceCertificateNotFound(
                f"certificate not found: {certificate_serial.strip()}"
            )
        return certificate

    def revoke_certificate(self, *, certificate_serial: str, reason: str) -> DeviceCertificate:
        certificate = self.get_certificate(certificate_serial)
        certificate.revoked_at_unix = self._unix_now()
        certificate.revoked_reason = reason.strip() or "revoked"
        return certificate

    def revoke_device(
        self, *, device_id: str, reason: str, revoked_at_unix: int | None = None
    ) -> list[str]:
        normalized_device_id = device_id.strip()
        normalized_reason = reason.strip() or "revoked"
        now_unix = revoked_at_unix if revoked_at_unix is not None else self._unix_now()
        revoked_serials: list[str] = []
        for certificate in self._by_serial.values():
            if certificate.device_id != normalized_device_id:
                continue
            certificate.revoked_at_unix = now_unix
            certificate.revoked_reason = normalized_reason
            revoked_serials.append(certificate.certificate_serial)
        return revoked_serials

    def validate_certificate(
        self,
        *,
        certificate_serial: str,
        device_id: str,
        fingerprint: str,
        device_public_key: str,
    ) -> tuple[bool, str]:
        normalized_serial = certificate_serial.strip()
        normalized_device_id = device_id.strip()
        normalized_fingerprint = fingerprint.strip()
        normalized_public_key = device_public_key.strip()
        certificate = self._by_serial.get(normalized_serial)
        if certificate is None:
            return False, "certificate_not_found"
        if certificate.revoked:
            return False, "certificate_revoked"
        if certificate.expires_at_unix <= self._unix_now():
            return False, "certificate_expired"
        if certificate.device_id != normalized_device_id:
            return False, "device_id_mismatch"
        if certificate.fingerprint != normalized_fingerprint:
            return False, "fingerprint_mismatch"
        if certificate.public_key_hash != _hash_public_key(normalized_public_key):
            return False, "public_key_mismatch"
        return True, "ok"

    def snapshot(self) -> dict[str, object]:
        return {
            "total_certificates": len(self._by_serial),
            "revoked_certificates": sum(
                1 for certificate in self._by_serial.values() if certificate.revoked
            ),
            "active_certificates": sum(
                1
                for certificate in self._by_serial.values()
                if not certificate.revoked
                and certificate.expires_at_unix > self._unix_now()
            ),
        }

    def _unix_now(self) -> int:
        return int(self._now_provider().timestamp())


def _hash_public_key(public_key: str) -> str:
    return hashlib.sha256(public_key.strip().encode("utf-8")).hexdigest()

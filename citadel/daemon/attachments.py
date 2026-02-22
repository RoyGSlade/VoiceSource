"""Phase 7 attachment offer -> accept -> transfer protocol state machine."""

from __future__ import annotations

import hashlib
import re
import time
from dataclasses import dataclass, field
from typing import Any

_SAFE_FILENAME_PATTERN = re.compile(r"^[A-Za-z0-9._-]{1,128}$")


class AttachmentProtocolError(ValueError):
    """Raised when attachment protocol invariants are violated."""


@dataclass
class AttachmentTransferRecord:
    attachment_id: str
    file_name: str
    media_class: str
    size_bytes: int
    sha256: str
    encryption_header_b64: str
    state: str = "offered"
    accepted_at_unix: int | None = None
    committed_bytes: int = 0
    next_chunk_index: int = 0
    queued_without_download: bool = False
    _hasher: Any = field(default_factory=hashlib.sha256)

    def to_payload(self) -> dict[str, Any]:
        return {
            "attachment_id": self.attachment_id,
            "file_name": self.file_name,
            "media_class": self.media_class,
            "size_bytes": self.size_bytes,
            "sha256": self.sha256,
            "state": self.state,
            "accepted_at_unix": self.accepted_at_unix,
            "committed_bytes": self.committed_bytes,
            "next_chunk_index": self.next_chunk_index,
            "queued_without_download": self.queued_without_download,
        }


class AttachmentProtocol:
    """Strict metadata-only offer and explicit accept-before-transfer flow."""

    def __init__(self, *, scout_download_size_cap_bytes: int = 8 * 1024 * 1024) -> None:
        self._records: dict[str, AttachmentTransferRecord] = {}
        self._scout_download_size_cap_bytes = int(scout_download_size_cap_bytes)
        self._audit_log: list[dict[str, Any]] = []

    def offer(
        self,
        *,
        attachment_id: str,
        file_name: str,
        media_class: str,
        size_bytes: int,
        sha256: str,
        encryption_header_b64: str,
    ) -> AttachmentTransferRecord:
        attachment_key = attachment_id.strip()
        if attachment_key in self._records:
            raise AttachmentProtocolError(f"duplicate attachment `{attachment_key}`")
        sanitized_name = _sanitize_file_name(file_name)
        media = media_class.strip().lower()
        if media not in {"image", "text", "archive", "binary", "executable"}:
            raise AttachmentProtocolError("unsupported media_class")
        if int(size_bytes) <= 0:
            raise AttachmentProtocolError("size_bytes must be positive")
        if len(sha256.strip()) != 64:
            raise AttachmentProtocolError("sha256 must be 64 hex chars")
        record = AttachmentTransferRecord(
            attachment_id=attachment_key,
            file_name=sanitized_name,
            media_class=media,
            size_bytes=int(size_bytes),
            sha256=sha256.strip().lower(),
            encryption_header_b64=encryption_header_b64.strip(),
        )
        self._records[attachment_key] = record
        self._audit("offered", record)
        return record

    def accept(
        self,
        *,
        attachment_id: str,
        queue_without_download: bool = False,
        scout_mode: bool = False,
    ) -> AttachmentTransferRecord:
        record = self._require(attachment_id)
        if record.state != "offered":
            raise AttachmentProtocolError(f"cannot accept from state `{record.state}`")
        if scout_mode and record.size_bytes > self._scout_download_size_cap_bytes:
            raise AttachmentProtocolError("scout size cap exceeded")
        record.state = "accepted"
        record.accepted_at_unix = int(time.time())
        record.queued_without_download = bool(queue_without_download)
        self._audit("accepted", record)
        return record

    def transfer_chunk(
        self,
        *,
        attachment_id: str,
        chunk_index: int,
        ciphertext_chunk: bytes,
    ) -> AttachmentTransferRecord:
        record = self._require(attachment_id)
        if record.state not in {"accepted", "transfer_in_progress"}:
            raise AttachmentProtocolError(f"cannot transfer from state `{record.state}`")
        if record.queued_without_download:
            raise AttachmentProtocolError("queued transfer cannot auto-download")
        if chunk_index != record.next_chunk_index:
            raise AttachmentProtocolError(
                f"chunk order mismatch expected={record.next_chunk_index} got={chunk_index}"
            )
        chunk_len = len(ciphertext_chunk)
        if chunk_len <= 0:
            raise AttachmentProtocolError("ciphertext chunk must be non-empty")
        if record.committed_bytes + chunk_len > record.size_bytes:
            raise AttachmentProtocolError("transfer exceeds declared size")
        record.state = "transfer_in_progress"
        record._hasher.update(ciphertext_chunk)
        record.committed_bytes += chunk_len
        record.next_chunk_index += 1
        if record.committed_bytes == record.size_bytes:
            record.state = "transferred"
        self._audit("chunk_committed", record)
        return record

    def finalize(self, *, attachment_id: str) -> dict[str, Any]:
        record = self._require(attachment_id)
        if record.state != "transferred":
            raise AttachmentProtocolError(f"cannot finalize from state `{record.state}`")
        digest = record._hasher.hexdigest()
        if digest != record.sha256:
            raise AttachmentProtocolError("integrity mismatch")
        record.state = "verified"
        self._audit("verified", record)
        receipt_signature = hashlib.sha256(
            f"{record.attachment_id}|{digest}|receipt".encode("utf-8")
        ).hexdigest()
        return {
            "attachment_id": record.attachment_id,
            "sha256": digest,
            "state": record.state,
            "receipt_signature": receipt_signature,
        }

    def snapshot(self) -> dict[str, Any]:
        return {
            "records": [record.to_payload() for record in self._records.values()],
            "audit_size": len(self._audit_log),
        }

    def audit_snapshot(self, limit: int = 128) -> list[dict[str, Any]]:
        bounded = max(1, min(2048, int(limit)))
        return list(self._audit_log[-bounded:])

    def _require(self, attachment_id: str) -> AttachmentTransferRecord:
        key = attachment_id.strip()
        if not key:
            raise AttachmentProtocolError("attachment_id must be non-empty")
        record = self._records.get(key)
        if record is None:
            raise AttachmentProtocolError(f"unknown attachment `{key}`")
        return record

    def _audit(self, event: str, record: AttachmentTransferRecord) -> None:
        self._audit_log.append(
            {
                "event": event,
                "attachment_id": record.attachment_id,
                "state": record.state,
                "timestamp_unix": int(time.time()),
            }
        )
        if len(self._audit_log) > 4096:
            self._audit_log = self._audit_log[-4096:]


def _sanitize_file_name(file_name: str) -> str:
    candidate = file_name.strip()
    if not candidate:
        raise AttachmentProtocolError("file_name must be non-empty")
    if "/" in candidate or "\\" in candidate or ".." in candidate:
        raise AttachmentProtocolError("file_name must not include path separators")
    if not _SAFE_FILENAME_PATTERN.match(candidate):
        raise AttachmentProtocolError("file_name contains unsupported characters")
    return candidate

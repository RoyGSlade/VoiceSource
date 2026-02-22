"""Phase 7 quarantine vault and safe-preview policy controls."""

from __future__ import annotations

import hashlib
import io
import time
import zipfile
from dataclasses import dataclass
from typing import Any


class QuarantineError(ValueError):
    """Raised when quarantine state or safety policy is violated."""


@dataclass
class QuarantineItem:
    attachment_id: str
    file_name: str
    media_class: str
    expected_sha256: str
    state: str
    ciphertext: bytes
    created_at_unix: int
    updated_at_unix: int
    exported_path: str | None = None

    def to_payload(self) -> dict[str, Any]:
        return {
            "attachment_id": self.attachment_id,
            "file_name": self.file_name,
            "media_class": self.media_class,
            "state": self.state,
            "created_at_unix": self.created_at_unix,
            "updated_at_unix": self.updated_at_unix,
            "exported_path": self.exported_path,
        }


class QuarantineVault:
    """Quarantine-first attachment lifecycle with memory-only preview transforms."""

    _STATE_ORDER = (
        "offered",
        "accepted",
        "transferred",
        "verified",
        "previewable",
        "exported",
    )

    def __init__(self) -> None:
        self._items: dict[str, QuarantineItem] = {}
        self._audit_log: list[dict[str, Any]] = []

    def offer(
        self,
        *,
        attachment_id: str,
        file_name: str,
        media_class: str,
        expected_sha256: str,
    ) -> QuarantineItem:
        attachment_id = attachment_id.strip()
        file_name = file_name.strip()
        media_class = media_class.strip().lower()
        expected_sha256 = expected_sha256.strip().lower()
        if not attachment_id or not file_name:
            raise QuarantineError("attachment_id and file_name must be non-empty")
        if len(expected_sha256) != 64 or not all(ch in "0123456789abcdef" for ch in expected_sha256):
            raise QuarantineError("expected_sha256 must be 64 lowercase hex characters")
        if media_class not in {"image", "text", "archive", "binary", "executable"}:
            raise QuarantineError("unsupported media_class")
        if attachment_id in self._items:
            raise QuarantineError(f"duplicate attachment_id `{attachment_id}`")

        now_unix = int(time.time())
        item = QuarantineItem(
            attachment_id=attachment_id,
            file_name=file_name,
            media_class=media_class,
            expected_sha256=expected_sha256,
            state="offered",
            ciphertext=b"",
            created_at_unix=now_unix,
            updated_at_unix=now_unix,
        )
        self._items[attachment_id] = item
        self._record_audit("offered", item)
        return item

    def accept(self, *, attachment_id: str) -> QuarantineItem:
        item = self._require_item(attachment_id)
        self._transition(item, expected="offered", next_state="accepted")
        return item

    def transfer_ciphertext(self, *, attachment_id: str, ciphertext: bytes) -> QuarantineItem:
        item = self._require_item(attachment_id)
        if not isinstance(ciphertext, (bytes, bytearray)) or not ciphertext:
            raise QuarantineError("ciphertext must be non-empty bytes")
        self._transition(item, expected="accepted", next_state="transferred")
        item.ciphertext = bytes(ciphertext)
        return item

    def verify(self, *, attachment_id: str) -> QuarantineItem:
        item = self._require_item(attachment_id)
        if item.state != "transferred":
            raise QuarantineError(f"verify is invalid from state `{item.state}`")
        digest = hashlib.sha256(item.ciphertext).hexdigest()
        if digest != item.expected_sha256:
            raise QuarantineError("integrity mismatch")
        item.state = "verified"
        item.updated_at_unix = int(time.time())
        self._record_audit("verified", item)
        item.state = "previewable"
        item.updated_at_unix = int(time.time())
        self._record_audit("previewable", item)
        return item

    def preview(self, *, attachment_id: str) -> dict[str, Any]:
        item = self._require_item(attachment_id)
        if item.state != "previewable":
            raise QuarantineError(f"preview is invalid from state `{item.state}`")
        if item.media_class == "executable":
            return {
                "kind": "metadata_only",
                "memory_only": True,
                "reason": "executables are never previewed",
            }
        if item.media_class == "text":
            raw = item.ciphertext[:2048]
            return {
                "kind": "text",
                "memory_only": True,
                "text": raw.decode("utf-8", errors="replace"),
                "truncated": len(item.ciphertext) > 2048,
            }
        if item.media_class == "archive":
            return {
                "kind": "zip_manifest",
                "memory_only": True,
                "entries": self._zip_manifest(item.ciphertext),
            }
        if item.media_class == "image":
            return {
                "kind": "image_metadata",
                "memory_only": True,
                "bytes": len(item.ciphertext),
                "format": self._detect_image_format(item.ciphertext),
            }
        return {
            "kind": "metadata_only",
            "memory_only": True,
            "reason": "binary preview disabled",
        }

    def export(self, *, attachment_id: str, destination_path: str) -> QuarantineItem:
        item = self._require_item(attachment_id)
        if item.state != "previewable":
            raise QuarantineError(f"export is invalid from state `{item.state}`")
        destination = destination_path.strip()
        if not destination:
            raise QuarantineError("destination_path must be non-empty")
        item.exported_path = destination
        item.state = "exported"
        item.updated_at_unix = int(time.time())
        self._record_audit("exported", item)
        return item

    def list_items(self) -> list[dict[str, Any]]:
        return [item.to_payload() for item in self._items.values()]

    def metadata_snapshot(self) -> dict[str, Any]:
        state_counts: dict[str, int] = {}
        for item in self._items.values():
            state_counts[item.state] = state_counts.get(item.state, 0) + 1
        return {
            "item_count": len(self._items),
            "states": state_counts,
        }

    def audit_snapshot(self, limit: int = 128) -> list[dict[str, Any]]:
        bounded = max(1, min(1024, int(limit)))
        return list(self._audit_log[-bounded:])

    def _transition(self, item: QuarantineItem, *, expected: str, next_state: str) -> None:
        if item.state != expected:
            raise QuarantineError(
                f"invalid quarantine transition `{item.state}` -> `{next_state}`"
            )
        item.state = next_state
        item.updated_at_unix = int(time.time())
        self._record_audit(next_state, item)

    def _record_audit(self, event: str, item: QuarantineItem) -> None:
        self._audit_log.append(
            {
                "event": event,
                "attachment_id": item.attachment_id,
                "state": item.state,
                "timestamp_unix": int(time.time()),
            }
        )
        if len(self._audit_log) > 2048:
            self._audit_log = self._audit_log[-2048:]

    def _require_item(self, attachment_id: str) -> QuarantineItem:
        key = attachment_id.strip()
        if not key:
            raise QuarantineError("attachment_id must be non-empty")
        item = self._items.get(key)
        if item is None:
            raise QuarantineError(f"unknown attachment `{key}`")
        return item

    @staticmethod
    def _zip_manifest(ciphertext: bytes) -> list[str]:
        with zipfile.ZipFile(io.BytesIO(ciphertext), "r") as archive:
            entries = [name for name in archive.namelist()[:128]]
        if any("/../" in entry or entry.startswith("../") or entry.startswith("/") for entry in entries):
            raise QuarantineError("archive manifest contains unsafe path traversal")
        return entries

    @staticmethod
    def _detect_image_format(ciphertext: bytes) -> str:
        if ciphertext.startswith(b"\x89PNG\r\n\x1a\n"):
            return "png"
        if ciphertext.startswith(b"\xff\xd8\xff"):
            return "jpeg"
        if ciphertext.startswith(b"GIF87a") or ciphertext.startswith(b"GIF89a"):
            return "gif"
        return "unknown"

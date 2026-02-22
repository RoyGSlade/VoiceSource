"""Phase 7 contact notes vault model with sync-default-off policy."""

from __future__ import annotations

import hashlib
import time
from dataclasses import dataclass
from typing import Any


class ContactNotesError(ValueError):
    """Raised when contact-note policy checks fail."""


@dataclass
class ContactNote:
    note_id: str
    contact_id: str
    body_ciphertext: str
    created_at_unix: int
    updated_at_unix: int

    def to_payload(self) -> dict[str, Any]:
        return {
            "note_id": self.note_id,
            "contact_id": self.contact_id,
            "body_ciphertext": self.body_ciphertext,
            "created_at_unix": self.created_at_unix,
            "updated_at_unix": self.updated_at_unix,
        }


class ContactNotesVault:
    """Local notes storage with explicit sync opt-in and redacted telemetry."""

    def __init__(self) -> None:
        self._notes: dict[str, ContactNote] = {}
        self._sync_enabled: dict[str, bool] = {}
        self._audit_log: list[dict[str, Any]] = []

    def upsert_note(self, *, note_id: str, contact_id: str, body_ciphertext: str) -> ContactNote:
        note_id = note_id.strip()
        contact_id = contact_id.strip()
        body_ciphertext = body_ciphertext.strip()
        if not note_id or not contact_id:
            raise ContactNotesError("note_id and contact_id must be non-empty")
        if not body_ciphertext:
            raise ContactNotesError("body_ciphertext must be non-empty")

        now_unix = int(time.time())
        existing = self._notes.get(note_id)
        if existing is None:
            note = ContactNote(
                note_id=note_id,
                contact_id=contact_id,
                body_ciphertext=body_ciphertext,
                created_at_unix=now_unix,
                updated_at_unix=now_unix,
            )
        else:
            note = ContactNote(
                note_id=existing.note_id,
                contact_id=contact_id,
                body_ciphertext=body_ciphertext,
                created_at_unix=existing.created_at_unix,
                updated_at_unix=now_unix,
            )
        self._notes[note_id] = note
        self._record_audit("note_upsert", note.contact_id, note.note_id)
        return note

    def get_note(self, *, note_id: str) -> ContactNote:
        key = note_id.strip()
        note = self._notes.get(key)
        if note is None:
            raise ContactNotesError(f"unknown note `{key}`")
        return note

    def list_notes(self, *, contact_id: str) -> list[ContactNote]:
        contact = contact_id.strip()
        if not contact:
            raise ContactNotesError("contact_id must be non-empty")
        notes = [note for note in self._notes.values() if note.contact_id == contact]
        notes.sort(key=lambda note: note.updated_at_unix, reverse=True)
        return notes

    def set_sync_enabled(self, *, contact_id: str, enabled: bool) -> bool:
        contact = contact_id.strip()
        if not contact:
            raise ContactNotesError("contact_id must be non-empty")
        self._sync_enabled[contact] = bool(enabled)
        self._record_audit("sync_policy_update", contact, "policy")
        return self._sync_enabled[contact]

    def is_sync_enabled(self, *, contact_id: str) -> bool:
        contact = contact_id.strip()
        if not contact:
            raise ContactNotesError("contact_id must be non-empty")
        return self._sync_enabled.get(contact, False)

    def audit_snapshot(self, limit: int = 128) -> list[dict[str, Any]]:
        bounded = max(1, min(1024, int(limit)))
        return list(self._audit_log[-bounded:])

    def metadata_snapshot(self) -> dict[str, Any]:
        contact_ids = {note.contact_id for note in self._notes.values()}
        sync_enabled_contacts = [
            contact_id for contact_id, enabled in self._sync_enabled.items() if enabled
        ]
        return {
            "note_count": len(self._notes),
            "contact_count": len(contact_ids),
            "sync_enabled_contacts": len(sync_enabled_contacts),
        }

    def _record_audit(self, event: str, contact_id: str, note_id: str) -> None:
        self._audit_log.append(
            {
                "event": event,
                "contact_ref": _redact_value(contact_id),
                "note_ref": _redact_value(note_id),
                "timestamp_unix": int(time.time()),
            }
        )
        if len(self._audit_log) > 2048:
            self._audit_log = self._audit_log[-2048:]


def _redact_value(value: str) -> str:
    normalized = value.strip().encode("utf-8")
    digest = hashlib.blake2s(normalized, digest_size=8).hexdigest()
    return f"ref:{digest}"

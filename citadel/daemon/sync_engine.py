"""Resumable sync engine for Phase 5 reconnect and long-partition recovery."""

from __future__ import annotations

import hashlib
import json
from dataclasses import dataclass
from datetime import datetime, timezone
from typing import Any, Callable


class SyncEngineError(RuntimeError):
    """Base sync engine error."""


class SyncThreadNotFound(SyncEngineError):
    """Raised when a thread has no events yet."""


class SyncCheckpointInvalid(SyncEngineError):
    """Raised when a checkpoint acknowledgement is invalid."""


@dataclass(frozen=True)
class SyncEvent:
    thread_id: str
    sequence_id: int
    event_id: str
    payload: dict[str, Any]
    created_at_unix: int

    def to_payload(self) -> dict[str, Any]:
        return {
            "thread_id": self.thread_id,
            "sequence_id": self.sequence_id,
            "event_id": self.event_id,
            "payload": dict(self.payload),
            "created_at_unix": self.created_at_unix,
        }


@dataclass(frozen=True)
class SyncCheckpoint:
    device_id: str
    thread_id: str
    sequence_id: int
    updated_at_unix: int

    def to_payload(self) -> dict[str, Any]:
        return {
            "device_id": self.device_id,
            "thread_id": self.thread_id,
            "sequence_id": self.sequence_id,
            "updated_at_unix": self.updated_at_unix,
        }


@dataclass
class _ThreadState:
    next_sequence_id: int
    events: list[SyncEvent]
    event_index_by_id: dict[str, int]


class SyncEngine:
    """Deterministic monotonic event log with per-device checkpoints."""

    def __init__(
        self,
        *,
        now_provider: Callable[[], datetime] | None = None,
    ) -> None:
        self._now_provider = now_provider or (lambda: datetime.now(timezone.utc))
        self._threads: dict[str, _ThreadState] = {}
        self._checkpoints: dict[tuple[str, str], SyncCheckpoint] = {}

    def append_event(
        self,
        *,
        thread_id: str,
        event_id: str,
        payload: dict[str, Any] | None = None,
    ) -> SyncEvent:
        normalized_thread_id = thread_id.strip()
        normalized_event_id = event_id.strip()
        if not normalized_thread_id:
            raise SyncEngineError("thread_id must be non-empty")
        if not normalized_event_id:
            raise SyncEngineError("event_id must be non-empty")
        payload_map = dict(payload or {})
        _assert_json_safe(payload_map, path="payload")

        thread = self._threads.get(normalized_thread_id)
        if thread is None:
            thread = _ThreadState(
                next_sequence_id=1,
                events=[],
                event_index_by_id={},
            )
            self._threads[normalized_thread_id] = thread

        existing_index = thread.event_index_by_id.get(normalized_event_id)
        if existing_index is not None:
            return thread.events[existing_index]

        sequence_id = thread.next_sequence_id
        thread.next_sequence_id += 1
        event = SyncEvent(
            thread_id=normalized_thread_id,
            sequence_id=sequence_id,
            event_id=normalized_event_id,
            payload=payload_map,
            created_at_unix=self._now_unix(),
        )
        thread.event_index_by_id[normalized_event_id] = len(thread.events)
        thread.events.append(event)
        return event

    def pull_events(
        self,
        *,
        thread_id: str,
        from_sequence_id: int,
        max_events: int = 128,
    ) -> tuple[list[SyncEvent], bool]:
        normalized_thread_id = thread_id.strip()
        if not normalized_thread_id:
            raise SyncEngineError("thread_id must be non-empty")
        if from_sequence_id <= 0:
            raise SyncEngineError("from_sequence_id must be positive")
        if max_events <= 0:
            raise SyncEngineError("max_events must be positive")

        thread = self._threads.get(normalized_thread_id)
        if thread is None:
            return ([], False)

        candidates = [
            event for event in thread.events if event.sequence_id >= from_sequence_id
        ]
        limited = candidates[:max_events]
        has_more = len(candidates) > len(limited)
        return (limited, has_more)

    def ack_checkpoint(
        self,
        *,
        device_id: str,
        thread_id: str,
        sequence_id: int,
    ) -> SyncCheckpoint:
        normalized_device_id = device_id.strip()
        normalized_thread_id = thread_id.strip()
        if not normalized_device_id:
            raise SyncEngineError("device_id must be non-empty")
        if not normalized_thread_id:
            raise SyncEngineError("thread_id must be non-empty")
        if sequence_id < 0:
            raise SyncEngineError("sequence_id must be zero or positive")

        latest = self.latest_sequence_id(thread_id=normalized_thread_id)
        if sequence_id > latest:
            raise SyncCheckpointInvalid(
                f"checkpoint sequence `{sequence_id}` exceeds latest `{latest}`"
            )

        checkpoint = SyncCheckpoint(
            device_id=normalized_device_id,
            thread_id=normalized_thread_id,
            sequence_id=sequence_id,
            updated_at_unix=self._now_unix(),
        )
        self._checkpoints[(normalized_device_id, normalized_thread_id)] = checkpoint
        return checkpoint

    def checkpoint_for(self, *, device_id: str, thread_id: str) -> int:
        normalized_device_id = device_id.strip()
        normalized_thread_id = thread_id.strip()
        checkpoint = self._checkpoints.get((normalized_device_id, normalized_thread_id))
        if checkpoint is None:
            return 0
        return checkpoint.sequence_id

    def latest_sequence_id(self, *, thread_id: str) -> int:
        normalized_thread_id = thread_id.strip()
        thread = self._threads.get(normalized_thread_id)
        if thread is None or not thread.events:
            return 0
        return thread.events[-1].sequence_id

    def state_hash(self, *, thread_id: str) -> str:
        normalized_thread_id = thread_id.strip()
        thread = self._threads.get(normalized_thread_id)
        if thread is None:
            return hashlib.sha256(b"").hexdigest()
        payload = [
            {
                "sequence_id": event.sequence_id,
                "event_id": event.event_id,
                "payload": event.payload,
            }
            for event in thread.events
        ]
        encoded = json.dumps(payload, sort_keys=True, separators=(",", ":")).encode(
            "utf-8"
        )
        return hashlib.sha256(encoded).hexdigest()

    def snapshot(self) -> dict[str, Any]:
        threads = []
        for thread_id, thread in sorted(self._threads.items()):
            threads.append(
                {
                    "thread_id": thread_id,
                    "latest_sequence_id": self.latest_sequence_id(thread_id=thread_id),
                    "event_count": len(thread.events),
                    "state_hash": self.state_hash(thread_id=thread_id),
                }
            )
        checkpoints = [
            checkpoint.to_payload()
            for _, checkpoint in sorted(self._checkpoints.items(), key=lambda item: item[0])
        ]
        return {
            "threads": threads,
            "checkpoints": checkpoints,
        }

    def _now_unix(self) -> int:
        return int(self._now_provider().timestamp())


def _assert_json_safe(value: Any, path: str) -> None:
    if value is None or isinstance(value, (str, int, float, bool)):
        return
    if isinstance(value, (bytes, bytearray, memoryview)):
        raise SyncEngineError(
            f"{path} contains binary payload; media bytes must remain inside Rust core"
        )
    if isinstance(value, list):
        for idx, item in enumerate(value):
            _assert_json_safe(item, path=f"{path}[{idx}]")
        return
    if isinstance(value, dict):
        for key, item in value.items():
            if not isinstance(key, str):
                raise SyncEngineError(f"{path} contains non-string key")
            _assert_json_safe(item, path=f"{path}.{key}")
        return
    raise SyncEngineError(f"{path} contains unsupported type `{type(value).__name__}`")

"""Phase 7 single-instance enforcement helpers."""

from __future__ import annotations

import os
from dataclasses import dataclass
from pathlib import Path
from typing import Any

if os.name == "nt":
    import msvcrt  # type: ignore[attr-defined]
else:
    import fcntl  # type: ignore[attr-defined]


class InstanceLockError(RuntimeError):
    """Raised when single-instance lock acquisition fails."""


@dataclass
class InstanceLock:
    lock_path: Path
    _handle: Any | None = None
    _acquired: bool = False

    def acquire(self) -> None:
        if self._acquired:
            return
        self.lock_path.parent.mkdir(parents=True, exist_ok=True)
        handle = self.lock_path.open("a+", encoding="utf-8")
        try:
            if os.name == "nt":
                handle.seek(0)
                handle.write("voicesource-instance-lock\n")
                handle.flush()
                handle.seek(0)
                try:
                    msvcrt.locking(handle.fileno(), msvcrt.LK_NBLCK, 1)
                except OSError as exc:
                    raise InstanceLockError(
                        f"single-instance lock already held at `{self.lock_path}`"
                    ) from exc
            else:
                try:
                    fcntl.flock(handle.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
                except OSError as exc:
                    raise InstanceLockError(
                        f"single-instance lock already held at `{self.lock_path}`"
                    ) from exc
            self._handle = handle
            self._acquired = True
        except Exception:
            handle.close()
            raise

    def release(self) -> None:
        if not self._acquired:
            return
        assert self._handle is not None
        handle = self._handle
        try:
            if os.name == "nt":
                handle.seek(0)
                try:
                    msvcrt.locking(handle.fileno(), msvcrt.LK_UNLCK, 1)
                except OSError:
                    pass
            else:
                try:
                    fcntl.flock(handle.fileno(), fcntl.LOCK_UN)
                except OSError:
                    pass
        finally:
            handle.close()
            self._handle = None
            self._acquired = False

    @property
    def acquired(self) -> bool:
        return self._acquired

    def __enter__(self) -> "InstanceLock":
        self.acquire()
        return self

    def __exit__(self, exc_type, exc, tb) -> None:  # type: ignore[no-untyped-def]
        self.release()

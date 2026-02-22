"""PyO3 bridge adapters for Citadel daemon security decisions."""

from __future__ import annotations

import importlib
from dataclasses import dataclass
from types import ModuleType
from typing import Any, Protocol

from citadel.daemon.ws_api import DaemonCommand


class RustBridgeUnavailableError(RuntimeError):
    """Raised when the PyO3 bridge module cannot be loaded."""


class RustSecurityBridge(Protocol):
    """Security-decision interface. Python orchestrates, Rust decides."""

    def evaluate_session_trust(
        self, session_id: str, node_id: str, fingerprint: str
    ) -> bool: ...

    def issue_capability(self, session_id: str, scope: str) -> str: ...

    def validate_capability(self, token: str, scope: str) -> bool: ...

    def execute_command(self, command: DaemonCommand) -> dict[str, Any]: ...


@dataclass
class PyO3RustSecurityBridge:
    """Adapter over a live PyO3 module export surface."""

    _module: ModuleType

    def __post_init__(self) -> None:
        self._eval_trust = _resolve_callable(
            self._module,
            "evaluate_session_trust",
            "citadel_evaluate_session_trust",
        )
        self._issue_capability = _resolve_callable(
            self._module,
            "issue_capability",
            "citadel_issue_capability",
        )
        self._validate_capability = _resolve_callable(
            self._module,
            "validate_capability",
            "citadel_validate_capability",
        )
        self._execute_command = _resolve_callable(
            self._module,
            "execute_citadel_command",
            "citadel_execute_command",
        )

    def evaluate_session_trust(
        self, session_id: str, node_id: str, fingerprint: str
    ) -> bool:
        result = self._eval_trust(session_id=session_id, node_id=node_id, fingerprint=fingerprint)
        return _coerce_bool(result, "evaluate_session_trust")

    def issue_capability(self, session_id: str, scope: str) -> str:
        result = self._issue_capability(session_id=session_id, scope=scope)
        return _coerce_str(result, "issue_capability")

    def validate_capability(self, token: str, scope: str) -> bool:
        result = self._validate_capability(token=token, scope=scope)
        return _coerce_bool(result, "validate_capability")

    def execute_command(self, command: DaemonCommand) -> dict[str, Any]:
        result = self._execute_command(
            command=command.command,
            request_id=command.request_id,
            args=dict(command.args),
            capability_token=command.capability_token,
        )
        return _coerce_mapping(result, "execute_citadel_command")


class InMemoryRustSecurityBridge:
    """Deterministic bridge used by local daemon tests and fallback mode."""

    def __init__(self, trusted_fingerprints: set[str] | None = None) -> None:
        self._trusted_fingerprints = set(trusted_fingerprints or set())
        self._capabilities: dict[str, tuple[str, str]] = {}

    def evaluate_session_trust(
        self, session_id: str, node_id: str, fingerprint: str
    ) -> bool:
        del session_id, node_id
        return fingerprint in self._trusted_fingerprints

    def issue_capability(self, session_id: str, scope: str) -> str:
        token = f"cap::{session_id}::{scope}::{len(self._capabilities)}"
        self._capabilities[token] = (session_id, scope)
        return token

    def validate_capability(self, token: str, scope: str) -> bool:
        stored = self._capabilities.get(token)
        return stored is not None and stored[1] == scope

    def execute_command(self, command: DaemonCommand) -> dict[str, Any]:
        return {
            "security_boundary": "rust",
            "handled_command": command.command,
            "arg_count": len(command.args),
        }


def build_rust_security_bridge(
    *,
    module_name: str = "libvoicesource_core",
    allow_fallback: bool = False,
    fallback_trusted_fingerprints: set[str] | None = None,
) -> RustSecurityBridge:
    """Build a Rust security bridge using PyO3 extension module wiring."""

    try:
        module = importlib.import_module(module_name)
    except ModuleNotFoundError as exc:
        if allow_fallback:
            return InMemoryRustSecurityBridge(
                trusted_fingerprints=fallback_trusted_fingerprints
            )
        raise RustBridgeUnavailableError(
            f"PyO3 module `{module_name}` is unavailable"
        ) from exc

    return PyO3RustSecurityBridge(module)


def _resolve_callable(module: ModuleType, *names: str):
    for name in names:
        candidate = getattr(module, name, None)
        if callable(candidate):
            return candidate
    joined = ", ".join(names)
    raise RustBridgeUnavailableError(
        f"PyO3 module `{module.__name__}` missing callable exports: {joined}"
    )


def _coerce_bool(value: Any, source: str) -> bool:
    if isinstance(value, bool):
        return value
    raise RustBridgeUnavailableError(
        f"PyO3 export `{source}` returned non-bool type `{type(value).__name__}`"
    )


def _coerce_str(value: Any, source: str) -> str:
    if isinstance(value, str) and value.strip():
        return value
    raise RustBridgeUnavailableError(
        f"PyO3 export `{source}` returned non-string or empty token value"
    )


def _coerce_mapping(value: Any, source: str) -> dict[str, Any]:
    if isinstance(value, dict):
        return dict(value)
    raise RustBridgeUnavailableError(
        f"PyO3 export `{source}` returned non-dict type `{type(value).__name__}`"
    )

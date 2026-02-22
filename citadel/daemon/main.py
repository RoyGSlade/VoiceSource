"""Citadel daemon security broker for Step 2.1 execution start."""

from __future__ import annotations

import os
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Callable, Mapping

from citadel.daemon.anti_abuse import (
    AntiAbuseError,
    HandshakeThrottle,
    InviteEconomicsPolicy,
)
from citadel.daemon.attachments import AttachmentProtocol, AttachmentProtocolError
from citadel.daemon.audio_commands import AudioCommandError, AudioCommandMapper
from citadel.daemon.allowlist import (
    DeviceAllowlist,
    DeviceAllowlistError,
    DeviceAllowlistNotFound,
)
from citadel.daemon.certs import DeviceCertificateError, DeviceCertificateRegistry
from citadel.daemon.duress import (
    DuressConfigurationError,
    DuressController,
    DuressInvalidPin,
    DuressLockedOut,
    DuressPolicy,
)
from citadel.daemon.pake import (
    PairingPakeError,
    PairingPakeManager,
    PairingPakeProofInvalid,
    PairingPakeSessionConflict,
    PairingPakeSessionCompleted,
    PairingPakeSessionExpired,
    PairingPakeSessionNotFound,
)
from citadel.daemon.pairing_ticket import (
    PairingTicketConsumed,
    PairingTicketError,
    PairingTicketExpired,
    PairingTicketFingerprintMismatch,
    PairingTicketNotFound,
    PairingTicketRegistry,
)
from citadel.daemon.preflight import assert_startup_preflight
from citadel.daemon.revoke import DeviceRevocationCoordinator, DeviceRevocationError
from citadel.daemon.contact_notes import ContactNotesError, ContactNotesVault
from citadel.daemon.hub_leasing import HubLeaseRegistry, HubLeasingError
from citadel.daemon.instance_lock import InstanceLock, InstanceLockError
from citadel.daemon.quarantine import QuarantineError, QuarantineVault
from citadel.daemon.sync_engine import (
    SyncCheckpointInvalid,
    SyncEngine,
    SyncEngineError,
)
from citadel.daemon.ws_api import (
    DaemonCommand,
    build_success_event,
    decode_command_envelope,
    parse_command,
)
from citadel.daemon.rust_bridge import (
    RustSecurityBridge,
    build_rust_security_bridge,
)
from citadel.storage.sqlcipher.vault import SqlCipherVaultPolicy, VaultPolicyError

_DEFAULT_IPC_TRANSPORT = "named_pipe"
_DEFAULT_IPC_PEER_ID = "local-process"
_DEFAULT_SANDBOX_PROFILE = "restricted"
_DEFAULT_FORBIDDEN_KEY_ENV_VARS = frozenset(
    {
        "VOICESOURCE_SQLCIPHER_KEY",
        "VOICESOURCE_VAULT_KEY",
        "SQLCIPHER_KEY",
        "CITADEL_VAULT_KEY",
    }
)
_DEFAULT_FORBIDDEN_DEBUG_ENV_VARS = frozenset(
    {
        "PYTHONINSPECT",
        "PYTHONBREAKPOINT",
        "CITADEL_DEBUG_BYPASS",
    }
)


class DaemonError(RuntimeError):
    """Base daemon runtime error."""


class DaemonNotRunningError(DaemonError):
    """Raised when command flow is attempted while daemon is stopped."""


class VaultLockedError(DaemonError):
    """Raised when vault unlock policy is violated."""


class SessionTrustError(DaemonError):
    """Raised when trust checks reject a session."""


class CapabilityError(DaemonError):
    """Raised when capability checks fail."""


class IpcPolicyError(DaemonError):
    """Raised when IPC exposure/sandbox policy checks fail."""


class RuntimePolicyError(DaemonError):
    """Raised when daemon runtime lock-down checks fail."""


@dataclass(frozen=True)
class IpcSecurityContext:
    transport: str = _DEFAULT_IPC_TRANSPORT
    peer_id: str = _DEFAULT_IPC_PEER_ID
    sandbox_profile: str = _DEFAULT_SANDBOX_PROFILE


@dataclass(frozen=True)
class DaemonHardeningPolicy:
    allowed_transports: frozenset[str] = frozenset({"named_pipe", "unix_socket"})
    allowed_peer_ids: frozenset[str] = frozenset({"local-process"})
    allowed_sandbox_profiles: frozenset[str] = frozenset({"restricted", "appcontainer"})
    max_frame_bytes: int = 65_536
    forbidden_key_env_vars: frozenset[str] = _DEFAULT_FORBIDDEN_KEY_ENV_VARS
    forbidden_debug_env_vars: frozenset[str] = _DEFAULT_FORBIDDEN_DEBUG_ENV_VARS


@dataclass(frozen=True)
class SessionContext:
    session_id: str
    node_id: str
    fingerprint: str
    trusted: bool
    bound_peer_id: str
    device_id: str | None = None
    certificate_serial: str | None = None


@dataclass(frozen=True)
class PairingSecurityPolicy:
    max_failed_attempts: int = 3
    lockout_seconds: int = 120


class CitadelDaemon:
    """Local command daemon with strict vault and capability controls."""

    _SENSITIVE_COMMAND_SCOPES = {
        "quarantine.release": "quarantine:release",
        "vault.export": "vault:export",
        "hub.lease.request": "hub:lease",
        "hub.lease.renew": "hub:lease",
        "hub.lease.release": "hub:lease",
    }

    def __init__(
        self,
        rust_bridge: RustSecurityBridge,
        vault_policy: SqlCipherVaultPolicy | None = None,
        hardening_policy: DaemonHardeningPolicy | None = None,
        environment: Mapping[str, str] | None = None,
        pairing_registry: PairingTicketRegistry | None = None,
        pairing_pake: PairingPakeManager | None = None,
        device_certificates: DeviceCertificateRegistry | None = None,
        device_allowlist: DeviceAllowlist | None = None,
        revocation_coordinator: DeviceRevocationCoordinator | None = None,
        pairing_security_policy: PairingSecurityPolicy | None = None,
        sync_engine: SyncEngine | None = None,
        duress_controller: DuressController | None = None,
    ) -> None:
        self._rust_bridge = rust_bridge
        self.vault_policy = vault_policy or SqlCipherVaultPolicy()
        self._hardening_policy = hardening_policy or DaemonHardeningPolicy()
        self._environment = dict(environment if environment is not None else os.environ)
        self._pairing_registry = pairing_registry or PairingTicketRegistry()
        self._pairing_pake = pairing_pake or PairingPakeManager()
        self._device_certificates = device_certificates or DeviceCertificateRegistry()
        self._device_allowlist = device_allowlist or DeviceAllowlist()
        self._revocation_coordinator = revocation_coordinator or DeviceRevocationCoordinator()
        self._pairing_security_policy = pairing_security_policy or PairingSecurityPolicy()
        self._sync_engine = sync_engine or SyncEngine()
        self._duress = duress_controller or DuressController(policy=DuressPolicy())
        self._audio_mapper = AudioCommandMapper()
        self._attachment_protocol = AttachmentProtocol()
        self._quarantine_vault = QuarantineVault()
        self._notes_vault = ContactNotesVault()
        self._hub_leases = HubLeaseRegistry()
        self._invite_economics = InviteEconomicsPolicy()
        self._handshake_throttle = HandshakeThrottle()
        self._instance_lock_enabled = (
            self._environment.get("CITADEL_DISABLE_INSTANCE_LOCK", "").strip() != "1"
        )
        lock_path = Path(
            self._environment.get(
                "CITADEL_INSTANCE_LOCK_PATH",
                str(Path("build") / "citadel" / "instance.lock"),
            )
        ).resolve()
        self._instance_lock = InstanceLock(lock_path=lock_path)
        self._trust_audit_log: list[dict[str, Any]] = []
        self._line_health_state = "offline"
        self._line_health_history: list[dict[str, Any]] = []
        self._suspended_by_os = False
        self._resync_pending = False
        self._pairing_failure_counts: dict[str, int] = {}
        self._pairing_lockouts_until: dict[str, int] = {}
        self._pairing_last_failure_reason: dict[str, str] = {}
        self._pake_session_actor: dict[str, str] = {}
        self._running = False
        self._sessions: dict[str, SessionContext] = {}
        self._record_line_health_event(source="daemon_init")

    @property
    def is_running(self) -> bool:
        return self._running

    def start(
        self,
        *,
        unlock_secret: str | None = None,
        interactive_unlock: Callable[[], str] | None = None,
    ) -> None:
        if self._running:
            return

        resolved_secret = unlock_secret
        if resolved_secret is None and interactive_unlock is not None:
            resolved_secret = interactive_unlock()
        if resolved_secret is None:
            raise VaultLockedError(
                "interactive unlock required before daemon command flow starts"
            )
        self._enforce_runtime_lockdown_policy()

        try:
            self.vault_policy.unlock(resolved_secret, environment=self._environment)
        except VaultPolicyError as exc:
            raise VaultLockedError(str(exc)) from exc
        if self._instance_lock_enabled:
            try:
                self._instance_lock.acquire()
            except InstanceLockError as exc:
                self.vault_policy.lock()
                raise RuntimePolicyError(str(exc)) from exc
        self._running = True

    def stop(self) -> None:
        if not self._running:
            return

        self._running = False
        if self._instance_lock_enabled:
            self._instance_lock.release()
        self.vault_policy.lock()
        self._sessions.clear()

    def register_session(
        self,
        *,
        session_id: str,
        node_id: str,
        fingerprint: str,
        device_id: str | None = None,
        certificate_serial: str | None = None,
        ipc_context: IpcSecurityContext | None = None,
    ) -> SessionContext:
        self._assert_running()
        resolved_ipc_context = self._resolve_ipc_context(ipc_context)
        self._enforce_ipc_context_policy(resolved_ipc_context)
        normalized_device_id = (
            None if device_id is None or not device_id.strip() else device_id.strip()
        )
        normalized_certificate_serial = (
            None
            if certificate_serial is None or not certificate_serial.strip()
            else certificate_serial.strip()
        )
        trusted = self._rust_bridge.evaluate_session_trust(
            session_id=session_id, node_id=node_id, fingerprint=fingerprint
        )
        context = SessionContext(
            session_id=session_id,
            node_id=node_id,
            fingerprint=fingerprint,
            trusted=trusted,
            bound_peer_id=resolved_ipc_context.peer_id,
            device_id=normalized_device_id,
            certificate_serial=normalized_certificate_serial,
        )
        self._sessions[session_id] = context
        return context

    def mint_capability(self, *, session_id: str, scope: str) -> str:
        self._assert_running()
        session = self._require_session(session_id)
        if not session.trusted:
            raise SessionTrustError(
                f"session `{session_id}` is untrusted and cannot mint `{scope}` capability"
            )
        return self._rust_bridge.issue_capability(session_id=session_id, scope=scope)

    def execute_ws_command(
        self,
        *,
        session_id: str,
        payload: Mapping[str, Any],
        ipc_context: IpcSecurityContext | None = None,
    ) -> dict[str, Any]:
        resolved_ipc_context = self._resolve_ipc_context(ipc_context)
        self._enforce_ipc_context_policy(resolved_ipc_context)
        command = parse_command(payload)
        return self._execute_validated_command(
            session_id=session_id,
            command=command,
            ipc_context=resolved_ipc_context,
        )

    def execute_ws_frame(
        self,
        *,
        session_id: str,
        wire_bytes: bytes | bytearray | memoryview,
        ipc_context: IpcSecurityContext | None = None,
    ) -> dict[str, Any]:
        resolved_ipc_context = self._resolve_ipc_context(ipc_context)
        self._enforce_ipc_context_policy(resolved_ipc_context)
        self._enforce_ipc_frame_size_policy(wire_bytes)
        command = decode_command_envelope(wire_bytes)
        return self._execute_validated_command(
            session_id=session_id,
            command=command,
            ipc_context=resolved_ipc_context,
        )

    def _execute_validated_command(
        self,
        *,
        session_id: str,
        command: DaemonCommand,
        ipc_context: IpcSecurityContext,
    ) -> dict[str, Any]:
        self._assert_running()
        if not self.vault_policy.is_unlocked:
            raise VaultLockedError("vault must be unlocked for command execution")

        session = self._require_session(session_id)
        self._enforce_session_binding(session=session, ipc_context=ipc_context)
        self._enforce_capability_policy(session=session, command=command)

        duress_event = self._execute_duress_command(
            session=session,
            command=command,
        )
        if duress_event is not None:
            return duress_event

        if not self._duress.is_command_allowed(command.command):
            return {
                "request_id": command.request_id,
                "status": "error",
                "data": {
                    "reason": "duress_decoy_mode_active",
                    "duress": self._duress.status_snapshot(),
                },
            }

        runtime_event = self._execute_runtime_command(
            session=session,
            command=command,
        )
        if runtime_event is not None:
            return runtime_event

        audio_event = self._execute_audio_command(
            session=session,
            command=command,
        )
        if audio_event is not None:
            return audio_event

        attachment_event = self._execute_attachment_command(
            session=session,
            command=command,
        )
        if attachment_event is not None:
            return attachment_event

        notes_event = self._execute_notes_command(
            session=session,
            command=command,
        )
        if notes_event is not None:
            return notes_event

        anti_abuse_event = self._execute_anti_abuse_command(
            session=session,
            command=command,
        )
        if anti_abuse_event is not None:
            return anti_abuse_event

        hub_event = self._execute_hub_lease_command(
            session=session,
            command=command,
        )
        if hub_event is not None:
            return hub_event

        pairing_event = self._execute_pairing_ticket_command(
            session=session,
            command=command,
        )
        if pairing_event is not None:
            return pairing_event

        pairing_trust_event = self._execute_pairing_trust_command(
            session=session,
            command=command,
        )
        if pairing_trust_event is not None:
            return pairing_trust_event

        pairing_revoke_event = self._execute_pairing_revocation_command(
            session=session,
            command=command,
        )
        if pairing_revoke_event is not None:
            return pairing_revoke_event

        result = self._rust_bridge.execute_command(command)
        event = build_success_event(request_id=command.request_id, data=result)
        return event.to_payload()

    def _execute_runtime_command(
        self,
        *,
        session: SessionContext,
        command: DaemonCommand,
    ) -> dict[str, Any] | None:
        runtime_commands = {
            "daemon.status",
            "citadel.sync_state",
            "line_health.snapshot",
            "sync.enqueue_event",
            "sync.pull_events",
            "sync.ack_checkpoint",
            "sync.status",
            "sync.state_hash",
        }
        if command.command not in runtime_commands:
            return None

        if not session.trusted:
            raise SessionTrustError(
                f"session `{session.session_id}` is untrusted for `{command.command}`"
            )

        if command.command == "daemon.status":
            return build_success_event(
                request_id=command.request_id,
                data={
                    "vault_unlocked": self.vault_policy.is_unlocked,
                    "line_health": self._line_health_state,
                    "line_health_ux": self._line_health_ux_state(),
                    "suspended_by_os": self._suspended_by_os,
                    "resync_pending": self._resync_pending,
                    "devices": self._device_allowlist.snapshot().get("entries", []),
                    "line_health_history": list(self._line_health_history),
                    "sync": self._sync_engine.snapshot(),
                    "duress": self._duress.status_snapshot(),
                    "audio": self._audio_mapper.state_snapshot(),
                    "attachments": self._attachment_protocol.snapshot(),
                    "quarantine": self._quarantine_vault.metadata_snapshot(),
                    "notes": self._notes_vault.metadata_snapshot(),
                    "anti_abuse": self._invite_economics.snapshot(),
                    "hub": self._hub_leases.snapshot(),
                    "single_instance": {
                        "lock_path": str(self._instance_lock.lock_path),
                        "acquired": self._instance_lock.acquired,
                    },
                },
            ).to_payload()

        if command.command == "line_health.snapshot":
            return build_success_event(
                request_id=command.request_id,
                data={
                    "line_health": self._line_health_state,
                    "line_health_ux": self._line_health_ux_state(),
                    "suspended_by_os": self._suspended_by_os,
                    "resync_pending": self._resync_pending,
                    "events": list(self._line_health_history),
                },
            ).to_payload()

        if command.command == "citadel.sync_state":
            line_health = str(command.args.get("line_health", "")).strip().lower()
            if line_health not in {
                "online",
                "degraded",
                "offline",
                "suspended_by_os",
                "resync_pending",
            }:
                return {
                    "request_id": command.request_id,
                    "status": "error",
                    "data": {"reason": "invalid_line_health"},
                }
            tunnel_healthy = bool(command.args.get("tunnel_healthy", False))
            if line_health == "suspended_by_os":
                self._line_health_state = "degraded"
                self._suspended_by_os = True
                self._resync_pending = True
            elif line_health == "resync_pending":
                self._line_health_state = "degraded"
                self._suspended_by_os = False
                self._resync_pending = True
            else:
                self._line_health_state = line_health
                self._suspended_by_os = False
                self._resync_pending = line_health != "online" and not tunnel_healthy
            self._record_line_health_event(source="citadel_sync_state")
            return build_success_event(
                request_id=command.request_id,
                data={
                    "line_health": self._line_health_state,
                    "line_health_ux": self._line_health_ux_state(),
                    "tunnel_healthy": tunnel_healthy,
                    "suspended_by_os": self._suspended_by_os,
                    "resync_pending": self._resync_pending,
                },
            ).to_payload()

        try:
            if command.command == "sync.enqueue_event":
                thread_id = str(command.args.get("thread_id", "")).strip()
                event_id = str(command.args.get("event_id", "")).strip()
                payload = command.args.get("payload")
                payload_map: dict[str, Any] = {}
                if isinstance(payload, Mapping):
                    payload_map = dict(payload)
                elif payload is not None:
                    return {
                        "request_id": command.request_id,
                        "status": "error",
                        "data": {"reason": "invalid_sync_payload"},
                    }
                event = self._sync_engine.append_event(
                    thread_id=thread_id,
                    event_id=event_id,
                    payload=payload_map,
                )
                self._resync_pending = True
                self._record_line_health_event(source="sync_enqueue_event")
                return build_success_event(
                    request_id=command.request_id,
                    data={
                        "sync_event": event.to_payload(),
                        "resync_pending": self._resync_pending,
                    },
                ).to_payload()

            if command.command == "sync.pull_events":
                thread_id = str(command.args.get("thread_id", "")).strip()
                from_sequence_id = int(command.args.get("from_sequence_id", 1))
                max_events = int(command.args.get("max_events", 128))
                events, has_more = self._sync_engine.pull_events(
                    thread_id=thread_id,
                    from_sequence_id=from_sequence_id,
                    max_events=max_events,
                )
                return build_success_event(
                    request_id=command.request_id,
                    data={
                        "thread_id": thread_id,
                        "sync_events": [event.to_payload() for event in events],
                        "has_more": has_more,
                        "latest_sequence_id": self._sync_engine.latest_sequence_id(
                            thread_id=thread_id
                        ),
                        "state_hash": self._sync_engine.state_hash(thread_id=thread_id),
                    },
                ).to_payload()

            if command.command == "sync.ack_checkpoint":
                device_id = str(command.args.get("device_id", "")).strip()
                thread_id = str(command.args.get("thread_id", "")).strip()
                sequence_id = int(command.args.get("sequence_id", -1))
                checkpoint = self._sync_engine.ack_checkpoint(
                    device_id=device_id,
                    thread_id=thread_id,
                    sequence_id=sequence_id,
                )
                latest_sequence = self._sync_engine.latest_sequence_id(thread_id=thread_id)
                self._resync_pending = checkpoint.sequence_id < latest_sequence
                self._record_line_health_event(source="sync_ack_checkpoint")
                return build_success_event(
                    request_id=command.request_id,
                    data={
                        "checkpoint": checkpoint.to_payload(),
                        "latest_sequence_id": latest_sequence,
                        "resync_pending": self._resync_pending,
                    },
                ).to_payload()

            if command.command == "sync.state_hash":
                thread_id = str(command.args.get("thread_id", "")).strip()
                return build_success_event(
                    request_id=command.request_id,
                    data={
                        "thread_id": thread_id,
                        "state_hash": self._sync_engine.state_hash(thread_id=thread_id),
                        "latest_sequence_id": self._sync_engine.latest_sequence_id(
                            thread_id=thread_id
                        ),
                    },
                ).to_payload()

            return build_success_event(
                request_id=command.request_id,
                data={"sync": self._sync_engine.snapshot()},
            ).to_payload()
        except (SyncEngineError, SyncCheckpointInvalid) as exc:
            return {
                "request_id": command.request_id,
                "status": "error",
                "data": {"reason": f"sync_error:{exc}"},
            }

    def _execute_audio_command(
        self,
        *,
        session: SessionContext,
        command: DaemonCommand,
    ) -> dict[str, Any] | None:
        supported = {
            "audio.devices.list",
            "audio.devices.select",
            "audio.mute.set",
            "audio.gain.set",
            "audio.gating.set",
            "audio.profile.list",
            "audio.profile.apply",
            "audio.hotkey.bind",
            "audio.test_tone.trigger",
            "audio.state",
            "audio.audit",
        }
        if command.command not in supported:
            return None
        if not session.trusted:
            raise SessionTrustError(
                f"session `{session.session_id}` is untrusted for `{command.command}`"
            )

        if command.command == "audio.audit":
            limit = int(command.args.get("limit", 64))
            return build_success_event(
                request_id=command.request_id,
                data={"audio_audit": self._audio_mapper.audit_snapshot(limit=limit)},
            ).to_payload()
        if command.command == "audio.state":
            return build_success_event(
                request_id=command.request_id,
                data={"audio": self._audio_mapper.state_snapshot()},
            ).to_payload()

        try:
            result = self._audio_mapper.execute(command.command, command.args)
            return build_success_event(
                request_id=command.request_id,
                data={
                    "audio": result.state,
                    "audio_event": result.event,
                },
            ).to_payload()
        except AudioCommandError as exc:
            return {
                "request_id": command.request_id,
                "status": "error",
                "data": {"reason": f"audio_command_error:{exc}"},
            }

    def _execute_attachment_command(
        self,
        *,
        session: SessionContext,
        command: DaemonCommand,
    ) -> dict[str, Any] | None:
        supported = {
            "attachment.offer",
            "attachment.accept",
            "attachment.chunk",
            "attachment.finalize",
            "attachment.snapshot",
            "quarantine.offer",
            "quarantine.accept",
            "quarantine.transfer",
            "quarantine.verify",
            "quarantine.preview",
            "quarantine.export",
            "quarantine.audit",
        }
        if command.command not in supported:
            return None
        if not session.trusted:
            raise SessionTrustError(
                f"session `{session.session_id}` is untrusted for `{command.command}`"
            )
        try:
            if command.command == "attachment.offer":
                record = self._attachment_protocol.offer(
                    attachment_id=str(command.args.get("attachment_id", "")).strip(),
                    file_name=str(command.args.get("file_name", "")).strip(),
                    media_class=str(command.args.get("media_class", "")).strip(),
                    size_bytes=int(command.args.get("size_bytes", 0)),
                    sha256=str(command.args.get("sha256", "")).strip(),
                    encryption_header_b64=str(
                        command.args.get("encryption_header_b64", "")
                    ).strip(),
                )
                return build_success_event(
                    request_id=command.request_id,
                    data={"attachment": record.to_payload()},
                ).to_payload()

            if command.command == "attachment.accept":
                record = self._attachment_protocol.accept(
                    attachment_id=str(command.args.get("attachment_id", "")).strip(),
                    queue_without_download=bool(
                        command.args.get("queue_without_download", False)
                    ),
                    scout_mode=bool(command.args.get("scout_mode", False)),
                )
                return build_success_event(
                    request_id=command.request_id,
                    data={"attachment": record.to_payload()},
                ).to_payload()

            if command.command == "attachment.chunk":
                ciphertext_hex = str(command.args.get("ciphertext_hex", "")).strip()
                try:
                    ciphertext = bytes.fromhex(ciphertext_hex)
                except ValueError as exc:
                    raise AttachmentProtocolError("ciphertext_hex must be valid hex") from exc
                record = self._attachment_protocol.transfer_chunk(
                    attachment_id=str(command.args.get("attachment_id", "")).strip(),
                    chunk_index=int(command.args.get("chunk_index", -1)),
                    ciphertext_chunk=ciphertext,
                )
                return build_success_event(
                    request_id=command.request_id,
                    data={"attachment": record.to_payload()},
                ).to_payload()

            if command.command == "attachment.finalize":
                receipt = self._attachment_protocol.finalize(
                    attachment_id=str(command.args.get("attachment_id", "")).strip()
                )
                return build_success_event(
                    request_id=command.request_id,
                    data={"attachment_receipt": receipt},
                ).to_payload()

            if command.command == "attachment.snapshot":
                return build_success_event(
                    request_id=command.request_id,
                    data={"attachments": self._attachment_protocol.snapshot()},
                ).to_payload()

            if command.command == "quarantine.offer":
                item = self._quarantine_vault.offer(
                    attachment_id=str(command.args.get("attachment_id", "")).strip(),
                    file_name=str(command.args.get("file_name", "")).strip(),
                    media_class=str(command.args.get("media_class", "")).strip(),
                    expected_sha256=str(command.args.get("expected_sha256", "")).strip(),
                )
                return build_success_event(
                    request_id=command.request_id,
                    data={"quarantine": item.to_payload()},
                ).to_payload()

            if command.command == "quarantine.accept":
                item = self._quarantine_vault.accept(
                    attachment_id=str(command.args.get("attachment_id", "")).strip()
                )
                return build_success_event(
                    request_id=command.request_id,
                    data={"quarantine": item.to_payload()},
                ).to_payload()

            if command.command == "quarantine.transfer":
                ciphertext_hex = str(command.args.get("ciphertext_hex", "")).strip()
                try:
                    ciphertext = bytes.fromhex(ciphertext_hex)
                except ValueError as exc:
                    raise QuarantineError("ciphertext_hex must be valid hex") from exc
                item = self._quarantine_vault.transfer_ciphertext(
                    attachment_id=str(command.args.get("attachment_id", "")).strip(),
                    ciphertext=ciphertext,
                )
                return build_success_event(
                    request_id=command.request_id,
                    data={"quarantine": item.to_payload()},
                ).to_payload()

            if command.command == "quarantine.verify":
                item = self._quarantine_vault.verify(
                    attachment_id=str(command.args.get("attachment_id", "")).strip()
                )
                return build_success_event(
                    request_id=command.request_id,
                    data={"quarantine": item.to_payload()},
                ).to_payload()

            if command.command == "quarantine.preview":
                preview = self._quarantine_vault.preview(
                    attachment_id=str(command.args.get("attachment_id", "")).strip()
                )
                return build_success_event(
                    request_id=command.request_id,
                    data={"preview": preview},
                ).to_payload()

            if command.command == "quarantine.export":
                item = self._quarantine_vault.export(
                    attachment_id=str(command.args.get("attachment_id", "")).strip(),
                    destination_path=str(command.args.get("destination_path", "")).strip(),
                )
                return build_success_event(
                    request_id=command.request_id,
                    data={"quarantine": item.to_payload()},
                ).to_payload()

            limit = int(command.args.get("limit", 64))
            return build_success_event(
                request_id=command.request_id,
                data={
                    "quarantine_audit": self._quarantine_vault.audit_snapshot(limit=limit),
                    "quarantine": self._quarantine_vault.metadata_snapshot(),
                },
            ).to_payload()
        except (AttachmentProtocolError, QuarantineError) as exc:
            return {
                "request_id": command.request_id,
                "status": "error",
                "data": {"reason": f"attachment_error:{exc}"},
            }

    def _execute_notes_command(
        self,
        *,
        session: SessionContext,
        command: DaemonCommand,
    ) -> dict[str, Any] | None:
        supported = {
            "notes.upsert",
            "notes.get",
            "notes.list",
            "notes.sync_policy",
            "notes.audit",
        }
        if command.command not in supported:
            return None
        if not session.trusted:
            raise SessionTrustError(
                f"session `{session.session_id}` is untrusted for `{command.command}`"
            )
        try:
            if command.command == "notes.upsert":
                note = self._notes_vault.upsert_note(
                    note_id=str(command.args.get("note_id", "")).strip(),
                    contact_id=str(command.args.get("contact_id", "")).strip(),
                    body_ciphertext=str(command.args.get("body_ciphertext", "")).strip(),
                )
                return build_success_event(
                    request_id=command.request_id,
                    data={"note": note.to_payload()},
                ).to_payload()

            if command.command == "notes.get":
                note = self._notes_vault.get_note(
                    note_id=str(command.args.get("note_id", "")).strip()
                )
                return build_success_event(
                    request_id=command.request_id,
                    data={"note": note.to_payload()},
                ).to_payload()

            if command.command == "notes.list":
                notes = self._notes_vault.list_notes(
                    contact_id=str(command.args.get("contact_id", "")).strip()
                )
                return build_success_event(
                    request_id=command.request_id,
                    data={"notes": [note.to_payload() for note in notes]},
                ).to_payload()

            if command.command == "notes.sync_policy":
                enabled = self._notes_vault.set_sync_enabled(
                    contact_id=str(command.args.get("contact_id", "")).strip(),
                    enabled=bool(command.args.get("enabled", False)),
                )
                return build_success_event(
                    request_id=command.request_id,
                    data={"sync_enabled": enabled},
                ).to_payload()

            limit = int(command.args.get("limit", 64))
            return build_success_event(
                request_id=command.request_id,
                data={
                    "notes_audit": self._notes_vault.audit_snapshot(limit=limit),
                    "notes": self._notes_vault.metadata_snapshot(),
                },
            ).to_payload()
        except ContactNotesError as exc:
            return {
                "request_id": command.request_id,
                "status": "error",
                "data": {"reason": f"notes_error:{exc}"},
            }

    def _execute_anti_abuse_command(
        self,
        *,
        session: SessionContext,
        command: DaemonCommand,
    ) -> dict[str, Any] | None:
        supported = {
            "invite.issue",
            "invite.verify",
            "anti_abuse.handshake_assess",
            "anti_abuse.snapshot",
        }
        if command.command not in supported:
            return None
        try:
            if command.command == "invite.issue":
                if not session.trusted:
                    raise SessionTrustError(
                        f"session `{session.session_id}` is untrusted for `{command.command}`"
                    )
                invite = self._invite_economics.issue(
                    ttl_seconds=int(command.args.get("ttl_seconds", 300))
                )
                return build_success_event(
                    request_id=command.request_id,
                    data={"invite": invite.to_payload()},
                ).to_payload()

            if command.command == "invite.verify":
                actor_id = str(command.args.get("actor_id", session.node_id)).strip()
                candidate_code = str(command.args.get("candidate_code", "")).strip()
                result = self._invite_economics.verify(
                    actor_id=actor_id,
                    candidate_code=candidate_code,
                )
                return build_success_event(
                    request_id=command.request_id,
                    data={"invite_verification": result},
                ).to_payload()

            if command.command == "anti_abuse.handshake_assess":
                actor_id = str(command.args.get("actor_id", session.node_id)).strip()
                proof_nonce = str(command.args.get("proof_nonce", "")).strip()
                proof_hash = str(command.args.get("proof_hash", "")).strip().lower()
                result = self._handshake_throttle.assess(
                    actor_id=actor_id,
                    proof_nonce=proof_nonce,
                    proof_hash=proof_hash,
                )
                return build_success_event(
                    request_id=command.request_id,
                    data={"handshake_assessment": result},
                ).to_payload()

            return build_success_event(
                request_id=command.request_id,
                data={
                    "anti_abuse": self._invite_economics.snapshot(),
                    "anti_abuse_audit": self._invite_economics.audit_snapshot(),
                },
            ).to_payload()
        except (AntiAbuseError, SessionTrustError) as exc:
            return {
                "request_id": command.request_id,
                "status": "error",
                "data": {"reason": f"anti_abuse_error:{exc}"},
            }

    def _execute_hub_lease_command(
        self,
        *,
        session: SessionContext,
        command: DaemonCommand,
    ) -> dict[str, Any] | None:
        supported = {
            "hub.lease.request",
            "hub.lease.renew",
            "hub.lease.release",
            "hub.lease.snapshot",
        }
        if command.command not in supported:
            return None
        if not session.trusted:
            raise SessionTrustError(
                f"session `{session.session_id}` is untrusted for `{command.command}`"
            )
        try:
            if command.command == "hub.lease.request":
                lease = self._hub_leases.request(
                    session_id=session.session_id,
                    model_id=str(command.args.get("model_id", "")).strip(),
                    ttl_seconds=int(command.args.get("ttl_seconds", 120)),
                )
                return build_success_event(
                    request_id=command.request_id,
                    data={"hub_lease": lease.to_payload()},
                ).to_payload()

            if command.command == "hub.lease.renew":
                lease = self._hub_leases.renew(
                    lease_id=str(command.args.get("lease_id", "")).strip(),
                    session_id=session.session_id,
                    ttl_seconds=int(command.args.get("ttl_seconds", 120)),
                )
                return build_success_event(
                    request_id=command.request_id,
                    data={"hub_lease": lease.to_payload()},
                ).to_payload()

            if command.command == "hub.lease.release":
                self._hub_leases.release(
                    lease_id=str(command.args.get("lease_id", "")).strip(),
                    session_id=session.session_id,
                )
                return build_success_event(
                    request_id=command.request_id,
                    data={"released": True},
                ).to_payload()

            return build_success_event(
                request_id=command.request_id,
                data={"hub": self._hub_leases.snapshot()},
            ).to_payload()
        except HubLeasingError as exc:
            return {
                "request_id": command.request_id,
                "status": "error",
                "data": {"reason": f"hub_lease_error:{exc}"},
            }

    def _execute_duress_command(
        self,
        *,
        session: SessionContext,
        command: DaemonCommand,
    ) -> dict[str, Any] | None:
        if command.command not in {
            "duress.configure",
            "duress.submit_pin",
            "duress.status",
            "duress.audit",
        }:
            return None

        if not session.trusted:
            raise SessionTrustError(
                f"session `{session.session_id}` is untrusted for `{command.command}`"
            )

        if command.command == "duress.status":
            return build_success_event(
                request_id=command.request_id,
                data={"duress": self._duress.status_snapshot()},
            ).to_payload()

        if command.command == "duress.audit":
            limit = int(command.args.get("limit", 64))
            return build_success_event(
                request_id=command.request_id,
                data={
                    "duress": self._duress.status_snapshot(),
                    "audit": self._duress.audit_snapshot(limit=limit),
                },
            ).to_payload()

        if command.command == "duress.configure":
            try:
                self._duress.configure_pins(
                    real_pin=str(command.args.get("real_pin", "")),
                    duress_pin=str(command.args.get("duress_pin", "")),
                    configured_by=session.session_id,
                )
                return build_success_event(
                    request_id=command.request_id,
                    data={"duress": self._duress.status_snapshot()},
                ).to_payload()
            except DuressConfigurationError as exc:
                return {
                    "request_id": command.request_id,
                    "status": "error",
                    "data": {"reason": f"duress_config_error:{exc}"},
                }

        try:
            result = self._duress.submit_pin(
                pin=str(command.args.get("pin", "")),
                session_id=session.session_id,
                source=str(command.args.get("source", "local_ui")),
            )
            return build_success_event(
                request_id=command.request_id,
                data={
                    "duress": self._duress.status_snapshot(),
                    "result": result,
                },
            ).to_payload()
        except DuressLockedOut:
            status = self._duress.status_snapshot()
            return {
                "request_id": command.request_id,
                "status": "error",
                "data": {
                    "reason": "duress_locked_out",
                    "duress": status,
                },
            }
        except DuressInvalidPin:
            return {
                "request_id": command.request_id,
                "status": "error",
                "data": {
                    "reason": "duress_invalid_pin",
                    "duress": self._duress.status_snapshot(),
                },
            }

    def _execute_pairing_ticket_command(
        self,
        *,
        session: SessionContext,
        command: DaemonCommand,
    ) -> dict[str, Any] | None:
        if command.command not in {
            "pairing.ticket.issue",
            "pairing.ticket.consume",
            "pairing.ticket.status",
        }:
            return None

        if not session.trusted:
            raise SessionTrustError(
                f"session `{session.session_id}` is untrusted for `{command.command}`"
            )

        if command.command == "pairing.ticket.status":
            return build_success_event(
                request_id=command.request_id,
                data={"pairing_registry": self._pairing_registry.snapshot()},
            ).to_payload()

        try:
            if command.command == "pairing.ticket.issue":
                issued = self._pairing_registry.issue_ticket(
                    device_label=str(command.args.get("device_label", "")).strip(),
                    relay_hint=str(command.args.get("relay_hint", "")).strip(),
                    fingerprint=session.fingerprint,
                    ttl_seconds=int(command.args.get("ttl_seconds", 180)),
                )
                self._trust_audit_log.append(
                    {
                        "event": "pairing_ticket_issued",
                        "session_id": session.session_id,
                        "ticket_id": issued.ticket_id,
                        "ticket_code": issued.ticket_code,
                        "expires_at_unix": issued.expires_at_unix,
                    }
                )
                return build_success_event(
                    request_id=command.request_id,
                    data={
                        "pairing_ticket": issued.to_qr_payload(),
                        "pairing_ticket_audit": issued.to_audit_payload(),
                    },
                ).to_payload()

            consumed = self._pairing_registry.consume_ticket(
                ticket_code=str(command.args.get("ticket_code", "")).strip(),
                consumer_device_id=str(command.args.get("device_id", "")).strip(),
                consumer_fingerprint=str(
                    command.args.get("fingerprint", session.fingerprint)
                ).strip(),
            )
            self._trust_audit_log.append(
                {
                    "event": "pairing_ticket_consumed",
                    "session_id": session.session_id,
                    "ticket_id": consumed.ticket_id,
                    "consumer_device_id": consumed.consumed_by_device_id,
                }
            )
            return build_success_event(
                request_id=command.request_id,
                data={
                    "pairing_status": "accepted",
                    "pairing_ticket_audit": consumed.to_audit_payload(),
                },
            ).to_payload()
        except (PairingTicketNotFound, PairingTicketExpired, PairingTicketConsumed) as exc:
            reason = "ticket_not_found"
            if isinstance(exc, PairingTicketExpired):
                reason = "ticket_expired"
            elif isinstance(exc, PairingTicketConsumed):
                reason = "ticket_consumed"
            return {
                "request_id": command.request_id,
                "status": "error",
                "data": {"reason": reason},
            }
        except PairingTicketFingerprintMismatch:
            return {
                "request_id": command.request_id,
                "status": "error",
                "data": {"reason": "fingerprint_mismatch"},
            }
        except PairingTicketError as exc:
            return {
                "request_id": command.request_id,
                "status": "error",
                "data": {"reason": f"ticket_error:{exc}"},
            }

    def _execute_pairing_trust_command(
        self,
        *,
        session: SessionContext,
        command: DaemonCommand,
    ) -> dict[str, Any] | None:
        if command.command not in {
            "pairing.pake.begin",
            "pairing.pake.finish",
            "pairing.auth.check",
            "pairing.allowlist.status",
            "pairing.security.status",
        }:
            return None

        if not session.trusted:
            raise SessionTrustError(
                f"session `{session.session_id}` is untrusted for `{command.command}`"
            )

        if command.command == "pairing.allowlist.status":
            return build_success_event(
                request_id=command.request_id,
                data={
                    "allowlist": self._device_allowlist.snapshot(),
                    "certificates": self._device_certificates.snapshot(),
                    "trust_audit": list(self._trust_audit_log),
                },
            ).to_payload()

        if command.command == "pairing.security.status":
            return build_success_event(
                request_id=command.request_id,
                data={
                    "pairing_security": {
                        "max_failed_attempts": self._pairing_security_policy.max_failed_attempts,
                        "lockout_seconds": self._pairing_security_policy.lockout_seconds,
                        "failure_counts": dict(self._pairing_failure_counts),
                        "lockouts_until": dict(self._pairing_lockouts_until),
                        "last_failure_reason": dict(self._pairing_last_failure_reason),
                    }
                },
            ).to_payload()

        if command.command == "pairing.auth.check":
            device_id = str(command.args.get("device_id", "")).strip()
            fingerprint = str(command.args.get("fingerprint", "")).strip()
            certificate_serial = str(command.args.get("certificate_serial", "")).strip()
            device_public_key = str(command.args.get("device_public_key", "")).strip()
            if (
                not device_id
                or not fingerprint
                or not certificate_serial
                or not device_public_key
            ):
                return {
                    "request_id": command.request_id,
                    "status": "error",
                    "data": {"reason": "invalid_auth_check_args"},
                }

            cert_ok, cert_reason = self._device_certificates.validate_certificate(
                certificate_serial=certificate_serial,
                device_id=device_id,
                fingerprint=fingerprint,
                device_public_key=device_public_key,
            )
            allowlist_ok, allowlist_reason = self._device_allowlist.is_authorized(
                device_id=device_id,
                fingerprint=fingerprint,
                certificate_serial=certificate_serial,
            )
            authorized = cert_ok and allowlist_ok
            return build_success_event(
                request_id=command.request_id,
                data={
                    "authorized": authorized,
                    "certificate_status": cert_reason,
                    "allowlist_status": allowlist_reason,
                    "reason": "ok"
                    if authorized
                    else cert_reason
                    if not cert_ok
                    else allowlist_reason,
                },
            ).to_payload()

        try:
            if command.command == "pairing.pake.begin":
                ticket_code = str(command.args.get("ticket_code", "")).strip()
                device_id = str(command.args.get("device_id", "")).strip()
                device_label = str(command.args.get("device_label", "")).strip()
                device_public_key = str(command.args.get("device_public_key", "")).strip()
                client_nonce = str(command.args.get("client_nonce", "")).strip()
                device_fingerprint = str(
                    command.args.get("fingerprint", session.fingerprint)
                ).strip()
                if (
                    not ticket_code
                    or not device_id
                    or not device_label
                    or not device_public_key
                    or not client_nonce
                    or not device_fingerprint
                ):
                    actor_key = self._pairing_actor_key(
                        ticket_code=ticket_code,
                        device_id=device_id,
                        fingerprint=device_fingerprint or session.fingerprint,
                    )
                    self._record_pairing_failure(
                        actor_key=actor_key,
                        reason="invalid_pake_begin_args",
                    )
                    return {
                        "request_id": command.request_id,
                        "status": "error",
                        "data": {"reason": "invalid_pake_begin_args"},
                    }

                actor_key = self._pairing_actor_key(
                    ticket_code=ticket_code,
                    device_id=device_id,
                    fingerprint=device_fingerprint,
                )
                lockout_until = self._active_lockout_until(actor_key=actor_key)
                if lockout_until is not None:
                    return {
                        "request_id": command.request_id,
                        "status": "error",
                        "data": {
                            "reason": "pairing_locked_out",
                            "lockout_until_unix": lockout_until,
                        },
                    }

                ticket = self._pairing_registry.lookup_ticket(ticket_code)
                if ticket is None:
                    self._record_pairing_failure(
                        actor_key=actor_key,
                        reason="ticket_not_found",
                    )
                    return {
                        "request_id": command.request_id,
                        "status": "error",
                        "data": {"reason": "ticket_not_found"},
                    }
                if ticket.consumed:
                    self._record_pairing_failure(
                        actor_key=actor_key,
                        reason="ticket_consumed",
                    )
                    return {
                        "request_id": command.request_id,
                        "status": "error",
                        "data": {"reason": "ticket_consumed"},
                    }
                if ticket.fingerprint != device_fingerprint:
                    self._record_pairing_failure(
                        actor_key=actor_key,
                        reason="fingerprint_mismatch",
                    )
                    return {
                        "request_id": command.request_id,
                        "status": "error",
                        "data": {"reason": "fingerprint_mismatch"},
                    }

                challenge = self._pairing_pake.begin_handshake(
                    ticket_id=ticket.ticket_id,
                    ticket_code=ticket.ticket_code,
                    pake_context=ticket.pake_context,
                    issuer_node_id=session.node_id,
                    device_id=device_id,
                    device_label=device_label,
                    device_fingerprint=device_fingerprint,
                    device_public_key=device_public_key,
                    client_nonce=client_nonce,
                    ttl_seconds=int(command.args.get("ttl_seconds", 90)),
                )
                self._trust_audit_log.append(
                    {
                        "event": "pairing_pake_begin",
                        "session_id": session.session_id,
                        "ticket_id": ticket.ticket_id,
                        "device_id": device_id,
                        "pake_session_id": challenge.pake_session_id,
                    }
                )
                self._pake_session_actor[challenge.pake_session_id] = actor_key
                return build_success_event(
                    request_id=command.request_id,
                    data={
                        "pake_challenge": challenge.to_payload(),
                        "ticket_id": ticket.ticket_id,
                        "ticket_code": ticket.ticket_code,
                        "pake_context": ticket.pake_context,
                        "issuer_node_id": session.node_id,
                    },
                ).to_payload()

            pake_session_id = str(command.args.get("pake_session_id", "")).strip()
            client_proof = str(command.args.get("client_proof", "")).strip()
            if not pake_session_id or not client_proof:
                actor_key = self._pake_session_actor.get(pake_session_id)
                if actor_key is not None:
                    self._record_pairing_failure(
                        actor_key=actor_key,
                        reason="invalid_pake_finish_args",
                    )
                return {
                    "request_id": command.request_id,
                    "status": "error",
                    "data": {"reason": "invalid_pake_finish_args"},
                }
            actor_key = self._pake_session_actor.get(pake_session_id)
            if actor_key is not None:
                lockout_until = self._active_lockout_until(actor_key=actor_key)
                if lockout_until is not None:
                    return {
                        "request_id": command.request_id,
                        "status": "error",
                        "data": {
                            "reason": "pairing_locked_out",
                            "lockout_until_unix": lockout_until,
                        },
                    }
            pake_session = self._pairing_pake.finalize_handshake(
                pake_session_id=pake_session_id,
                client_proof=client_proof,
            )
            consumed = self._pairing_registry.consume_ticket(
                ticket_code=pake_session.ticket_code,
                consumer_device_id=pake_session.device_id,
                consumer_fingerprint=pake_session.device_fingerprint,
            )
            certificate = self._device_certificates.issue_certificate(
                device_id=pake_session.device_id,
                device_label=pake_session.device_label,
                fingerprint=pake_session.device_fingerprint,
                device_public_key=pake_session.device_public_key,
                issued_by_node_id=pake_session.issuer_node_id,
                ttl_seconds=int(command.args.get("certificate_ttl_seconds", 86_400)),
            )
            allowlist_entry = self._device_allowlist.approve_device(
                device_id=pake_session.device_id,
                device_label=pake_session.device_label,
                fingerprint=pake_session.device_fingerprint,
                certificate_serial=certificate.certificate_serial,
            )
            trust_audit = {
                "event": "pairing_committed",
                "session_id": session.session_id,
                "device_id": pake_session.device_id,
                "certificate_serial": certificate.certificate_serial,
            }
            self._trust_audit_log.append(trust_audit)
            if actor_key is not None:
                self._clear_pairing_failures(actor_key=actor_key)
                self._pake_session_actor.pop(pake_session_id, None)
            return build_success_event(
                request_id=command.request_id,
                data={
                    "pairing_status": "accepted",
                    "device_certificate": certificate.to_payload(),
                    "allowlist_entry": allowlist_entry.to_payload(),
                    "pairing_ticket_audit": consumed.to_audit_payload(),
                    "trust_audit": trust_audit,
                },
            ).to_payload()
        except (PairingTicketNotFound, PairingTicketExpired, PairingTicketConsumed) as exc:
            actor_key = self._pake_session_actor.get(
                str(command.args.get("pake_session_id", "")).strip()
            )
            if actor_key is not None:
                reason_name = "ticket_not_found"
                if isinstance(exc, PairingTicketExpired):
                    reason_name = "ticket_expired"
                elif isinstance(exc, PairingTicketConsumed):
                    reason_name = "ticket_consumed"
                self._record_pairing_failure(actor_key=actor_key, reason=reason_name)
            reason = "ticket_not_found"
            if isinstance(exc, PairingTicketExpired):
                reason = "ticket_expired"
            elif isinstance(exc, PairingTicketConsumed):
                reason = "ticket_consumed"
            return {
                "request_id": command.request_id,
                "status": "error",
                "data": {"reason": reason},
            }
        except PairingTicketFingerprintMismatch:
            actor_key = self._pake_session_actor.get(
                str(command.args.get("pake_session_id", "")).strip()
            )
            if actor_key is not None:
                self._record_pairing_failure(
                    actor_key=actor_key,
                    reason="fingerprint_mismatch",
                )
            return {
                "request_id": command.request_id,
                "status": "error",
                "data": {"reason": "fingerprint_mismatch"},
            }
        except PairingPakeSessionNotFound:
            return {
                "request_id": command.request_id,
                "status": "error",
                "data": {"reason": "pake_session_not_found"},
            }
        except PairingPakeSessionExpired:
            actor_key = self._pake_session_actor.get(
                str(command.args.get("pake_session_id", "")).strip()
            )
            if actor_key is not None:
                self._record_pairing_failure(
                    actor_key=actor_key,
                    reason="pake_session_expired",
                )
            return {
                "request_id": command.request_id,
                "status": "error",
                "data": {"reason": "pake_session_expired"},
            }
        except PairingPakeSessionConflict:
            actor_key = self._pairing_actor_key(
                ticket_code=str(command.args.get("ticket_code", "")).strip(),
                device_id=str(command.args.get("device_id", "")).strip(),
                fingerprint=str(
                    command.args.get("fingerprint", session.fingerprint)
                ).strip(),
            )
            self._record_pairing_failure(
                actor_key=actor_key,
                reason="pake_session_conflict",
            )
            return {
                "request_id": command.request_id,
                "status": "error",
                "data": {"reason": "pake_session_conflict"},
            }
        except PairingPakeSessionCompleted:
            actor_key = self._pake_session_actor.get(
                str(command.args.get("pake_session_id", "")).strip()
            )
            if actor_key is not None:
                self._record_pairing_failure(
                    actor_key=actor_key,
                    reason="pake_session_completed",
                )
            return {
                "request_id": command.request_id,
                "status": "error",
                "data": {"reason": "pake_session_completed"},
            }
        except PairingPakeProofInvalid:
            actor_key = self._pake_session_actor.get(
                str(command.args.get("pake_session_id", "")).strip()
            )
            if actor_key is not None:
                self._record_pairing_failure(
                    actor_key=actor_key,
                    reason="pake_proof_invalid",
                )
            return {
                "request_id": command.request_id,
                "status": "error",
                "data": {"reason": "pake_proof_invalid"},
            }
        except PairingPakeError as exc:
            return {
                "request_id": command.request_id,
                "status": "error",
                "data": {"reason": f"pake_error:{exc}"},
            }
        except (DeviceAllowlistError, DeviceCertificateError) as exc:
            return {
                "request_id": command.request_id,
                "status": "error",
                "data": {"reason": f"pairing_trust_error:{exc}"},
            }

    def _execute_pairing_revocation_command(
        self,
        *,
        session: SessionContext,
        command: DaemonCommand,
    ) -> dict[str, Any] | None:
        if command.command != "pairing.revoke_device":
            return None

        if not session.trusted:
            raise SessionTrustError(
                f"session `{session.session_id}` is untrusted for `{command.command}`"
            )

        device_id = str(command.args.get("device_id", "")).strip()
        reason = str(command.args.get("reason", "manual_revoke")).strip()
        if not device_id:
            return {
                "request_id": command.request_id,
                "status": "error",
                "data": {"reason": "missing_device_id"},
            }

        torn_down_sessions = self._teardown_sessions_for_device(
            device_id=device_id, keep_session_id=session.session_id
        )
        try:
            result = self._revocation_coordinator.revoke_device(
                allowlist=self._device_allowlist,
                certificate_registry=self._device_certificates,
                device_id=device_id,
                reason=reason,
                torn_down_sessions=torn_down_sessions,
            )
            self._trust_audit_log.append(
                {
                    "event": "pairing_revoked",
                    "session_id": session.session_id,
                    "device_id": device_id,
                    "reason": reason,
                    "torn_down_sessions": list(result.torn_down_sessions),
                }
            )
            return build_success_event(
                request_id=command.request_id,
                data={
                    "revocation": result.to_payload(),
                },
            ).to_payload()
        except DeviceAllowlistNotFound:
            return {
                "request_id": command.request_id,
                "status": "error",
                "data": {"reason": "unknown_device"},
            }
        except (DeviceRevocationError, DeviceAllowlistError, DeviceCertificateError) as exc:
            return {
                "request_id": command.request_id,
                "status": "error",
                "data": {"reason": f"revoke_error:{exc}"},
            }

    def _line_health_ux_state(self) -> str:
        if self._suspended_by_os:
            return "suspended_by_os"
        if self._resync_pending:
            return "resync_pending"
        return self._line_health_state

    def _record_line_health_event(self, *, source: str) -> None:
        self._line_health_history.append(
            {
                "state": self._line_health_state,
                "state_ux": self._line_health_ux_state(),
                "suspended_by_os": self._suspended_by_os,
                "resync_pending": self._resync_pending,
                "source": source.strip() or "unknown",
                "timestamp_unix_ms": int(time.time() * 1000),
            }
        )
        if len(self._line_health_history) > 512:
            self._line_health_history = self._line_health_history[-512:]

    def _pairing_actor_key(
        self, *, ticket_code: str, device_id: str, fingerprint: str
    ) -> str:
        normalized_ticket_code = ticket_code.strip().lower() or "none"
        normalized_device_id = device_id.strip().lower() or "none"
        normalized_fingerprint = fingerprint.strip().lower() or "none"
        return (
            f"ticket:{normalized_ticket_code}|"
            f"device:{normalized_device_id}|"
            f"fp:{normalized_fingerprint}"
        )

    def _active_lockout_until(self, *, actor_key: str) -> int | None:
        lockout_until = self._pairing_lockouts_until.get(actor_key)
        if lockout_until is None:
            return None
        now_unix = int(time.time())
        if lockout_until <= now_unix:
            self._pairing_lockouts_until.pop(actor_key, None)
            self._pairing_failure_counts.pop(actor_key, None)
            self._pairing_last_failure_reason.pop(actor_key, None)
            return None
        return lockout_until

    def _record_pairing_failure(self, *, actor_key: str, reason: str) -> None:
        failures = self._pairing_failure_counts.get(actor_key, 0) + 1
        self._pairing_failure_counts[actor_key] = failures
        self._pairing_last_failure_reason[actor_key] = reason
        if failures >= self._pairing_security_policy.max_failed_attempts:
            now_unix = int(time.time())
            self._pairing_lockouts_until[actor_key] = (
                now_unix + self._pairing_security_policy.lockout_seconds
            )
            self._trust_audit_log.append(
                {
                    "event": "pairing_lockout_applied",
                    "actor_key": actor_key,
                    "failures": failures,
                    "reason": reason,
                    "lockout_until_unix": self._pairing_lockouts_until[actor_key],
                }
            )

    def _clear_pairing_failures(self, *, actor_key: str) -> None:
        self._pairing_failure_counts.pop(actor_key, None)
        self._pairing_last_failure_reason.pop(actor_key, None)
        self._pairing_lockouts_until.pop(actor_key, None)

    def _teardown_sessions_for_device(
        self, *, device_id: str, keep_session_id: str | None = None
    ) -> list[str]:
        normalized_device_id = device_id.strip()
        torn_down: list[str] = []
        for session_id, context in list(self._sessions.items()):
            if keep_session_id is not None and session_id == keep_session_id:
                continue
            if context.device_id != normalized_device_id:
                continue
            torn_down.append(session_id)
            self._sessions.pop(session_id, None)
        return torn_down

    def _assert_running(self) -> None:
        if not self._running:
            raise DaemonNotRunningError("daemon is not running")

    def _require_session(self, session_id: str) -> SessionContext:
        session = self._sessions.get(session_id)
        if session is None:
            raise SessionTrustError(f"unknown session: {session_id}")
        return session

    def _enforce_capability_policy(
        self, *, session: SessionContext, command: DaemonCommand
    ) -> None:
        required_scope = self._SENSITIVE_COMMAND_SCOPES.get(command.command)
        if required_scope is None:
            return

        if not session.trusted:
            raise SessionTrustError(
                f"session `{session.session_id}` is untrusted for `{command.command}`"
            )

        token = command.capability_token
        if token is None:
            raise CapabilityError(
                f"missing capability token for sensitive command `{command.command}`"
            )

        if not self._rust_bridge.validate_capability(token=token, scope=required_scope):
            raise CapabilityError(
                f"invalid capability token for sensitive command `{command.command}`"
            )

    def _resolve_ipc_context(
        self, ipc_context: IpcSecurityContext | None
    ) -> IpcSecurityContext:
        context = ipc_context or IpcSecurityContext()
        transport = context.transport.strip().lower()
        peer_id = context.peer_id.strip().lower()
        sandbox_profile = context.sandbox_profile.strip().lower()
        if not transport:
            raise IpcPolicyError("ipc context must include non-empty `transport`")
        if not peer_id:
            raise IpcPolicyError("ipc context must include non-empty `peer_id`")
        if not sandbox_profile:
            raise IpcPolicyError("ipc context must include non-empty `sandbox_profile`")
        return IpcSecurityContext(
            transport=transport,
            peer_id=peer_id,
            sandbox_profile=sandbox_profile,
        )

    def _enforce_ipc_context_policy(self, ipc_context: IpcSecurityContext) -> None:
        allowed_transports = {item.strip().lower() for item in self._hardening_policy.allowed_transports}
        allowed_peer_ids = {item.strip().lower() for item in self._hardening_policy.allowed_peer_ids}
        allowed_sandbox_profiles = {
            item.strip().lower() for item in self._hardening_policy.allowed_sandbox_profiles
        }

        if ipc_context.transport not in allowed_transports:
            raise IpcPolicyError(
                f"ipc transport `{ipc_context.transport}` is not allowed"
            )
        if ipc_context.peer_id not in allowed_peer_ids:
            raise IpcPolicyError(f"ipc peer `{ipc_context.peer_id}` is not allowed")
        if ipc_context.sandbox_profile not in allowed_sandbox_profiles:
            raise IpcPolicyError(
                f"sandbox profile `{ipc_context.sandbox_profile}` is not allowed"
            )

    def _enforce_ipc_frame_size_policy(
        self, wire_bytes: bytes | bytearray | memoryview
    ) -> None:
        if not isinstance(wire_bytes, (bytes, bytearray, memoryview)):
            raise IpcPolicyError("ipc frame payload must be bytes")
        if len(wire_bytes) > self._hardening_policy.max_frame_bytes:
            raise IpcPolicyError(
                f"ipc frame exceeds max size `{self._hardening_policy.max_frame_bytes}` bytes"
            )

    def _enforce_session_binding(
        self, *, session: SessionContext, ipc_context: IpcSecurityContext
    ) -> None:
        if session.bound_peer_id != ipc_context.peer_id:
            raise IpcPolicyError(
                f"session `{session.session_id}` is bound to peer `{session.bound_peer_id}`"
            )

    def _enforce_runtime_lockdown_policy(self) -> None:
        normalized_env = {
            str(key).upper(): str(value).strip() for key, value in self._environment.items()
        }

        for key in self._hardening_policy.forbidden_key_env_vars:
            if normalized_env.get(key.upper(), ""):
                raise RuntimePolicyError(
                    f"runtime rejected due to forbidden key environment variable `{key}`"
                )
        for key in self._hardening_policy.forbidden_debug_env_vars:
            if normalized_env.get(key.upper(), ""):
                raise RuntimePolicyError(
                    f"runtime rejected due to forbidden debug environment variable `{key}`"
                )


def main() -> None:
    strict_rust = os.environ.get("CITADEL_PREFLIGHT_STRICT_RUST", "").strip() == "1"
    strict_flutter = os.environ.get("CITADEL_PREFLIGHT_STRICT_FLUTTER", "").strip() == "1"
    try:
        assert_startup_preflight(
            strict_rust=strict_rust,
            strict_flutter=strict_flutter,
        )
    except Exception as exc:
        raise SystemExit(f"failed startup preflight: {exc}") from exc

    bridge = build_rust_security_bridge(
        allow_fallback=True, fallback_trusted_fingerprints={"bootstrap-fingerprint"}
    )
    daemon = CitadelDaemon(rust_bridge=bridge)
    try:
        daemon.start(unlock_secret="interactive-placeholder")
    except VaultLockedError as exc:
        raise SystemExit(f"failed to start daemon: {exc}") from exc


if __name__ == "__main__":
    main()

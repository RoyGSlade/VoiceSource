"""Step 2.1 daemon security gate tests."""

from __future__ import annotations

import types
import unittest
from datetime import datetime, timezone

from citadel.daemon.certs import DeviceCertificateRegistry
from citadel.daemon.main import (
    CapabilityError,
    CitadelDaemon,
    DaemonHardeningPolicy,
    IpcPolicyError,
    IpcSecurityContext,
    PairingSecurityPolicy,
    RuntimePolicyError,
    SessionTrustError,
    VaultLockedError,
)
from citadel.daemon.pairing_ticket import PairingTicketRegistry
from citadel.daemon.pake import derive_client_proof
from citadel.daemon.rust_bridge import (
    InMemoryRustSecurityBridge,
    PyO3RustSecurityBridge,
    RustBridgeUnavailableError,
    build_rust_security_bridge,
)
from citadel.daemon.ws_api import (
    ProtocolValidationError,
    build_success_event,
    decode_command_envelope,
    decode_event_envelope,
    encode_command_envelope,
    encode_event_envelope,
)


class CitadelDaemonSecurityTests(unittest.TestCase):
    def test_command_flow_without_media_byte_transport(self) -> None:
        daemon = _build_daemon()
        daemon.start(unlock_secret="unlock-secret-123")
        session = daemon.register_session(
            session_id="session-trusted",
            node_id="node-alpha",
            fingerprint="trusted-fingerprint",
        )
        self.assertTrue(session.trusted)

        token = daemon.mint_capability(
            session_id="session-trusted", scope="quarantine:release"
        )
        event = daemon.execute_ws_command(
            session_id="session-trusted",
            payload={
                "command": "quarantine.release",
                "args": {"item_id": "item-1"},
                "capability_token": token,
            },
        )
        self.assertEqual(event["status"], "ok")
        self.assertEqual(event["data"]["security_boundary"], "rust")

        with self.assertRaises(ProtocolValidationError):
            daemon.execute_ws_command(
                session_id="session-trusted",
                payload={"command": "media.push", "args": {"audio_bytes": b"\x00\x01\x02"}},
            )

    def test_start_requires_interactive_or_explicit_unlock(self) -> None:
        daemon = _build_daemon()
        with self.assertRaises(VaultLockedError):
            daemon.start()

        daemon.start(interactive_unlock=lambda: "interactive-secret")
        self.assertTrue(daemon.is_running)
        self.assertTrue(daemon.vault_policy.is_unlocked)
        self.assertFalse(daemon.vault_policy.key_on_disk_allowed)

    def test_start_rejects_forbidden_key_environment_variable(self) -> None:
        daemon = _build_daemon(
            environment={"VOICESOURCE_SQLCIPHER_KEY": "forbidden-inline-key"}
        )
        with self.assertRaises(RuntimePolicyError):
            daemon.start(unlock_secret="this-is-a-safe-manual-secret")

    def test_start_rejects_forbidden_debug_environment_variable(self) -> None:
        daemon = _build_daemon(environment={"PYTHONINSPECT": "1"})
        with self.assertRaises(RuntimePolicyError):
            daemon.start(unlock_secret="this-is-a-safe-manual-secret")

    def test_start_rejects_short_unlock_secret(self) -> None:
        daemon = _build_daemon()
        with self.assertRaises(VaultLockedError):
            daemon.start(unlock_secret="short")

    def test_untrusted_session_cannot_bypass_capability_flow(self) -> None:
        daemon = _build_daemon()
        daemon.start(unlock_secret="unlock-secret-123")
        session = daemon.register_session(
            session_id="session-untrusted",
            node_id="node-beta",
            fingerprint="unknown-fingerprint",
        )
        self.assertFalse(session.trusted)

        with self.assertRaises(SessionTrustError):
            daemon.mint_capability(
                session_id="session-untrusted", scope="quarantine:release"
            )

        with self.assertRaises(SessionTrustError):
            daemon.execute_ws_command(
                session_id="session-untrusted",
                payload={
                    "command": "quarantine.release",
                    "args": {"item_id": "item-2"},
                    "capability_token": "cap::fake",
                },
            )

    def test_sensitive_command_rejects_bad_capability_token(self) -> None:
        daemon = _build_daemon()
        daemon.start(unlock_secret="unlock-secret-123")
        daemon.register_session(
            session_id="session-trusted",
            node_id="node-alpha",
            fingerprint="trusted-fingerprint",
        )

        with self.assertRaises(CapabilityError):
            daemon.execute_ws_command(
                session_id="session-trusted",
                payload={
                    "command": "quarantine.release",
                    "args": {"item_id": "item-3"},
                    "capability_token": "cap::wrong",
                },
            )

    def test_metadata_minimization_rejects_extra_fields(self) -> None:
        daemon = _build_daemon()
        daemon.start(unlock_secret="unlock-secret-123")
        daemon.register_session(
            session_id="session-trusted",
            node_id="node-alpha",
            fingerprint="trusted-fingerprint",
        )

        with self.assertRaises(ProtocolValidationError):
            daemon.execute_ws_command(
                session_id="session-trusted",
                payload={"command": "system.health", "debug_secret": "leak"},
            )

    def test_sensitive_field_policy_rejects_denylisted_args(self) -> None:
        daemon = _build_daemon()
        daemon.start(unlock_secret="unlock-secret-123")
        daemon.register_session(
            session_id="session-trusted",
            node_id="node-alpha",
            fingerprint="trusted-fingerprint",
        )

        with self.assertRaises(ProtocolValidationError):
            daemon.execute_ws_command(
                session_id="session-trusted",
                payload={
                    "command": "system.health",
                    "args": {"ip_address": "10.0.0.10"},
                },
            )

    def test_audio_command_flow_is_typed_and_redacted(self) -> None:
        daemon = _build_daemon()
        daemon.start(unlock_secret="unlock-secret-123")
        daemon.register_session(
            session_id="session-trusted",
            node_id="node-alpha",
            fingerprint="trusted-fingerprint",
        )

        event = daemon.execute_ws_command(
            session_id="session-trusted",
            payload={
                "command": "audio.mute.set",
                "args": {"muted": True},
            },
        )
        self.assertEqual(event["status"], "ok")
        self.assertTrue(event["data"]["audio"]["muted"])
        self.assertTrue(
            str(event["data"]["audio"]["active_input_device"]).startswith("id:")
        )

    def test_notes_content_is_not_leaked_via_daemon_status(self) -> None:
        daemon = _build_daemon()
        daemon.start(unlock_secret="unlock-secret-123")
        daemon.register_session(
            session_id="session-trusted",
            node_id="node-alpha",
            fingerprint="trusted-fingerprint",
        )

        upsert = daemon.execute_ws_command(
            session_id="session-trusted",
            payload={
                "command": "notes.upsert",
                "args": {
                    "contact_id": "contact-secure",
                    "note_id": "note-secure",
                    "body_ciphertext": "secret-note-payload",
                },
            },
        )
        self.assertEqual(upsert["status"], "ok")

        status = daemon.execute_ws_command(
            session_id="session-trusted",
            payload={"command": "daemon.status"},
        )
        self.assertEqual(status["status"], "ok")
        self.assertIn("notes", status["data"])
        self.assertNotIn("secret-note-payload", str(status["data"]["notes"]))

    def test_unlock_secret_not_retained_in_vault_runtime_state(self) -> None:
        daemon = _build_daemon()
        daemon.start(unlock_secret="super-secret-value")
        state_repr = repr(daemon.vault_policy.__dict__)
        self.assertNotIn("super-secret-value", state_repr)

    def test_ws_frame_envelope_round_trip(self) -> None:
        daemon = _build_daemon()
        daemon.start(unlock_secret="unlock-secret-123")
        daemon.register_session(
            session_id="session-trusted",
            node_id="node-alpha",
            fingerprint="trusted-fingerprint",
        )

        token = daemon.mint_capability(
            session_id="session-trusted", scope="quarantine:release"
        )
        wire_bytes = encode_command_envelope(
            {
                "command": "quarantine.release",
                "args": {"item_id": "item-4"},
                "capability_token": token,
            }
        )
        event = daemon.execute_ws_frame(session_id="session-trusted", wire_bytes=wire_bytes)
        self.assertEqual(event["status"], "ok")

    def test_command_envelope_is_binary_protobuf_frame(self) -> None:
        wire = encode_command_envelope({"command": "system.health", "args": {"mode": "quick"}})
        self.assertNotEqual(wire[:1], b"{")

    def test_event_envelope_round_trip(self) -> None:
        event = build_success_event("req-1", {"ok": True})
        encoded = encode_event_envelope(event)
        decoded = decode_event_envelope(encoded)
        self.assertEqual(decoded.request_id, "req-1")
        self.assertEqual(decoded.status, "ok")
        self.assertEqual(decoded.data, {"ok": True})

    def test_command_envelope_rejects_wrong_schema(self) -> None:
        wire = bytearray(encode_command_envelope({"command": "system.health"}))
        wire[1] = 2
        with self.assertRaises(ProtocolValidationError):
            decode_command_envelope(bytes(wire))

    def test_command_envelope_rejects_legacy_json_wire_frame(self) -> None:
        wire = b'{"schema_version":1,"kind":"citadel.command.v1","payload":{"command":"x"}}'
        with self.assertRaises(ProtocolValidationError):
            decode_command_envelope(wire)

    def test_ipc_policy_rejects_disallowed_transport(self) -> None:
        daemon = _build_daemon()
        daemon.start(unlock_secret="unlock-secret-123")
        daemon.register_session(
            session_id="session-trusted",
            node_id="node-alpha",
            fingerprint="trusted-fingerprint",
        )

        with self.assertRaises(IpcPolicyError):
            daemon.execute_ws_command(
                session_id="session-trusted",
                payload={"command": "system.health"},
                ipc_context=IpcSecurityContext(
                    transport="tcp",
                    peer_id="local-process",
                    sandbox_profile="restricted",
                ),
            )

    def test_ipc_policy_rejects_disallowed_sandbox_profile(self) -> None:
        daemon = _build_daemon()
        daemon.start(unlock_secret="unlock-secret-123")
        daemon.register_session(
            session_id="session-trusted",
            node_id="node-alpha",
            fingerprint="trusted-fingerprint",
        )

        with self.assertRaises(IpcPolicyError):
            daemon.execute_ws_command(
                session_id="session-trusted",
                payload={"command": "system.health"},
                ipc_context=IpcSecurityContext(
                    transport="named_pipe",
                    peer_id="local-process",
                    sandbox_profile="none",
                ),
            )

    def test_session_binding_rejects_peer_switch(self) -> None:
        daemon = _build_daemon(
            hardening_policy=DaemonHardeningPolicy(
                allowed_peer_ids=frozenset({"local-process", "secondary-peer"})
            )
        )
        daemon.start(unlock_secret="unlock-secret-123")
        daemon.register_session(
            session_id="session-trusted",
            node_id="node-alpha",
            fingerprint="trusted-fingerprint",
            ipc_context=IpcSecurityContext(
                transport="named_pipe",
                peer_id="local-process",
                sandbox_profile="restricted",
            ),
        )

        with self.assertRaises(IpcPolicyError):
            daemon.execute_ws_command(
                session_id="session-trusted",
                payload={"command": "system.health"},
                ipc_context=IpcSecurityContext(
                    transport="named_pipe",
                    peer_id="secondary-peer",
                    sandbox_profile="restricted",
                ),
            )

    def test_ipc_policy_rejects_oversized_frame(self) -> None:
        daemon = _build_daemon(
            hardening_policy=DaemonHardeningPolicy(max_frame_bytes=32)
        )
        daemon.start(unlock_secret="unlock-secret-123")
        daemon.register_session(
            session_id="session-trusted",
            node_id="node-alpha",
            fingerprint="trusted-fingerprint",
        )

        oversized = encode_command_envelope(
            {
                "command": "system.health",
                "args": {"padding": "x" * 256},
            }
        )
        with self.assertRaises(IpcPolicyError):
            daemon.execute_ws_frame(
                session_id="session-trusted",
                wire_bytes=oversized,
            )

    def test_pairing_ticket_issue_consume_single_use(self) -> None:
        daemon = _build_daemon()
        daemon.start(unlock_secret="unlock-secret-123")
        daemon.register_session(
            session_id="session-trusted",
            node_id="node-alpha",
            fingerprint="trusted-fingerprint",
        )

        issue_event = daemon.execute_ws_command(
            session_id="session-trusted",
            payload={
                "command": "pairing.ticket.issue",
                "args": {
                    "device_label": "Scout Pixel",
                    "relay_hint": "https://relay.example.com",
                    "ttl_seconds": 180,
                },
            },
        )
        self.assertEqual(issue_event["status"], "ok")
        ticket_payload = issue_event["data"]["pairing_ticket"]
        self.assertIn("ticket_code", ticket_payload)

        consume_event = daemon.execute_ws_command(
            session_id="session-trusted",
            payload={
                "command": "pairing.ticket.consume",
                "args": {
                    "ticket_code": ticket_payload["ticket_code"],
                    "device_id": "scout-device-1",
                    "fingerprint": "trusted-fingerprint",
                },
            },
        )
        self.assertEqual(consume_event["status"], "ok")
        self.assertEqual(consume_event["data"]["pairing_status"], "accepted")

        replay_event = daemon.execute_ws_command(
            session_id="session-trusted",
            payload={
                "command": "pairing.ticket.consume",
                "args": {
                    "ticket_code": ticket_payload["ticket_code"],
                    "device_id": "scout-device-2",
                    "fingerprint": "trusted-fingerprint",
                },
            },
        )
        self.assertEqual(replay_event["status"], "error")
        self.assertEqual(replay_event["data"]["reason"], "ticket_consumed")

    def test_pairing_ticket_expiry_is_enforced(self) -> None:
        now = datetime(2026, 2, 20, 12, 0, 0, tzinfo=timezone.utc)

        def now_provider() -> datetime:
            return now

        daemon = _build_daemon(pairing_registry=PairingTicketRegistry(now_provider=now_provider))
        daemon.start(unlock_secret="unlock-secret-123")
        daemon.register_session(
            session_id="session-trusted",
            node_id="node-alpha",
            fingerprint="trusted-fingerprint",
        )

        issue_event = daemon.execute_ws_command(
            session_id="session-trusted",
            payload={
                "command": "pairing.ticket.issue",
                "args": {
                    "device_label": "Scout Tablet",
                    "relay_hint": "https://relay.example.com",
                    "ttl_seconds": 30,
                },
            },
        )
        ticket_code = issue_event["data"]["pairing_ticket"]["ticket_code"]
        now = datetime(2026, 2, 20, 12, 1, 0, tzinfo=timezone.utc)

        consume_event = daemon.execute_ws_command(
            session_id="session-trusted",
            payload={
                "command": "pairing.ticket.consume",
                "args": {
                    "ticket_code": ticket_code,
                    "device_id": "scout-device-3",
                    "fingerprint": "trusted-fingerprint",
                },
            },
        )
        self.assertEqual(consume_event["status"], "error")
        self.assertEqual(consume_event["data"]["reason"], "ticket_expired")

    def test_pairing_pake_flow_issues_certificate_and_enforces_allowlist(self) -> None:
        daemon = _build_daemon()
        daemon.start(unlock_secret="unlock-secret-123")
        daemon.register_session(
            session_id="session-trusted",
            node_id="node-alpha",
            fingerprint="trusted-fingerprint",
        )

        issue_event = daemon.execute_ws_command(
            session_id="session-trusted",
            payload={
                "command": "pairing.ticket.issue",
                "args": {
                    "device_label": "Scout Pixel",
                    "relay_hint": "https://relay.example.com",
                    "ttl_seconds": 180,
                },
            },
        )
        ticket = issue_event["data"]["pairing_ticket"]
        device_public_key = "scout-pubkey-001"
        client_nonce = "nonce-client-001"

        begin_event = daemon.execute_ws_command(
            session_id="session-trusted",
            payload={
                "command": "pairing.pake.begin",
                "args": {
                    "ticket_code": ticket["ticket_code"],
                    "device_id": "scout-device-1",
                    "device_label": "Scout Pixel",
                    "fingerprint": "trusted-fingerprint",
                    "device_public_key": device_public_key,
                    "client_nonce": client_nonce,
                },
            },
        )
        self.assertEqual(begin_event["status"], "ok")
        challenge = begin_event["data"]["pake_challenge"]

        client_proof = derive_client_proof(
            ticket_id=ticket["ticket_id"],
            ticket_code=ticket["ticket_code"],
            pake_context=ticket["pake_context"],
            issuer_node_id="node-alpha",
            device_id="scout-device-1",
            device_fingerprint="trusted-fingerprint",
            device_public_key=device_public_key,
            client_nonce=client_nonce,
            server_nonce=challenge["server_nonce"],
        )
        finish_event = daemon.execute_ws_command(
            session_id="session-trusted",
            payload={
                "command": "pairing.pake.finish",
                "args": {
                    "pake_session_id": challenge["pake_session_id"],
                    "client_proof": client_proof,
                },
            },
        )
        self.assertEqual(finish_event["status"], "ok")
        self.assertEqual(finish_event["data"]["pairing_status"], "accepted")
        certificate = finish_event["data"]["device_certificate"]
        self.assertTrue(str(certificate["certificate_serial"]).startswith("CERT-"))
        allowlist_entry = finish_event["data"]["allowlist_entry"]
        self.assertEqual(allowlist_entry["trust_state"], "approved")

        auth_event = daemon.execute_ws_command(
            session_id="session-trusted",
            payload={
                "command": "pairing.auth.check",
                "args": {
                    "device_id": "scout-device-1",
                    "fingerprint": "trusted-fingerprint",
                    "certificate_serial": certificate["certificate_serial"],
                    "device_public_key": device_public_key,
                },
            },
        )
        self.assertEqual(auth_event["status"], "ok")
        self.assertTrue(auth_event["data"]["authorized"])
        self.assertEqual(auth_event["data"]["reason"], "ok")

    def test_pairing_pake_finish_rejects_invalid_proof(self) -> None:
        daemon = _build_daemon()
        daemon.start(unlock_secret="unlock-secret-123")
        daemon.register_session(
            session_id="session-trusted",
            node_id="node-alpha",
            fingerprint="trusted-fingerprint",
        )

        issue_event = daemon.execute_ws_command(
            session_id="session-trusted",
            payload={
                "command": "pairing.ticket.issue",
                "args": {
                    "device_label": "Scout Tablet",
                    "relay_hint": "https://relay.example.com",
                    "ttl_seconds": 180,
                },
            },
        )
        ticket = issue_event["data"]["pairing_ticket"]
        begin_event = daemon.execute_ws_command(
            session_id="session-trusted",
            payload={
                "command": "pairing.pake.begin",
                "args": {
                    "ticket_code": ticket["ticket_code"],
                    "device_id": "scout-device-2",
                    "device_label": "Scout Tablet",
                    "fingerprint": "trusted-fingerprint",
                    "device_public_key": "scout-pubkey-002",
                    "client_nonce": "nonce-client-002",
                },
            },
        )
        challenge = begin_event["data"]["pake_challenge"]
        finish_event = daemon.execute_ws_command(
            session_id="session-trusted",
            payload={
                "command": "pairing.pake.finish",
                "args": {
                    "pake_session_id": challenge["pake_session_id"],
                    "client_proof": "proof-invalid",
                },
            },
        )
        self.assertEqual(finish_event["status"], "error")
        self.assertEqual(finish_event["data"]["reason"], "pake_proof_invalid")

    def test_pairing_revoke_device_tears_down_bound_sessions(self) -> None:
        daemon = _build_daemon()
        daemon.start(unlock_secret="unlock-secret-123")
        daemon.register_session(
            session_id="session-admin",
            node_id="node-alpha",
            fingerprint="trusted-fingerprint",
        )

        certificate_serial = _pair_device_via_pake(
            daemon=daemon,
            session_id="session-admin",
            issuer_node_id="node-alpha",
            device_id="scout-device-3",
            device_label="Scout Fold",
            device_public_key="scout-pubkey-003",
            client_nonce="nonce-client-003",
        )
        daemon.register_session(
            session_id="session-scout",
            node_id="node-scout",
            fingerprint="trusted-fingerprint",
            device_id="scout-device-3",
            certificate_serial=certificate_serial,
        )

        revoke_event = daemon.execute_ws_command(
            session_id="session-admin",
            payload={
                "command": "pairing.revoke_device",
                "args": {
                    "device_id": "scout-device-3",
                    "reason": "manual_test_revoke",
                },
            },
        )
        self.assertEqual(revoke_event["status"], "ok")
        revocation = revoke_event["data"]["revocation"]
        self.assertIn("session-scout", revocation["torn_down_sessions"])
        self.assertIn(certificate_serial, revocation["revoked_certificate_serials"])

        with self.assertRaises(SessionTrustError):
            daemon.execute_ws_command(
                session_id="session-scout",
                payload={"command": "system.health"},
            )

        auth_event = daemon.execute_ws_command(
            session_id="session-admin",
            payload={
                "command": "pairing.auth.check",
                "args": {
                    "device_id": "scout-device-3",
                    "fingerprint": "trusted-fingerprint",
                    "certificate_serial": certificate_serial,
                    "device_public_key": "scout-pubkey-003",
                },
            },
        )
        self.assertEqual(auth_event["status"], "ok")
        self.assertFalse(auth_event["data"]["authorized"])
        self.assertEqual(auth_event["data"]["certificate_status"], "certificate_revoked")

    def test_pairing_auth_rejects_stale_expired_certificate(self) -> None:
        now = datetime(2026, 2, 20, 12, 0, 0, tzinfo=timezone.utc)

        def now_provider() -> datetime:
            return now

        daemon = _build_daemon(
            device_certificates=DeviceCertificateRegistry(now_provider=now_provider)
        )
        daemon.start(unlock_secret="unlock-secret-123")
        daemon.register_session(
            session_id="session-admin",
            node_id="node-alpha",
            fingerprint="trusted-fingerprint",
        )

        certificate_serial = _pair_device_via_pake(
            daemon=daemon,
            session_id="session-admin",
            issuer_node_id="node-alpha",
            device_id="scout-device-stale",
            device_label="Scout Stale",
            device_public_key="scout-pubkey-stale",
            client_nonce="nonce-client-stale",
            certificate_ttl_seconds=30,
        )
        now = datetime(2026, 2, 20, 12, 5, 0, tzinfo=timezone.utc)

        auth_event = daemon.execute_ws_command(
            session_id="session-admin",
            payload={
                "command": "pairing.auth.check",
                "args": {
                    "device_id": "scout-device-stale",
                    "fingerprint": "trusted-fingerprint",
                    "certificate_serial": certificate_serial,
                    "device_public_key": "scout-pubkey-stale",
                },
            },
        )
        self.assertEqual(auth_event["status"], "ok")
        self.assertFalse(auth_event["data"]["authorized"])
        self.assertEqual(auth_event["data"]["certificate_status"], "certificate_expired")

    def test_pairing_pake_begin_rejects_race_conflict(self) -> None:
        daemon = _build_daemon()
        daemon.start(unlock_secret="unlock-secret-123")
        daemon.register_session(
            session_id="session-admin",
            node_id="node-alpha",
            fingerprint="trusted-fingerprint",
        )

        issue_event = daemon.execute_ws_command(
            session_id="session-admin",
            payload={
                "command": "pairing.ticket.issue",
                "args": {
                    "device_label": "Scout Race",
                    "relay_hint": "https://relay.example.com",
                    "ttl_seconds": 180,
                },
            },
        )
        ticket_code = issue_event["data"]["pairing_ticket"]["ticket_code"]

        begin_one = daemon.execute_ws_command(
            session_id="session-admin",
            payload={
                "command": "pairing.pake.begin",
                "args": {
                    "ticket_code": ticket_code,
                    "device_id": "scout-race-device",
                    "device_label": "Scout Race",
                    "fingerprint": "trusted-fingerprint",
                    "device_public_key": "scout-pubkey-race",
                    "client_nonce": "nonce-race-1",
                },
            },
        )
        self.assertEqual(begin_one["status"], "ok")

        begin_two = daemon.execute_ws_command(
            session_id="session-admin",
            payload={
                "command": "pairing.pake.begin",
                "args": {
                    "ticket_code": ticket_code,
                    "device_id": "scout-race-device",
                    "device_label": "Scout Race",
                    "fingerprint": "trusted-fingerprint",
                    "device_public_key": "scout-pubkey-race",
                    "client_nonce": "nonce-race-2",
                },
            },
        )
        self.assertEqual(begin_two["status"], "error")
        self.assertEqual(begin_two["data"]["reason"], "pake_session_conflict")

    def test_pairing_bruteforce_lockout_and_telemetry(self) -> None:
        daemon = _build_daemon(
            pairing_security_policy=PairingSecurityPolicy(
                max_failed_attempts=2,
                lockout_seconds=300,
            )
        )
        daemon.start(unlock_secret="unlock-secret-123")
        daemon.register_session(
            session_id="session-admin",
            node_id="node-alpha",
            fingerprint="trusted-fingerprint",
        )

        issue_event = daemon.execute_ws_command(
            session_id="session-admin",
            payload={
                "command": "pairing.ticket.issue",
                "args": {
                    "device_label": "Scout Lockout",
                    "relay_hint": "https://relay.example.com",
                    "ttl_seconds": 180,
                },
            },
        )
        ticket_code = issue_event["data"]["pairing_ticket"]["ticket_code"]

        for _ in range(2):
            failed_begin = daemon.execute_ws_command(
                session_id="session-admin",
                payload={
                    "command": "pairing.pake.begin",
                    "args": {
                        "ticket_code": ticket_code,
                        "device_id": "scout-lockout-device",
                        "device_label": "Scout Lockout",
                        "fingerprint": "trusted-fingerprint",
                        "device_public_key": "scout-pubkey-lockout",
                    },
                },
            )
            self.assertEqual(failed_begin["status"], "error")
            self.assertEqual(failed_begin["data"]["reason"], "invalid_pake_begin_args")

        locked_begin = daemon.execute_ws_command(
            session_id="session-admin",
            payload={
                "command": "pairing.pake.begin",
                "args": {
                    "ticket_code": ticket_code,
                    "device_id": "scout-lockout-device",
                    "device_label": "Scout Lockout",
                    "fingerprint": "trusted-fingerprint",
                    "device_public_key": "scout-pubkey-lockout",
                    "client_nonce": "nonce-valid-after-lockout",
                },
            },
        )
        self.assertEqual(locked_begin["status"], "error")
        self.assertEqual(locked_begin["data"]["reason"], "pairing_locked_out")
        self.assertIn("lockout_until_unix", locked_begin["data"])

        security_status = daemon.execute_ws_command(
            session_id="session-admin",
            payload={"command": "pairing.security.status"},
        )
        self.assertEqual(security_status["status"], "ok")
        pairing_security = security_status["data"]["pairing_security"]
        self.assertTrue(pairing_security["failure_counts"])
        self.assertTrue(pairing_security["lockouts_until"])


class RustBridgeWiringTests(unittest.TestCase):
    def test_pyo3_bridge_adapter_happy_path(self) -> None:
        fake_module = types.SimpleNamespace(
            evaluate_session_trust=lambda **kwargs: kwargs["fingerprint"]
            == "trusted-fingerprint",
            issue_capability=lambda **kwargs: f"cap::{kwargs['session_id']}::{kwargs['scope']}",
            validate_capability=lambda **kwargs: kwargs["token"].startswith("cap::"),
            execute_citadel_command=lambda **kwargs: {
                "security_boundary": "rust",
                "handled_command": kwargs["command"],
                "arg_count": len(kwargs["args"]),
            },
        )
        bridge = PyO3RustSecurityBridge(fake_module)
        self.assertTrue(
            bridge.evaluate_session_trust("session-1", "node-1", "trusted-fingerprint")
        )
        self.assertTrue(
            bridge.validate_capability("cap::session-1::scope", "scope")
        )
        response = bridge.execute_command(
            decode_command_envelope(
                encode_command_envelope(
                    {"command": "system.health", "args": {"mode": "quick"}}
                )
            )
        )
        self.assertEqual(response["security_boundary"], "rust")

    def test_build_rust_bridge_fallback_and_strict_modes(self) -> None:
        fallback = build_rust_security_bridge(
            module_name="module_does_not_exist_for_test",
            allow_fallback=True,
            fallback_trusted_fingerprints={"trusted"},
        )
        self.assertIsInstance(fallback, InMemoryRustSecurityBridge)

        with self.assertRaises(RustBridgeUnavailableError):
            build_rust_security_bridge(
                module_name="module_does_not_exist_for_test",
                allow_fallback=False,
            )


def _build_daemon(
    hardening_policy: DaemonHardeningPolicy | None = None,
    environment: dict[str, str] | None = None,
    pairing_registry: PairingTicketRegistry | None = None,
    device_certificates: DeviceCertificateRegistry | None = None,
    pairing_security_policy: PairingSecurityPolicy | None = None,
) -> CitadelDaemon:
    bridge = InMemoryRustSecurityBridge(trusted_fingerprints={"trusted-fingerprint"})
    merged_environment = {"CITADEL_DISABLE_INSTANCE_LOCK": "1"}
    if environment is not None:
        merged_environment.update(environment)
    return CitadelDaemon(
        rust_bridge=bridge,
        hardening_policy=hardening_policy,
        environment=merged_environment,
        pairing_registry=pairing_registry,
        device_certificates=device_certificates,
        pairing_security_policy=pairing_security_policy,
    )


def _pair_device_via_pake(
    *,
    daemon: CitadelDaemon,
    session_id: str,
    issuer_node_id: str,
    device_id: str,
    device_label: str,
    device_public_key: str,
    client_nonce: str,
    certificate_ttl_seconds: int = 86_400,
) -> str:
    issue_event = daemon.execute_ws_command(
        session_id=session_id,
        payload={
            "command": "pairing.ticket.issue",
            "args": {
                "device_label": device_label,
                "relay_hint": "https://relay.example.com",
                "ttl_seconds": 180,
            },
        },
    )
    ticket = issue_event["data"]["pairing_ticket"]
    begin_event = daemon.execute_ws_command(
        session_id=session_id,
        payload={
            "command": "pairing.pake.begin",
            "args": {
                "ticket_code": ticket["ticket_code"],
                "device_id": device_id,
                "device_label": device_label,
                "fingerprint": "trusted-fingerprint",
                "device_public_key": device_public_key,
                "client_nonce": client_nonce,
            },
        },
    )
    challenge = begin_event["data"]["pake_challenge"]
    client_proof = derive_client_proof(
        ticket_id=ticket["ticket_id"],
        ticket_code=ticket["ticket_code"],
        pake_context=ticket["pake_context"],
        issuer_node_id=issuer_node_id,
        device_id=device_id,
        device_fingerprint="trusted-fingerprint",
        device_public_key=device_public_key,
        client_nonce=client_nonce,
        server_nonce=challenge["server_nonce"],
    )
    finish_event = daemon.execute_ws_command(
        session_id=session_id,
        payload={
            "command": "pairing.pake.finish",
            "args": {
                "pake_session_id": challenge["pake_session_id"],
                "client_proof": client_proof,
                "certificate_ttl_seconds": certificate_ttl_seconds,
            },
        },
    )
    return str(finish_event["data"]["device_certificate"]["certificate_serial"])


if __name__ == "__main__":
    unittest.main()

"""Phase 6 Step 6.2 duress command-path tests."""

from __future__ import annotations

import unittest

from citadel.daemon.duress import DuressController, DuressPolicy
from citadel.daemon.main import CitadelDaemon
from citadel.daemon.rust_bridge import InMemoryRustSecurityBridge


class DuressSecurityTests(unittest.TestCase):
    def test_duress_pin_enters_decoy_and_emits_silent_signal(self) -> None:
        daemon = _build_daemon()
        daemon.start(unlock_secret="unlock-secret-123")
        daemon.register_session(
            session_id="session-trusted",
            node_id="node-alpha",
            fingerprint="trusted-fingerprint",
        )

        configured = daemon.execute_ws_command(
            session_id="session-trusted",
            payload={
                "command": "duress.configure",
                "args": {"real_pin": "2468", "duress_pin": "9999"},
            },
        )
        self.assertEqual(configured["status"], "ok")
        self.assertTrue(configured["data"]["duress"]["configured"])

        unlocked = daemon.execute_ws_command(
            session_id="session-trusted",
            payload={
                "command": "duress.submit_pin",
                "args": {"pin": "9999", "source": "test_suite"},
            },
        )
        self.assertEqual(unlocked["status"], "ok")
        self.assertTrue(unlocked["data"]["duress"]["decoy_mode_active"])
        self.assertEqual(unlocked["data"]["duress"]["duress_mode"], "decoy")
        self.assertTrue(unlocked["data"]["result"]["silent_signal_emitted"])
        self.assertIn("silent_signal", unlocked["data"]["result"])

        audit = daemon.execute_ws_command(
            session_id="session-trusted",
            payload={"command": "duress.audit", "args": {"limit": 32}},
        )
        self.assertEqual(audit["status"], "ok")
        events = [item["event"] for item in audit["data"]["audit"]]
        self.assertIn("duress_signal_emitted", events)

    def test_decoy_mode_blocks_non_allowlisted_commands(self) -> None:
        daemon = _build_daemon()
        daemon.start(unlock_secret="unlock-secret-123")
        daemon.register_session(
            session_id="session-trusted",
            node_id="node-alpha",
            fingerprint="trusted-fingerprint",
        )

        daemon.execute_ws_command(
            session_id="session-trusted",
            payload={
                "command": "duress.configure",
                "args": {"real_pin": "2468", "duress_pin": "9999"},
            },
        )
        daemon.execute_ws_command(
            session_id="session-trusted",
            payload={
                "command": "duress.submit_pin",
                "args": {"pin": "9999", "source": "test_suite"},
            },
        )

        blocked = daemon.execute_ws_command(
            session_id="session-trusted",
            payload={"command": "system.health"},
        )
        self.assertEqual(blocked["status"], "error")
        self.assertEqual(blocked["data"]["reason"], "duress_decoy_mode_active")
        self.assertTrue(blocked["data"]["duress"]["decoy_mode_active"])

        status = daemon.execute_ws_command(
            session_id="session-trusted",
            payload={"command": "duress.status"},
        )
        self.assertEqual(status["status"], "ok")
        self.assertTrue(status["data"]["duress"]["decoy_mode_active"])

    def test_real_pin_exits_decoy_mode(self) -> None:
        daemon = _build_daemon()
        daemon.start(unlock_secret="unlock-secret-123")
        daemon.register_session(
            session_id="session-trusted",
            node_id="node-alpha",
            fingerprint="trusted-fingerprint",
        )

        daemon.execute_ws_command(
            session_id="session-trusted",
            payload={
                "command": "duress.configure",
                "args": {"real_pin": "2468", "duress_pin": "9999"},
            },
        )
        daemon.execute_ws_command(
            session_id="session-trusted",
            payload={
                "command": "duress.submit_pin",
                "args": {"pin": "9999", "source": "test_suite"},
            },
        )
        restored = daemon.execute_ws_command(
            session_id="session-trusted",
            payload={
                "command": "duress.submit_pin",
                "args": {"pin": "2468", "source": "test_suite"},
            },
        )
        self.assertEqual(restored["status"], "ok")
        self.assertFalse(restored["data"]["duress"]["decoy_mode_active"])
        self.assertEqual(restored["data"]["duress"]["duress_mode"], "normal")
        self.assertFalse(restored["data"]["result"]["silent_signal_emitted"])

        allowed = daemon.execute_ws_command(
            session_id="session-trusted",
            payload={"command": "system.health"},
        )
        self.assertEqual(allowed["status"], "ok")
        self.assertEqual(allowed["data"]["security_boundary"], "rust")

    def test_duress_pin_lockout_after_failed_attempts(self) -> None:
        daemon = _build_daemon(
            duress_policy=DuressPolicy(max_failed_attempts=2, lockout_seconds=120)
        )
        daemon.start(unlock_secret="unlock-secret-123")
        daemon.register_session(
            session_id="session-trusted",
            node_id="node-alpha",
            fingerprint="trusted-fingerprint",
        )

        daemon.execute_ws_command(
            session_id="session-trusted",
            payload={
                "command": "duress.configure",
                "args": {"real_pin": "2468", "duress_pin": "9999"},
            },
        )

        first_failure = daemon.execute_ws_command(
            session_id="session-trusted",
            payload={"command": "duress.submit_pin", "args": {"pin": "0000"}},
        )
        self.assertEqual(first_failure["status"], "error")
        self.assertEqual(first_failure["data"]["reason"], "duress_invalid_pin")

        lockout = daemon.execute_ws_command(
            session_id="session-trusted",
            payload={"command": "duress.submit_pin", "args": {"pin": "1111"}},
        )
        self.assertEqual(lockout["status"], "error")
        self.assertEqual(lockout["data"]["reason"], "duress_locked_out")
        self.assertIsNotNone(lockout["data"]["duress"]["lockout_until_unix"])

        still_locked = daemon.execute_ws_command(
            session_id="session-trusted",
            payload={"command": "duress.submit_pin", "args": {"pin": "2468"}},
        )
        self.assertEqual(still_locked["status"], "error")
        self.assertEqual(still_locked["data"]["reason"], "duress_locked_out")


def _build_daemon(duress_policy: DuressPolicy | None = None) -> CitadelDaemon:
    bridge = InMemoryRustSecurityBridge(trusted_fingerprints={"trusted-fingerprint"})
    duress_controller = DuressController(policy=duress_policy or DuressPolicy())
    return CitadelDaemon(
        rust_bridge=bridge,
        duress_controller=duress_controller,
        environment={"CITADEL_DISABLE_INSTANCE_LOCK": "1"},
    )


if __name__ == "__main__":
    unittest.main()

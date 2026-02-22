"""Phase 5.4 sync-engine and daemon command integration tests."""

from __future__ import annotations

import unittest

from citadel.daemon.main import CitadelDaemon
from citadel.daemon.rust_bridge import InMemoryRustSecurityBridge


class CitadelDaemonSyncTests(unittest.TestCase):
    def test_line_health_transparency_states_are_reported(self) -> None:
        daemon = _build_daemon()
        daemon.start(unlock_secret="unlock-secret-123")
        daemon.register_session(
            session_id="session-admin",
            node_id="node-alpha",
            fingerprint="trusted-fingerprint",
        )

        suspended = daemon.execute_ws_command(
            session_id="session-admin",
            payload={
                "command": "citadel.sync_state",
                "args": {
                    "line_health": "suspended_by_os",
                    "tunnel_healthy": False,
                },
            },
        )
        self.assertEqual(suspended["status"], "ok")
        self.assertEqual(suspended["data"]["line_health_ux"], "suspended_by_os")

        status = daemon.execute_ws_command(
            session_id="session-admin",
            payload={"command": "daemon.status"},
        )
        self.assertEqual(status["status"], "ok")
        self.assertEqual(status["data"]["line_health_ux"], "suspended_by_os")
        self.assertTrue(status["data"]["line_health_history"])

    def test_sync_enqueue_pull_and_ack_checkpoint(self) -> None:
        daemon = _build_daemon()
        daemon.start(unlock_secret="unlock-secret-123")
        daemon.register_session(
            session_id="session-admin",
            node_id="node-alpha",
            fingerprint="trusted-fingerprint",
        )

        enqueue_one = daemon.execute_ws_command(
            session_id="session-admin",
            payload={
                "command": "sync.enqueue_event",
                "args": {
                    "thread_id": "conversation-main",
                    "event_id": "evt-1",
                    "payload": {"body": "first"},
                },
            },
        )
        self.assertEqual(enqueue_one["status"], "ok")
        sequence_one = enqueue_one["data"]["sync_event"]["sequence_id"]
        self.assertEqual(sequence_one, 1)

        enqueue_duplicate = daemon.execute_ws_command(
            session_id="session-admin",
            payload={
                "command": "sync.enqueue_event",
                "args": {
                    "thread_id": "conversation-main",
                    "event_id": "evt-1",
                    "payload": {"body": "first"},
                },
            },
        )
        self.assertEqual(enqueue_duplicate["status"], "ok")
        self.assertEqual(
            enqueue_duplicate["data"]["sync_event"]["sequence_id"],
            sequence_one,
        )

        pull = daemon.execute_ws_command(
            session_id="session-admin",
            payload={
                "command": "sync.pull_events",
                "args": {
                    "thread_id": "conversation-main",
                    "from_sequence_id": 1,
                    "max_events": 128,
                },
            },
        )
        self.assertEqual(pull["status"], "ok")
        self.assertEqual(len(pull["data"]["sync_events"]), 1)
        self.assertEqual(pull["data"]["sync_events"][0]["event_id"], "evt-1")

        ack = daemon.execute_ws_command(
            session_id="session-admin",
            payload={
                "command": "sync.ack_checkpoint",
                "args": {
                    "device_id": "scout-device-1",
                    "thread_id": "conversation-main",
                    "sequence_id": 1,
                },
            },
        )
        self.assertEqual(ack["status"], "ok")
        self.assertFalse(ack["data"]["resync_pending"])

    def test_long_partition_pull_recovery_and_hash(self) -> None:
        daemon = _build_daemon()
        daemon.start(unlock_secret="unlock-secret-123")
        daemon.register_session(
            session_id="session-admin",
            node_id="node-alpha",
            fingerprint="trusted-fingerprint",
        )

        for idx in range(1, 6):
            enqueue = daemon.execute_ws_command(
                session_id="session-admin",
                payload={
                    "command": "sync.enqueue_event",
                    "args": {
                        "thread_id": "conversation-main",
                        "event_id": f"evt-{idx}",
                        "payload": {"body": f"message-{idx}"},
                    },
                },
            )
            self.assertEqual(enqueue["status"], "ok")

        # Device was previously synced through sequence 2.
        ack_stale = daemon.execute_ws_command(
            session_id="session-admin",
            payload={
                "command": "sync.ack_checkpoint",
                "args": {
                    "device_id": "scout-device-2",
                    "thread_id": "conversation-main",
                    "sequence_id": 2,
                },
            },
        )
        self.assertEqual(ack_stale["status"], "ok")
        self.assertTrue(ack_stale["data"]["resync_pending"])

        pull_missed = daemon.execute_ws_command(
            session_id="session-admin",
            payload={
                "command": "sync.pull_events",
                "args": {
                    "thread_id": "conversation-main",
                    "from_sequence_id": 3,
                    "max_events": 128,
                },
            },
        )
        self.assertEqual(pull_missed["status"], "ok")
        self.assertEqual(len(pull_missed["data"]["sync_events"]), 3)
        self.assertFalse(pull_missed["data"]["has_more"])

        ack_recovered = daemon.execute_ws_command(
            session_id="session-admin",
            payload={
                "command": "sync.ack_checkpoint",
                "args": {
                    "device_id": "scout-device-2",
                    "thread_id": "conversation-main",
                    "sequence_id": 5,
                },
            },
        )
        self.assertEqual(ack_recovered["status"], "ok")
        self.assertFalse(ack_recovered["data"]["resync_pending"])

        status = daemon.execute_ws_command(
            session_id="session-admin",
            payload={"command": "sync.status"},
        )
        self.assertEqual(status["status"], "ok")
        self.assertTrue(status["data"]["sync"]["threads"])
        checkpoints = status["data"]["sync"]["checkpoints"]
        self.assertTrue(
            any(
                item["device_id"] == "scout-device-2"
                and item["thread_id"] == "conversation-main"
                and item["sequence_id"] == 5
                for item in checkpoints
            )
        )

        hash_event = daemon.execute_ws_command(
            session_id="session-admin",
            payload={
                "command": "sync.state_hash",
                "args": {"thread_id": "conversation-main"},
            },
        )
        self.assertEqual(hash_event["status"], "ok")
        self.assertTrue(hash_event["data"]["state_hash"])


def _build_daemon() -> CitadelDaemon:
    bridge = InMemoryRustSecurityBridge(trusted_fingerprints={"trusted-fingerprint"})
    return CitadelDaemon(
        rust_bridge=bridge,
        environment={"CITADEL_DISABLE_INSTANCE_LOCK": "1"},
    )


if __name__ == "__main__":
    unittest.main()

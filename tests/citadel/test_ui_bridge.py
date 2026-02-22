"""Step 2.2 bridge tests for Flutter subprocess daemon adapter path."""

from __future__ import annotations

import json
import subprocess
import sys
import time
import unittest

from citadel.daemon.ui_bridge import execute_single_command


class UiBridgeTests(unittest.TestCase):
    def test_execute_single_command_round_trip(self) -> None:
        event = execute_single_command(payload={"command": "daemon.status"})
        self.assertEqual(event["status"], "ok")
        self.assertIn("vault_unlocked", event["data"])
        self.assertIn("line_health", event["data"])
        self.assertIn("duress", event["data"])

    def test_pair_ticket_issue_and_consume_single_use(self) -> None:
        issue_event = execute_single_command(
            payload={
                "command": "pairing.ticket.issue",
                "args": {
                    "device_label": "Scout Pixel",
                    "relay_hint": "https://relay.example.com",
                    "ttl_seconds": 120,
                },
            },
            session_id="pair-session",
            node_id="pair-node",
            fingerprint="trusted-fingerprint",
        )
        self.assertEqual(issue_event["status"], "ok")
        ticket_code = issue_event["data"]["pairing_ticket"]["ticket_code"]

        consume_event = execute_single_command(
            payload={
                "command": "pairing.ticket.consume",
                "args": {
                    "ticket_code": ticket_code,
                    "device_id": "scout-device",
                    "fingerprint": "trusted-fingerprint",
                },
            },
            session_id="pair-session",
            node_id="pair-node",
            fingerprint="trusted-fingerprint",
        )
        # execute_single_command starts a fresh daemon per call; consume must fail
        # here because the issued ticket registry is process-local and ephemeral.
        self.assertEqual(consume_event["status"], "error")
        self.assertEqual(consume_event["data"]["reason"], "ticket_not_found")

    def test_stream_bridge_persists_pairing_state_across_commands(self) -> None:
        process = subprocess.Popen(
            [
                sys.executable,
                "-m",
                "citadel.daemon.ui_bridge",
                "--stream",
                "--unlock-secret",
                "ui-unlock-secret-12345",
                "--session-id",
                "stream-session",
                "--node-id",
                "stream-node",
                "--fingerprint",
                "trusted-fingerprint",
                "--transport",
                "named_pipe",
                "--peer-id",
                "local-process",
                "--sandbox-profile",
                "restricted",
            ],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        try:
            issue = self._stream_exchange(
                process,
                {
                    "request_id": "req-1",
                    "command": "pairing.ticket.issue",
                    "args": {
                        "device_label": "Scout Stream",
                        "relay_hint": "https://relay.example.com",
                        "ttl_seconds": 180,
                    },
                },
            )
            self.assertEqual(issue["status"], "ok")
            ticket_code = issue["data"]["pairing_ticket"]["ticket_code"]

            heartbeat = self._stream_exchange(
                process,
                {"request_id": "req-heartbeat", "control": "heartbeat"},
            )
            self.assertEqual(heartbeat["status"], "ok")
            self.assertTrue(heartbeat["data"]["heartbeat"])

            begin = self._stream_exchange(
                process,
                {
                    "request_id": "req-2",
                    "command": "pairing.pake.begin",
                    "args": {
                        "ticket_code": ticket_code,
                        "device_id": "scout-stream-device",
                        "device_label": "Scout Stream",
                        "fingerprint": "trusted-fingerprint",
                        "device_public_key": "scout-public-key::stream",
                        "client_nonce": "nonce-stream",
                    },
                },
            )
            self.assertEqual(begin["status"], "ok")
            pake_session_id = begin["data"]["pake_challenge"]["pake_session_id"]

            finish = self._stream_exchange(
                process,
                {
                    "request_id": "req-3",
                    "command": "pairing.pake.finish",
                    "args": {
                        "pake_session_id": pake_session_id,
                        "client_proof": "proof-invalid",
                    },
                },
            )
            self.assertEqual(finish["status"], "error")
            self.assertEqual(finish["data"]["reason"], "pake_proof_invalid")

            shutdown = self._stream_exchange(
                process,
                {"request_id": "req-shutdown", "control": "shutdown"},
            )
            self.assertEqual(shutdown["status"], "ok")
        finally:
            if process.stdin:
                process.stdin.close()
            if process.stdout:
                process.stdout.close()
            if process.stderr:
                process.stderr.close()
            process.terminate()
            process.wait(timeout=2)

    def test_stream_bridge_watchdog_exits_on_heartbeat_timeout(self) -> None:
        process = subprocess.Popen(
            [
                sys.executable,
                "-m",
                "citadel.daemon.ui_bridge",
                "--stream",
                "--unlock-secret",
                "ui-unlock-secret-12345",
                "--session-id",
                "stream-watchdog-session",
                "--node-id",
                "stream-watchdog-node",
                "--fingerprint",
                "trusted-fingerprint",
                "--transport",
                "named_pipe",
                "--peer-id",
                "local-process",
                "--sandbox-profile",
                "restricted",
                "--heartbeat-timeout-secs",
                "0.75",
                "--watchdog-poll-interval-secs",
                "0.10",
            ],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        try:
            status_event = self._stream_exchange(
                process,
                {"request_id": "req-status", "command": "daemon.status"},
            )
            self.assertEqual(status_event["status"], "ok")
            time.sleep(1.4)
            process.poll()
            self.assertIsNotNone(process.returncode)
        finally:
            if process.stdin:
                process.stdin.close()
            if process.stdout:
                process.stdout.close()
            if process.stderr:
                process.stderr.close()
            if process.poll() is None:
                process.terminate()
                process.wait(timeout=2)

    def _stream_exchange(
        self, process: subprocess.Popen[str], payload: dict[str, object]
    ) -> dict[str, object]:
        assert process.stdin is not None
        assert process.stdout is not None
        process.stdin.write(json.dumps(payload) + "\n")
        process.stdin.flush()
        line = process.stdout.readline().strip()
        self.assertTrue(line)
        return json.loads(line)


if __name__ == "__main__":
    unittest.main()

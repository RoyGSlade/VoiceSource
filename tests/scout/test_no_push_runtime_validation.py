from __future__ import annotations

import json
import tempfile
import unittest
from pathlib import Path

from tests.scout.validate_no_push_runtime import build_runtime_report


class NoPushRuntimeValidationTests(unittest.TestCase):
    def test_runtime_report_passes_when_endpoints_are_clean(self) -> None:
        with tempfile.TemporaryDirectory() as temp_dir:
            root = Path(temp_dir)
            endpoints_file = root / "runtime_endpoints.txt"
            endpoints_file.write_text(
                "relay.example.com\n10.0.0.25\n",
                encoding="utf-8",
            )

            report = build_runtime_report(endpoints_file=endpoints_file)
            self.assertEqual(report["status"], "pass")
            self.assertFalse(report["endpoint_summary"]["findings"])
            self.assertTrue(report["requirements"]["no_push_endpoints"])

    def test_runtime_report_fails_when_banned_endpoint_is_present(self) -> None:
        with tempfile.TemporaryDirectory() as temp_dir:
            root = Path(temp_dir)
            endpoints_file = root / "runtime_endpoints.txt"
            endpoints_file.write_text(
                "firebase.googleapis.com\nrelay.example.com\n",
                encoding="utf-8",
            )

            report = build_runtime_report(endpoints_file=endpoints_file)
            self.assertEqual(report["status"], "fail")
            findings = report["endpoint_summary"]["findings"]
            self.assertTrue(findings)
            self.assertEqual(findings[0]["pattern"], "firebase.googleapis.com")

    def test_runtime_report_fails_when_line_health_coverage_required_but_missing(self) -> None:
        with tempfile.TemporaryDirectory() as temp_dir:
            root = Path(temp_dir)
            endpoints_file = root / "runtime_endpoints.txt"
            endpoints_file.write_text("relay.example.com\n", encoding="utf-8")

            report = build_runtime_report(
                endpoints_file=endpoints_file,
                require_line_health_coverage=True,
            )
            self.assertEqual(report["status"], "fail")
            self.assertFalse(report["requirements"]["line_health_coverage"])

    def test_runtime_report_passes_with_required_line_health_coverage(self) -> None:
        with tempfile.TemporaryDirectory() as temp_dir:
            root = Path(temp_dir)
            endpoints_file = root / "runtime_endpoints.txt"
            endpoints_file.write_text("relay.example.com\n", encoding="utf-8")

            line_health_file = root / "line_health.json"
            line_health_file.write_text(
                json.dumps(
                    {
                        "events": [
                            {"state": "online", "timestamp_unix_ms": 1000},
                            {"state": "degraded", "timestamp_unix_ms": 2000},
                            {"state": "offline", "timestamp_unix_ms": 3000},
                            {"state": "online", "timestamp_unix_ms": 4000},
                        ]
                    }
                ),
                encoding="utf-8",
            )

            report = build_runtime_report(
                endpoints_file=endpoints_file,
                line_health_file=line_health_file,
                require_line_health_coverage=True,
            )
            self.assertEqual(report["status"], "pass")
            self.assertTrue(report["requirements"]["line_health_coverage"])
            summary = report["line_health_summary"]
            self.assertIsNotNone(summary)
            self.assertTrue(summary["has_required_states"])
            self.assertTrue(summary["has_recovery_transition"])

    def test_runtime_report_fails_when_transparency_states_required_but_missing(self) -> None:
        with tempfile.TemporaryDirectory() as temp_dir:
            root = Path(temp_dir)
            endpoints_file = root / "runtime_endpoints.txt"
            endpoints_file.write_text("relay.example.com\n", encoding="utf-8")

            line_health_file = root / "line_health.json"
            line_health_file.write_text(
                json.dumps(
                    {
                        "events": [
                            {"state": "online", "timestamp_unix_ms": 1000},
                            {"state": "degraded", "timestamp_unix_ms": 2000},
                            {"state": "offline", "timestamp_unix_ms": 3000},
                            {"state": "online", "timestamp_unix_ms": 4000},
                        ]
                    }
                ),
                encoding="utf-8",
            )

            report = build_runtime_report(
                endpoints_file=endpoints_file,
                line_health_file=line_health_file,
                require_line_health_coverage=True,
                require_transparency_states=True,
            )
            self.assertEqual(report["status"], "fail")
            self.assertFalse(report["requirements"]["line_health_transparency"])

    def test_runtime_report_passes_with_required_transparency_states(self) -> None:
        with tempfile.TemporaryDirectory() as temp_dir:
            root = Path(temp_dir)
            endpoints_file = root / "runtime_endpoints.txt"
            endpoints_file.write_text("relay.example.com\n", encoding="utf-8")

            line_health_file = root / "line_health.json"
            line_health_file.write_text(
                json.dumps(
                    {
                        "events": [
                            {"state": "online", "timestamp_unix_ms": 1000},
                            {"state": "suspended_by_os", "timestamp_unix_ms": 1500},
                            {"state": "offline", "timestamp_unix_ms": 2000},
                            {"state": "resync_pending", "timestamp_unix_ms": 2500},
                            {"state": "degraded", "timestamp_unix_ms": 3000},
                            {"state": "online", "timestamp_unix_ms": 4000},
                        ]
                    }
                ),
                encoding="utf-8",
            )

            report = build_runtime_report(
                endpoints_file=endpoints_file,
                line_health_file=line_health_file,
                require_line_health_coverage=True,
                require_transparency_states=True,
            )
            self.assertEqual(report["status"], "pass")
            self.assertTrue(report["requirements"]["line_health_transparency"])


if __name__ == "__main__":
    unittest.main()

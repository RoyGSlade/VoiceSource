from __future__ import annotations

import json
import tempfile
import unittest
from pathlib import Path

from tests.security.validate_traffic_camouflage import build_camouflage_report


class TrafficCamouflageValidationTests(unittest.TestCase):
    def test_camouflage_report_passes_for_flattened_modes(self) -> None:
        with tempfile.TemporaryDirectory() as temp_dir:
            trace_path = Path(temp_dir) / "trace.json"
            trace_path.write_text(
                json.dumps({"events": _build_flattened_trace()}),
                encoding="utf-8",
            )

            report = build_camouflage_report(
                trace_file=trace_path,
                max_mode_variance=0.25,
                max_classifier_accuracy=0.60,
                max_payload_span_bytes=12,
            )
            self.assertEqual(report["status"], "pass")
            self.assertTrue(report["requirements"]["payload_normalized"])
            self.assertTrue(report["requirements"]["mode_variance"])
            self.assertTrue(report["requirements"]["classifier_resistance"])

    def test_camouflage_report_fails_for_separable_modes(self) -> None:
        with tempfile.TemporaryDirectory() as temp_dir:
            trace_path = Path(temp_dir) / "trace.json"
            trace_path.write_text(
                json.dumps({"events": _build_separable_trace()}),
                encoding="utf-8",
            )

            report = build_camouflage_report(
                trace_file=trace_path,
                max_mode_variance=0.25,
                max_classifier_accuracy=0.60,
                max_payload_span_bytes=12,
            )
            self.assertEqual(report["status"], "fail")
            self.assertFalse(report["requirements"]["mode_variance"])
            self.assertFalse(report["requirements"]["classifier_resistance"])


def _build_flattened_trace() -> list[dict[str, int | str]]:
    events: list[dict[str, int | str]] = []
    base = 1_770_000_000_000
    for mode_index, mode in enumerate(("talk", "mute", "idle")):
        timestamp = base + (mode_index * 3)
        for idx in range(30):
            events.append(
                {
                    "mode": mode,
                    "timestamp_unix_ms": timestamp,
                    "payload_bytes": 256 + ((idx % 5) - 2),
                }
            )
            timestamp += 20 + ((idx % 3) - 1)
    return events


def _build_separable_trace() -> list[dict[str, int | str]]:
    events: list[dict[str, int | str]] = []
    for mode, start, gap, payload in (
        ("talk", 1_770_001_000_000, 20, 320),
        ("mute", 1_770_002_000_000, 60, 180),
        ("idle", 1_770_003_000_000, 120, 64),
    ):
        timestamp = start
        for _ in range(30):
            events.append(
                {
                    "mode": mode,
                    "timestamp_unix_ms": timestamp,
                    "payload_bytes": payload,
                }
            )
            timestamp += gap
    return events


if __name__ == "__main__":
    unittest.main()

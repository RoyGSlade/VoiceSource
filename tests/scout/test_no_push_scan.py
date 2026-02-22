from __future__ import annotations

import tempfile
import unittest
from pathlib import Path

from tests.scout.scan_no_push_dependencies import build_report


class NoPushScanTests(unittest.TestCase):
    def test_scan_passes_on_non_push_content(self) -> None:
        with tempfile.TemporaryDirectory() as temp_dir:
            root = Path(temp_dir)
            clean_file = root / "pubspec.yaml"
            clean_file.write_text(
                "dependencies:\n  flutter:\n    sdk: flutter\n",
                encoding="utf-8",
            )
            report = build_report([clean_file])
            self.assertEqual(report["status"], "pass")
            self.assertEqual(report["findings"], [])

    def test_scan_fails_on_push_content(self) -> None:
        with tempfile.TemporaryDirectory() as temp_dir:
            root = Path(temp_dir)
            flagged_file = root / "pubspec.yaml"
            flagged_file.write_text(
                "dependencies:\n  firebase_messaging: ^15.0.0\n",
                encoding="utf-8",
            )
            report = build_report([flagged_file])
            self.assertEqual(report["status"], "fail")
            findings = report["findings"]
            self.assertTrue(findings)
            self.assertIn("firebase_messaging", findings[0]["pattern"])


if __name__ == "__main__":
    unittest.main()

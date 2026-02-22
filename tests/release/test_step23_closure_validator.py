"""Step 2.3 closure validator tests."""

from __future__ import annotations

import json
import tempfile
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path

from ci.release.validate_step23_closure import validate_reports


class Step23ClosureValidatorTests(unittest.TestCase):
    def test_validate_reports_fails_when_os_reports_missing(self) -> None:
        with tempfile.TemporaryDirectory() as temp_dir:
            result = validate_reports(Path(temp_dir))
            self.assertEqual(result["status"], "fail")
            self.assertIn("Windows", result["missing_os_reports"])
            self.assertIn("Darwin", result["missing_os_reports"])
            self.assertIn("Linux", result["missing_os_reports"])

    def test_validate_reports_passes_when_all_os_checks_are_true(self) -> None:
        with tempfile.TemporaryDirectory() as temp_dir:
            root = Path(temp_dir)
            for os_name in ("windows", "darwin", "linux"):
                payload = {
                    "checks": {
                        "artifact_built": True,
                        "manifest_verified": True,
                        "preflight_passed": True,
                    },
                    "backend_decision": {"selected_backend": "pyinstaller"},
                }
                (root / f"{os_name}.json").write_text(
                    json.dumps(payload),
                    encoding="utf-8",
                )

            result = validate_reports(root)
            self.assertEqual(result["status"], "pass")
            self.assertTrue(result["all_os_reports_present"])
            self.assertEqual(result["failures"], [])

    def test_validate_reports_passes_with_waiver_for_missing_os_reports(self) -> None:
        with tempfile.TemporaryDirectory() as temp_dir:
            root = Path(temp_dir)
            windows_payload = {
                "checks": {
                    "artifact_built": True,
                    "manifest_verified": True,
                    "preflight_passed": True,
                },
                "backend_decision": {"selected_backend": "pyinstaller"},
            }
            (root / "windows.json").write_text(
                json.dumps(windows_payload),
                encoding="utf-8",
            )
            waiver_payload = {
                "waivers": {
                    "Darwin": {
                        "owner": "release-engineering",
                        "reason": "pending clean machine slot",
                        "expires_on": (datetime.now(timezone.utc).date() + timedelta(days=7)).isoformat(),
                    },
                    "Linux": {
                        "owner": "release-engineering",
                        "reason": "pending clean machine slot",
                        "expires_on": (datetime.now(timezone.utc).date() + timedelta(days=7)).isoformat(),
                    },
                }
            }
            waiver_path = root / "waivers.json"
            waiver_path.write_text(json.dumps(waiver_payload), encoding="utf-8")

            result = validate_reports(root, waiver_file=waiver_path)
            self.assertEqual(result["status"], "pass_with_waiver")
            self.assertFalse(result["all_os_reports_present"])
            self.assertEqual(result["missing_os_reports"], [])
            self.assertEqual(result["waiver_issues"], [])
            self.assertEqual(set(result["waived_os_reports"]), {"Darwin", "Linux"})

    def test_validate_reports_fails_when_waiver_is_expired(self) -> None:
        with tempfile.TemporaryDirectory() as temp_dir:
            root = Path(temp_dir)
            windows_payload = {
                "checks": {
                    "artifact_built": True,
                    "manifest_verified": True,
                    "preflight_passed": True,
                },
                "backend_decision": {"selected_backend": "pyinstaller"},
            }
            (root / "windows.json").write_text(
                json.dumps(windows_payload),
                encoding="utf-8",
            )
            waiver_payload = {
                "waivers": {
                    "Darwin": {
                        "owner": "release-engineering",
                        "reason": "expired test waiver",
                        "expires_on": (datetime.now(timezone.utc).date() - timedelta(days=1)).isoformat(),
                    },
                    "Linux": {
                        "owner": "release-engineering",
                        "reason": "expired test waiver",
                        "expires_on": (datetime.now(timezone.utc).date() - timedelta(days=1)).isoformat(),
                    },
                }
            }
            waiver_path = root / "waivers.json"
            waiver_path.write_text(json.dumps(waiver_payload), encoding="utf-8")

            result = validate_reports(root, waiver_file=waiver_path)
            self.assertEqual(result["status"], "fail")
            self.assertIn("Darwin", result["missing_os_reports"])
            self.assertIn("Linux", result["missing_os_reports"])
            self.assertNotEqual(result["waiver_issues"], [])


if __name__ == "__main__":
    unittest.main()

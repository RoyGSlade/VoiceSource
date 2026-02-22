"""Step 2.3 packaging tool tests."""

from __future__ import annotations

import json
import tempfile
import unittest
from pathlib import Path

from build.nuitka.select_backend import select_backend
from ci.release.generate_manifest import build_manifest
from ci.release.verify_manifest import main as verify_manifest_main


class PackagingToolTests(unittest.TestCase):
    def test_manifest_generation_and_verification(self) -> None:
        with tempfile.TemporaryDirectory() as temp_dir:
            root = Path(temp_dir)
            artifact = root / "artifact.bin"
            artifact.write_bytes(b"voicesource-phase2")

            manifest = build_manifest(artifacts=[artifact], release_id="test-release")
            manifest_path = root / "manifest.json"
            manifest_path.write_text(json.dumps(manifest), encoding="utf-8")

            exit_code = _invoke_verify_manifest(manifest_path)
            self.assertEqual(exit_code, 0)

    def test_fallback_policy_selects_nuitka_when_threshold_exceeded(self) -> None:
        decision = select_backend(
            {
                "pyinstaller_thresholds": {
                    "max_bundle_size_mb": 100,
                    "max_startup_time_ms": 2500,
                },
                "fallback_backend": "nuitka",
            },
            {
                "bundle_size_mb": 120,
                "startup_time_ms": 2000,
            },
        )
        self.assertTrue(decision["fallback_triggered"])
        self.assertEqual(decision["selected_backend"], "nuitka")

    def test_fallback_policy_keeps_pyinstaller_when_within_threshold(self) -> None:
        decision = select_backend(
            {
                "pyinstaller_thresholds": {
                    "max_bundle_size_mb": 100,
                    "max_startup_time_ms": 2500,
                },
                "fallback_backend": "nuitka",
            },
            {
                "bundle_size_mb": 80,
                "startup_time_ms": 1400,
            },
        )
        self.assertFalse(decision["fallback_triggered"])
        self.assertEqual(decision["selected_backend"], "pyinstaller")


def _invoke_verify_manifest(manifest_path: Path) -> int:
    import sys

    previous_argv = list(sys.argv)
    try:
        sys.argv = ["verify_manifest.py", "--manifest", str(manifest_path)]
        return int(verify_manifest_main())
    finally:
        sys.argv = previous_argv


if __name__ == "__main__":
    unittest.main()

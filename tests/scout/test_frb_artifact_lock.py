from __future__ import annotations

import subprocess
import sys
import unittest
from pathlib import Path


class FrbArtifactLockTests(unittest.TestCase):
    def test_frb_artifacts_are_locked_and_up_to_date(self) -> None:
        repo_root = Path(__file__).resolve().parents[2]
        generator = repo_root / "scout/flutter_rust_bridge/generate_bridge_artifacts.py"
        result = subprocess.run(
            [sys.executable, str(generator), "--check"],
            cwd=repo_root,
            check=False,
            capture_output=True,
            text=True,
        )
        if result.returncode != 0:
            self.fail(
                "FRB artifact lock check failed.\n"
                f"stdout:\n{result.stdout}\n"
                f"stderr:\n{result.stderr}"
            )


if __name__ == "__main__":
    unittest.main()

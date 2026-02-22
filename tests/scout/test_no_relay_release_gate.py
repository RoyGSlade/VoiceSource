from __future__ import annotations

import unittest

from tests.scout.enforce_no_relay_release_gate import evaluate_release_gate


class NoRelayReleaseGateTests(unittest.TestCase):
    def test_release_gate_passes_with_all_requirements_true(self) -> None:
        ok, issues = evaluate_release_gate(
            {
                "status": "pass",
                "requirements": {
                    "no_push_endpoints": True,
                    "line_health_coverage": True,
                    "line_health_transparency": True,
                },
            }
        )
        self.assertTrue(ok)
        self.assertFalse(issues)

    def test_release_gate_fails_when_transparency_requirement_missing(self) -> None:
        ok, issues = evaluate_release_gate(
            {
                "status": "pass",
                "requirements": {
                    "no_push_endpoints": True,
                    "line_health_coverage": True,
                    "line_health_transparency": False,
                },
            }
        )
        self.assertFalse(ok)
        self.assertIn("line_health_transparency requirement failed", issues)


if __name__ == "__main__":
    unittest.main()

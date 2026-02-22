from __future__ import annotations

import unittest

from ci.release.enforce_phase6_security_gate import evaluate_phase6_gate


class Phase6SecurityGateTests(unittest.TestCase):
    def test_gate_passes_when_controls_are_true_and_criticals_closed(self) -> None:
        ok, issues = evaluate_phase6_gate(
            {
                "controls": {
                    "traffic_camouflage_validated": True,
                    "duress_flow_validated": True,
                    "ratchet_rotation_validated": True,
                },
                "findings": [
                    {"id": "RT-001", "severity": "critical", "status": "resolved"},
                    {"id": "RT-002", "severity": "high", "status": "open"},
                ],
            }
        )
        self.assertTrue(ok)
        self.assertEqual(issues, [])

    def test_gate_fails_when_required_control_missing(self) -> None:
        ok, issues = evaluate_phase6_gate(
            {
                "controls": {
                    "traffic_camouflage_validated": True,
                    "duress_flow_validated": False,
                    "ratchet_rotation_validated": True,
                },
                "findings": [],
            }
        )
        self.assertFalse(ok)
        self.assertIn("duress_flow_validated control is not satisfied", issues)

    def test_gate_fails_on_unresolved_critical_finding(self) -> None:
        ok, issues = evaluate_phase6_gate(
            {
                "controls": {
                    "traffic_camouflage_validated": True,
                    "duress_flow_validated": True,
                    "ratchet_rotation_validated": True,
                },
                "findings": [
                    {"id": "RT-007", "severity": "critical", "status": "open"},
                ],
            }
        )
        self.assertFalse(ok)
        self.assertIn("RT-007: unresolved critical finding status `open`", issues)

    def test_gate_requires_signed_acceptance_for_critical_acceptance(self) -> None:
        ok, issues = evaluate_phase6_gate(
            {
                "controls": {
                    "traffic_camouflage_validated": True,
                    "duress_flow_validated": True,
                    "ratchet_rotation_validated": True,
                },
                "findings": [
                    {"id": "RT-010", "severity": "critical", "status": "accepted"},
                ],
            }
        )
        self.assertFalse(ok)
        self.assertIn(
            "RT-010: critical acceptance requires accepted_by and acceptance_ref",
            issues,
        )


if __name__ == "__main__":
    unittest.main()

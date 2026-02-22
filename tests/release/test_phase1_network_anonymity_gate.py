from __future__ import annotations

import unittest

from ci.release.enforce_phase1_network_anonymity_gate import (
    evaluate_cargo_audit_gate,
    evaluate_geiger_unsafe_gate,
    evaluate_lockfile_pins,
    evaluate_workspace_patch_config,
    parse_geiger_output,
)


class Phase1NetworkAnonymityGateTests(unittest.TestCase):
    def test_geiger_gate_enforces_only_target_crates(self) -> None:
        issues = evaluate_geiger_unsafe_gate(
            unsafe_counts={
                "yosemite": 0,
                "emissary-core": 0,
                "tokio": 42,
                "ring": 99,
            }
        )
        self.assertEqual(issues, [])

    def test_geiger_gate_fails_when_target_crate_has_unsafe(self) -> None:
        issues = evaluate_geiger_unsafe_gate(
            unsafe_counts={
                "yosemite": 2,
                "emissary-core": 0,
            }
        )
        self.assertIn(
            "crate `yosemite` has unsafe count `2` (expected zero)",
            issues,
        )

    def test_cargo_audit_gate_flags_only_high_and_critical(self) -> None:
        issues = evaluate_cargo_audit_gate(
            {
                "vulnerabilities": {
                    "list": [
                        {
                            "advisory": {"id": "RUSTSEC-1", "severity": "low"},
                            "package": {"name": "foo"},
                        },
                        {
                            "advisory": {"id": "RUSTSEC-2", "severity": "critical"},
                            "package": {"name": "bar"},
                        },
                    ]
                }
            }
        )
        self.assertEqual(len(issues), 1)
        self.assertIn("RUSTSEC-2", issues[0])

    def test_lockfile_pin_validation_requires_expected_sources(self) -> None:
        issues = evaluate_lockfile_pins(
            {
                "package": [
                    {
                        "name": "yosemite",
                        "source": "git+https://github.com/altonen/yosemite.git?rev=15354997094b78d8601c666d4c19272cc40d5a8b#15354997094b78d8601c666d4c19272cc40d5a8b",
                    },
                    {
                        "name": "iroh-relay",
                        "version": "0.96.1",
                    },
                ]
            }
        )
        self.assertEqual(issues, [])

    def test_workspace_patch_config_requires_vendored_iroh_relay(self) -> None:
        issues = evaluate_workspace_patch_config(
            {
                "patch": {
                    "crates-io": {
                        "iroh-relay": {
                            "path": "vendor/iroh-relay-0.96.1-pinned",
                        }
                    }
                }
            }
        )
        self.assertEqual(issues, [])

    def test_parse_geiger_output_extracts_unsafe_counts(self) -> None:
        raw = """
        {
          "crates": [
            {"name": "yosemite", "unsafety": {"functions": 0, "exprs": 0}},
            {"name": "emissary-core", "unsafety": {"functions": 1, "exprs": 2}}
          ]
        }
        """
        parsed = parse_geiger_output(raw)
        self.assertEqual(parsed["yosemite"], 0)
        self.assertEqual(parsed["emissary-core"], 3)


if __name__ == "__main__":
    unittest.main()

# Step 6.3 Red-Team Matrix and Final Gate

## Objective
Enforce release blocking when unresolved critical findings or missing Phase 6 controls exist.

## Required Evidence Input
- `tests/security/evidence/red_team_report.json`

Expected structure:
```json
{
  "controls": {
    "traffic_camouflage_validated": true,
    "duress_flow_validated": true,
    "ratchet_rotation_validated": true
  },
  "findings": [
    {
      "id": "RT-001",
      "severity": "critical",
      "status": "resolved"
    }
  ]
}
```

## Automated Coverage
1. `python -m unittest tests/release/test_phase6_security_gate.py -v`
2. `python ci/release/enforce_phase6_security_gate.py --report tests/security/evidence/red_team_report.json --output tests/security/evidence/phase6_gate_report.json`

## Pass Criteria
- Gate exits `0`.
- Output report status is `pass`.
- No unresolved critical findings remain.
- Any accepted critical findings include `accepted_by` and `acceptance_ref`.

## Evidence Artifacts
- `tests/security/evidence/red_team_report.json`
- `tests/security/evidence/phase6_gate_report.json`

# Step 6.2 Duress Flow Validation

## Objective
Validate fake-PIN decoy mode, silent-signal audit emission, and non-decoy command isolation.

## Automated Coverage
1. `python -m unittest tests/citadel/test_duress_security.py -v`
2. `python -m unittest tests/citadel/test_daemon_security.py -v`

## Scenario Matrix
1. Configure pins:
   - `duress.configure` with real + duress pin.
   - Expected: configured state is true.
2. Duress unlock:
   - Submit duress pin via `duress.submit_pin`.
   - Expected: mode becomes `decoy`, silent signal emitted.
3. Decoy isolation:
   - Attempt non-allowlisted command while decoy active.
   - Expected: rejection with `duress_decoy_mode_active`.
4. Real unlock recovery:
   - Submit real pin after decoy.
   - Expected: mode returns `normal`, command flow restored.
5. Lockout:
   - Repeated invalid pins exceed policy threshold.
   - Expected: `duress_locked_out` with lockout timestamp.

## Evidence Artifacts
- Duress unit-test logs.
- `duress.audit` payload snapshots from test output.

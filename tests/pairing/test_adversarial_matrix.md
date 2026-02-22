# Step 4.3 Adversarial Matrix

## Objective
Validate pairing trust controls against replay, stale-auth, race, and brute-force patterns.

## Automated Coverage
1. `python -m unittest tests/citadel/test_daemon_security.py -v`
2. `python -m unittest tests/citadel/test_ui_bridge.py -v`

## Scenario Matrix
1. Replay consume:
   - Reuse previously consumed ticket.
   - Expected: `ticket_consumed`.
2. Stale certificate:
   - Pair with short certificate TTL, advance clock, run `pairing.auth.check`.
   - Expected: `authorized=false`, `certificate_status=certificate_expired`.
3. PAKE begin race:
   - Start second begin for same ticket/device before first completes.
   - Expected: `pake_session_conflict`.
4. Invalid proof brute-force:
   - Repeated invalid begin/finish path for same actor identity.
   - Expected: lockout enforced with `pairing_locked_out` and telemetry in `pairing.security.status`.
5. Active-session revoke teardown:
   - Revoke paired device with active session.
   - Expected: session removed and cert revoked.

## Evidence Artifacts
- `tests/citadel/test_daemon_security.py` output logs.
- `tests/citadel/test_ui_bridge.py` stream bridge continuity logs.
- `pairing.security.status` payload snapshot showing failure counts + lockout state.

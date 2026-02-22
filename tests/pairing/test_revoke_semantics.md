# Step 4.3 Revoke Semantics

## Objective
Ensure device revocation immediately invalidates trust and tears down active session access.

## Automated Coverage
1. `python -m unittest tests/citadel/test_daemon_security.py -v`
2. Focus case:
   - `test_pairing_revoke_device_tears_down_bound_sessions`

## Required Assertions
1. `pairing.revoke_device` returns `status=ok`.
2. Revocation payload includes:
   - target `device_id`,
   - `revoked_certificate_serials`,
   - `torn_down_sessions`.
3. Subsequent command execution from revoked session fails with `SessionTrustError`.
4. `pairing.auth.check` for revoked device returns `authorized=false` and `certificate_status=certificate_revoked`.

## Evidence Artifacts
- revoke command payload/response trace.
- session teardown trace.
- post-revoke auth-check response trace.

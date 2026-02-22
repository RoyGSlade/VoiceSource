# Step 7.9 Anti-Abuse Economics and Single-Instance

## Objective
Validate invite brute-force lockout, handshake friction, and deterministic single-instance refusal.

## Automated Coverage
1. `python -m unittest tests/citadel/test_phase7_hardening.py -v`
2. `python -m unittest tests/citadel/test_daemon_security.py -v`

## Pass Conditions
1. Repeated invite verification failures hit lockout thresholds.
2. Handshake assessment requires valid PoW transcript under suspicious patterns.
3. Second lock acquisition for same instance lock path fails.

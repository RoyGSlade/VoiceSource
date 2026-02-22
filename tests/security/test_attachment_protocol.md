# Step 7.5 Attachment Protocol Security

## Objective
Validate offer -> accept -> transfer -> verify workflow with integrity and path/bomb controls.

## Automated Coverage
1. `python -m unittest tests/citadel/test_phase7_hardening.py -v`
2. `cd rust && cargo test -p libvoicesource_core transfer::tests -- --nocapture`

## Pass Conditions
1. Transfer is denied before explicit accept.
2. Queue-only accepts do not auto-download.
3. Integrity mismatch fails finalize.
4. Path traversal and archive-bomb signals are rejected.

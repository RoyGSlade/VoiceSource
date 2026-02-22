# Step 6.3 Ratchet Rotation Policy Validation

## Objective
Verify ratchet send-path rotation policy enforces bounded interval defaults and maintains monotonic message numbering.

## Automated Coverage
1. `cd rust && cargo test -p libvoicesource_core --test test_ratchet_rotation -- --nocapture`
2. `cd rust && cargo test -p libvoicesource_core --test test_ratchet_state -- --nocapture`

## Pass Criteria
- Default interval rotation is enforced at 50 messages.
- Interval configuration clamps to safe bounds.
- Message numbers remain monotonic across rotation epochs.
- Existing ratchet replay/recovery tests remain green.

## Evidence Artifacts
- Rust test output for `test_ratchet_rotation` and `test_ratchet_state`.

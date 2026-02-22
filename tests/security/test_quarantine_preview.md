# Step 7.6 Quarantine Preview Security

## Objective
Validate quarantine-first transitions, no-auto-open rules, and memory-only preview behavior.

## Automated Coverage
1. `python -m unittest tests/citadel/test_phase7_hardening.py -v`
2. `cd rust && cargo test -p libvoicesource_core preview::tests -- --nocapture`

## Pass Conditions
1. Executables return metadata-only preview output.
2. Zip preview blocks traversal entries.
3. Preview operations require verified -> previewable state.
4. Export remains explicit action.

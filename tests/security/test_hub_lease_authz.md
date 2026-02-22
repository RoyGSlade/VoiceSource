# Step 7.8 Hub Lease Authorization

## Objective
Validate local model lease exclusivity and authorization constraints.

## Automated Coverage
1. `cd rust && cargo test -p source_arcanum_hub -- --nocapture`
2. `python -m unittest tests/citadel/test_phase7_hardening.py -v`

## Pass Conditions
1. Unauthorized lease requests are denied.
2. Same model cannot be leased by two different sessions simultaneously.
3. Lease release frees the model slot for subsequent sessions.
4. Lease renew paths preserve ownership checks.

# Step 7.3 Citadel Mic UX Validation

## Objective
Validate typed mic command mapping, profile application, and redacted state reporting in Citadel UI flow.

## Automated Coverage
1. `python -m unittest tests/citadel/test_phase7_hardening.py -v`
2. `cd citadel/flutter && flutter test test/test_citadel_ui_states.dart`

## Pass Conditions
1. Mic commands reject free-form payload injection and unsupported fields.
2. Profile actions map to typed commands (`audio.profile.apply`, `audio.mute.set`, `audio.gain.set`, `audio.gating.set`).
3. Device identifiers remain redacted in UI-facing state payloads.

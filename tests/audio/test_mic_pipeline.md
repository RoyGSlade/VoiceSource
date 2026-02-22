# Step 7.2 Mic Pipeline Validation

## Objective
Validate deterministic DSP ordering, device hot-swap behavior, and command-only no-PCM boundary.

## Automated Coverage
1. `cd rust && cargo test -p libvoicesource_core --test test_audio_latency -- --nocapture`
2. `cd rust && cargo test -p libvoicesource_core dsp::tests -- --nocapture`

## Pass Conditions
1. DSP stage order is fixed to HPF/DC -> NS -> AGC -> AEC -> VAD gate.
2. Device inventory and hot-swap events are available in command responses.
3. PCM debug egress command paths are denied.

## Evidence Artifacts
- Rust test output for `test_audio_latency` and DSP module tests.

# Step 3.3 Network Capture Plan

## Objective
Capture Scout runtime traffic needed for no-push and sovereignty assertions.

## Capture Matrix
1. Foreground send/receive (active session).
2. Background receive while service remains active.
3. Reconnect after network drop/recover cycle.

## Required Outputs
- timestamped pcap or OS-level capture logs,
- destination endpoint allowlist comparison report,
- line-health state timeline exported from Scout service telemetry.

## Windows Emulator Command Sequence
1. Capture traffic:
   - `powershell -ExecutionPolicy Bypass -File tests/scout/capture_android_emulator_network.ps1 -OutputDir tests/scout/evidence -CaptureName scout_runtime -DurationSeconds 180`
2. Validate endpoint and line-health evidence:
   - `python tests/scout/validate_no_push_runtime.py --endpoints-file tests/scout/evidence/scout_runtime.endpoints.txt --line-health-file tests/scout/evidence/line_health.json --require-line-health-coverage --output tests/scout/evidence/no_push_runtime_report.json`
3. Review report:
   - `status` must be `pass`,
   - `endpoint_summary.findings` must be empty,
   - `line_health_summary.has_required_states` and `line_health_summary.has_recovery_transition` must both be `true`.

## Pass Criteria
- All captured destinations align with approved direct transport endpoints.
- No push notification endpoints appear in any capture phase.
- Reconnect flow restores line-health without hidden relay fallback.

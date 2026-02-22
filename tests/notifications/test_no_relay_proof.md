# Step 5.3 No-Relay Proof Validation

## Objective
Produce auditable no-push/no-relay runtime evidence and enforce a release gate that fails when sovereignty proof is incomplete.

## Automated Coverage
1. `python -m unittest tests/scout/test_no_push_scan.py tests/scout/test_no_push_runtime_validation.py tests/scout/test_no_relay_release_gate.py -v`
2. `python tests/scout/scan_no_push_dependencies.py`
3. `python tests/scout/validate_no_push_runtime.py --endpoints-file tests/scout/evidence/scout_phase5_soak.endpoints.txt --line-health-file tests/scout/evidence/line_health.json --require-line-health-coverage --require-transparency-states --output tests/scout/evidence/no_push_runtime_report.json`
4. `python tests/scout/enforce_no_relay_release_gate.py --report tests/scout/evidence/no_push_runtime_report.json`

## Soak Capture Path
1. `powershell -ExecutionPolicy Bypass -File tests/scout/run_android_soak_capture.ps1 -Mode emulator -DurationSeconds 10800`
2. For real hardware (with tcpdump on device):
   - `powershell -ExecutionPolicy Bypass -File tests/scout/run_android_soak_capture.ps1 -Mode device -DeviceSerial <serial> -DurationSeconds 10800`

## Pass Criteria
- Runtime report status is `pass`.
- `requirements.no_push_endpoints` is true.
- `requirements.line_health_coverage` is true.
- `requirements.line_health_transparency` is true.
- Release gate script exits `0`.

## Evidence Artifacts
- Runtime pcap and extracted endpoint list.
- `tests/scout/evidence/no_push_runtime_report.json`.
- Release gate output log.

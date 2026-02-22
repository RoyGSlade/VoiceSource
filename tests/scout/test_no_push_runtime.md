# Step 3.3 No-Push Runtime Validation

## Objective
Prove Scout mobile path excludes push SDK/runtime dependencies.

## Automated Gates
1. `python tests/scout/scan_no_push_dependencies.py`
2. `python -m unittest tests/scout/test_no_push_scan.py -v`
3. `python -m unittest tests/scout/test_no_push_runtime_validation.py -v`
4. `powershell -ExecutionPolicy Bypass -File tests/scout/run_phase3_windows_checks.ps1`

## Windows-First Runtime Evidence Workflow
1. Start Android emulator with Scout installed/running.
2. Capture runtime traffic:
   - `powershell -ExecutionPolicy Bypass -File tests/scout/capture_android_emulator_network.ps1 -OutputDir tests/scout/evidence -CaptureName scout_runtime -DurationSeconds 180`
3. Exercise all three runtime cases while capture runs:
   - active foreground send/receive,
   - background receive with foreground service active,
   - network drop/recover to trigger reconnect.
4. Build runtime validation report:
   - `python tests/scout/validate_no_push_runtime.py --endpoints-file tests/scout/evidence/scout_runtime.endpoints.txt --require-line-health-coverage --line-health-file tests/scout/evidence/line_health.json --output tests/scout/evidence/no_push_runtime_report.json`

## Manual Runtime Checklist
1. Start Scout session and background app while foreground service remains active.
2. Capture process network endpoints for active/background receive windows.
3. Verify no APNS/FCM/third-party push endpoints are contacted.
4. Attach static scan output and runtime capture file list to evidence bundle.

## Pass Criteria
- Static scan returns `status=pass`.
- Runtime endpoint captures include no push SDK/service destinations.
- Background event path remains tunnel-based, not push-triggered.

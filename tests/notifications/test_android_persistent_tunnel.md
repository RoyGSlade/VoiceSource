# Step 5.1 Android Persistent Tunnel Validation

## Objective
Validate heartbeat timeout handling, reconnect behavior, and line-health telemetry for Android persistent tunnel flow without push dependency.

## Automated Coverage
1. `cd scout/flutter && flutter test test/test_android_foreground_events.dart test/test_foreground_service_manager.dart`
2. `cd scout/flutter && flutter test ../../tests/scout/test_foreground_service.dart ../../tests/scout/test_android_persistent_tunnel.dart`
3. `python -m unittest tests/scout/test_no_push_scan.py tests/scout/test_no_push_runtime_validation.py -v`

## Scenario Matrix
1. Foreground heartbeat continuity:
   - Start service and emit heartbeat events.
   - Expected: line health reaches/stays `online`.
2. Heartbeat timeout degradation:
   - Advance service clock beyond heartbeat threshold.
   - Expected: transition to `degraded`.
3. Reconnect path:
   - Continue heartbeat misses to threshold.
   - Expected: transition to `reconnecting`/`offline` and Android restart request.
4. Auto sync path:
   - Trigger degraded/offline transitions.
   - Expected: `citadel.sync_state` emitted with matching `line_health` and `tunnel_healthy`.
5. No-push policy:
   - Run dependency and runtime validators.
   - Expected: no banned push endpoints and line-health coverage present in report.

## Evidence Artifacts
- `tests/scout/test_android_persistent_tunnel.dart` test output.
- `tests/scout/evidence/line_health.json` capture (from runtime drill).
- `tests/scout/evidence/no_push_runtime_report.json`.
- Foreground-service log excerpt showing heartbeat, failure, and reconnect events.

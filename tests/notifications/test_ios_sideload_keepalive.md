# Step 5.2 iOS Sideload Keepalive Validation

## Objective
Validate iOS silent-audio keepalive state machine behavior, lifecycle transitions, and reconnect requirements without APNS/FCM fallback.

## Automated Coverage
1. `cd scout/flutter && flutter test test/test_ios_keepalive_manager.dart test/test_ios_keepalive_events.dart`
2. `cd scout/flutter && flutter test ../../tests/scout/test_ios_sideload_keepalive.dart`
3. `python -m unittest tests/scout/test_no_push_scan.py tests/scout/test_no_push_runtime_validation.py -v`

## Scenario Matrix
1. Keepalive start + heartbeat:
   - Start keepalive mode and emit heartbeat.
   - Expected: state `active`, line health not offline.
2. OS suspension:
   - Emit `os_suspended` lifecycle event.
   - Expected: line health becomes `suspended_by_os`.
3. Foreground resume:
   - Emit `app_foregrounded`.
   - Expected: state transitions to `reconnect_required` / line health `resync_pending`.
4. Battery budget:
   - Feed high battery-drain estimate.
   - Expected: degraded keepalive state and budget warning.
5. Sovereignty:
   - Dependency/runtime validators show no push endpoint dependency.

## Evidence Artifacts
- iOS keepalive manager and event test logs.
- Lifecycle transition trace (`os_suspended` -> `app_foregrounded` -> `resync_pending`).
- Runtime no-push report JSON with compliant requirements.

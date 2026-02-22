# Step 3.2 Foreground Service Validation

## Objective
Validate Scout foreground-service lifecycle and reconnect behavior under heartbeat loss.

## Automated Gates
1. `cd scout/flutter && flutter test ../../tests/scout/test_foreground_service.dart`
2. `cd scout/flutter && flutter test test/test_foreground_service_manager.dart`

## Manual Capture Checklist
1. Launch Scout and start service from Session screen.
2. Confirm service state transitions from `running` to `degraded` when heartbeats are paused.
3. Trigger simulated transport failure and confirm `reconnecting` state and reconnect schedule visibility.
4. Capture lifecycle log excerpt including missed heartbeat count and reconnect attempts.

## Pass Criteria
- Service state machine reaches expected transitions (`running`, `degraded`, `reconnecting`, recovery to `running`).
- Line-health state reflects degradation during heartbeat loss.
- Reconnect attempts increment and expose auditable telemetry.

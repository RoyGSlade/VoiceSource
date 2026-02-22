import 'package:flutter_test/flutter_test.dart';
import 'package:scout_flutter/ios_keepalive/ios_keepalive_manager.dart';

void main() {
  test('ios keepalive manager transitions through suspended and reconnect', () {
    DateTime now = DateTime.utc(2026, 2, 21, 20, 0, 0);
    final IosKeepaliveManager manager = IosKeepaliveManager(
      nowProvider: () => now,
      policy: const IosKeepalivePolicy(
        expectedHeartbeatInterval: Duration(seconds: 4),
        heartbeatGracePeriod: Duration(seconds: 1),
        maxConsecutiveMisses: 2,
      ),
    );

    manager.start();
    manager.recordHeartbeat();
    expect(manager.state, IosKeepaliveState.active);

    manager.markBackgrounded();
    manager.markSuspendedByOs();
    expect(manager.state, IosKeepaliveState.suspendedByOs);

    manager.markForegrounded();
    expect(manager.state, IosKeepaliveState.reconnectRequired);

    manager.markTransportRecovered();
    expect(manager.state, IosKeepaliveState.active);

    now = now.add(const Duration(seconds: 10));
    manager.tick();
    expect(manager.state, IosKeepaliveState.degraded);

    now = now.add(const Duration(seconds: 10));
    manager.tick();
    expect(manager.state, IosKeepaliveState.reconnectRequired);
  });

  test('ios keepalive manager marks degraded on battery budget breach', () {
    final IosKeepaliveManager manager = IosKeepaliveManager();
    manager.start();
    manager.reportBatteryDrainPercentPerHour(9.5);
    expect(manager.batteryBudgetExceeded, isTrue);
    expect(manager.state, IosKeepaliveState.degraded);
  });
}

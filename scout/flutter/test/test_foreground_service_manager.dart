import 'package:flutter_test/flutter_test.dart';
import 'package:scout_flutter/sync/foreground_service_manager.dart';

void main() {
  test('manager transitions from running to reconnecting on missed heartbeats',
      () {
    DateTime now = DateTime.utc(2026, 2, 17, 9, 0, 0);
    final ForegroundServiceManager manager = ForegroundServiceManager(
      nowProvider: () => now,
      policy: const ForegroundServicePolicy(
        expectedHeartbeatInterval: Duration(seconds: 3),
        heartbeatGracePeriod: Duration(seconds: 1),
        reconnectBackoffBase: Duration(seconds: 2),
        reconnectBackoffMax: Duration(seconds: 8),
        maxConsecutiveMisses: 2,
      ),
    );

    manager.start();
    manager.recordHeartbeat();
    expect(manager.state, ForegroundServiceState.running);
    expect(manager.lineHealth, ServiceLineHealth.online);

    now = now.add(const Duration(seconds: 6));
    manager.tick();
    expect(manager.state, ForegroundServiceState.degraded);
    expect(manager.lineHealth, ServiceLineHealth.degraded);

    now = now.add(const Duration(seconds: 6));
    manager.tick();
    expect(manager.state, ForegroundServiceState.reconnecting);
    expect(manager.lineHealth, ServiceLineHealth.offline);
    expect(manager.nextReconnectAt, isNotNull);
  });

  test('manager returns to running after reconnect schedule elapses', () {
    DateTime now = DateTime.utc(2026, 2, 17, 9, 30, 0);
    final ForegroundServiceManager manager = ForegroundServiceManager(
      nowProvider: () => now,
      policy: const ForegroundServicePolicy(
        expectedHeartbeatInterval: Duration(seconds: 3),
        heartbeatGracePeriod: Duration(seconds: 1),
        reconnectBackoffBase: Duration(seconds: 2),
        reconnectBackoffMax: Duration(seconds: 8),
        maxConsecutiveMisses: 1,
      ),
    );

    manager.start();
    now = now.add(const Duration(seconds: 10));
    manager.tick();
    expect(manager.state, ForegroundServiceState.reconnecting);
    final DateTime reconnectAt = manager.nextReconnectAt!;

    now = reconnectAt.add(const Duration(milliseconds: 10));
    manager.tick();
    expect(manager.state, ForegroundServiceState.running);
    expect(manager.lineHealth, ServiceLineHealth.degraded);
  });
}

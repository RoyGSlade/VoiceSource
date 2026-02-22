import 'package:flutter_test/flutter_test.dart';
import 'package:scout_flutter/sync/foreground_service_manager.dart';

void main() {
  test(
    'foreground service enters running and recovers from heartbeat timeout',
    () {
      DateTime now = DateTime.utc(2026, 2, 17, 12, 0, 0);
      final ForegroundServiceManager manager = ForegroundServiceManager(
        nowProvider: () => now,
        policy: const ForegroundServicePolicy(
          expectedHeartbeatInterval: Duration(seconds: 5),
          heartbeatGracePeriod: Duration(seconds: 1),
          reconnectBackoffBase: Duration(seconds: 2),
          reconnectBackoffMax: Duration(seconds: 10),
          maxConsecutiveMisses: 2,
        ),
      );

      manager.start();
      manager.recordHeartbeat();
      expect(manager.state, ForegroundServiceState.running);
      expect(manager.lineHealth, ServiceLineHealth.online);

      now = now.add(const Duration(seconds: 8));
      manager.tick();
      expect(manager.state, ForegroundServiceState.degraded);

      now = now.add(const Duration(seconds: 8));
      manager.tick();
      expect(manager.state, ForegroundServiceState.reconnecting);
      expect(manager.nextReconnectAt, isNotNull);

      now = manager.nextReconnectAt!.add(const Duration(milliseconds: 1));
      manager.tick();
      expect(manager.state, ForegroundServiceState.running);
      expect(manager.lineHealth, ServiceLineHealth.degraded);
    },
  );
}

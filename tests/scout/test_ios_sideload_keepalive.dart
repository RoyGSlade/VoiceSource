import 'package:flutter_test/flutter_test.dart';
import 'package:scout_flutter/ios_keepalive/ios_keepalive_manager.dart';

void main() {
  test('ios sideload keepalive policy enforces reconnect requirement after misses',
      () {
    DateTime now = DateTime.utc(2026, 2, 21, 21, 0, 0);
    final IosKeepaliveManager manager = IosKeepaliveManager(
      nowProvider: () => now,
      policy: const IosKeepalivePolicy(
        expectedHeartbeatInterval: Duration(seconds: 5),
        heartbeatGracePeriod: Duration(seconds: 1),
        maxConsecutiveMisses: 1,
      ),
    );

    manager.start();
    manager.recordHeartbeat();
    now = now.add(const Duration(seconds: 10));
    manager.tick();
    expect(manager.state, IosKeepaliveState.reconnectRequired);
  });
}

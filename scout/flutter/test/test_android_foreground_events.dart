import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:scout_flutter/bridge/scout_bridge_api.dart';
import 'package:scout_flutter/state/scout_ui_controller.dart';
import 'package:scout_flutter/sync/android_foreground_service_bridge.dart';
import 'package:scout_flutter/sync/foreground_service_manager.dart';

void main() {
  test('controller applies android foreground heartbeat and failure events',
      () async {
    final _FakeAndroidForegroundServiceClient androidBridge =
        _FakeAndroidForegroundServiceClient();
    final InMemoryScoutFrbBridgeApi bridge = InMemoryScoutFrbBridgeApi();
    final ScoutUiController controller = ScoutUiController(
      bridgeApi: bridge,
      androidForegroundBridge: androidBridge,
    );

    await controller.syncCitadelState(
      lineHealthState: ScoutLineHealthState.online,
      tunnelHealthy: true,
    );
    await controller.startForegroundService();
    expect(androidBridge.startCallCount, 1);
    expect(controller.serviceSnapshot.state, ForegroundServiceState.running);

    androidBridge.emit(
      const AndroidForegroundServiceEvent(
        event: 'heartbeat',
        timestampUnixMs: 1770000000000,
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(
      controller.lineHealthState == ScoutLineHealthState.online ||
          controller.lineHealthState == ScoutLineHealthState.resyncPending,
      isTrue,
    );
    expect(controller.serviceSnapshot.lineHealth, ServiceLineHealth.online);

    androidBridge.emit(
      const AndroidForegroundServiceEvent(
        event: 'transport_failure',
        timestampUnixMs: 1770000005000,
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(
      controller.serviceSnapshot.state,
      ForegroundServiceState.reconnecting,
    );
    expect(controller.lineHealthState, ScoutLineHealthState.offline);
    final List<ScoutBridgeCommand> syncCommands = bridge.commandLog
        .where((ScoutBridgeCommand command) =>
            command.command == 'citadel.sync_state')
        .toList(growable: false);
    expect(syncCommands, isNotEmpty);
    expect(
      syncCommands.any(
        (ScoutBridgeCommand command) =>
            command.args['line_health'] == 'offline' &&
            command.args['tunnel_healthy'] == false,
      ),
      isTrue,
    );

    final Set<String> states = controller.lineHealthTelemetryEvents
        .map((event) => event.state)
        .toSet();
    expect(states, contains('online'));
    expect(states, contains('offline'));

    await controller.stopForegroundService();
    expect(androidBridge.stopCallCount, 1);
    expect(controller.serviceSnapshot.state, ForegroundServiceState.stopped);
    controller.dispose();
    await androidBridge.dispose();
  });

  test('controller reports unknown android foreground events', () async {
    final _FakeAndroidForegroundServiceClient androidBridge =
        _FakeAndroidForegroundServiceClient();
    final ScoutUiController controller = ScoutUiController(
      bridgeApi: InMemoryScoutFrbBridgeApi(),
      androidForegroundBridge: androidBridge,
    );

    androidBridge.emit(
      const AndroidForegroundServiceEvent(
        event: 'unknown_event',
        timestampUnixMs: 1770000000000,
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(controller.lastError, contains('unknown android foreground event'));
    controller.dispose();
    await androidBridge.dispose();
  });
}

class _FakeAndroidForegroundServiceClient
    implements AndroidForegroundServiceClient {
  final StreamController<AndroidForegroundServiceEvent> _eventsController =
      StreamController<AndroidForegroundServiceEvent>.broadcast();

  int startCallCount = 0;
  int stopCallCount = 0;

  @override
  Stream<AndroidForegroundServiceEvent> events() {
    return _eventsController.stream;
  }

  void emit(AndroidForegroundServiceEvent event) {
    _eventsController.add(event);
  }

  @override
  Future<void> startForegroundService() async {
    startCallCount += 1;
  }

  @override
  Future<void> stopForegroundService() async {
    stopCallCount += 1;
  }

  Future<void> dispose() async {
    await _eventsController.close();
  }
}

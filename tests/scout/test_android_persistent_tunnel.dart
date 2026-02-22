import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:scout_flutter/bridge/scout_bridge_api.dart';
import 'package:scout_flutter/line_health/line_health_telemetry.dart';
import 'package:scout_flutter/state/scout_ui_controller.dart';
import 'package:scout_flutter/sync/android_foreground_service_bridge.dart';
import 'package:scout_flutter/sync/foreground_service_manager.dart';

void main() {
  test(
    'persistent tunnel state machine reconnects and records telemetry',
    () async {
      DateTime now = DateTime.utc(2026, 2, 21, 18, 0, 0);
      final ForegroundServiceManager serviceManager = ForegroundServiceManager(
        nowProvider: () => now,
        policy: const ForegroundServicePolicy(
          expectedHeartbeatInterval: Duration(seconds: 3),
          heartbeatGracePeriod: Duration(seconds: 1),
          reconnectBackoffBase: Duration(seconds: 2),
          reconnectBackoffMax: Duration(seconds: 8),
          maxConsecutiveMisses: 2,
        ),
      );
      final _FakeAndroidForegroundServiceClient androidBridge =
          _FakeAndroidForegroundServiceClient();
      final InMemoryScoutFrbBridgeApi bridge = InMemoryScoutFrbBridgeApi();
      final ScoutUiController controller = ScoutUiController(
        bridgeApi: bridge,
        foregroundService: serviceManager,
        androidForegroundBridge: androidBridge,
        lineHealthTelemetry: LineHealthTelemetryBuffer(nowProvider: () => now),
        serviceMonitorInterval: Duration.zero,
      );

      await controller.syncCitadelState(
        lineHealthState: ScoutLineHealthState.online,
        tunnelHealthy: true,
      );
      await controller.startForegroundService();
      controller.serviceHeartbeat();

      now = now.add(const Duration(seconds: 6));
      controller.serviceTick();
      expect(controller.serviceSnapshot.state, ForegroundServiceState.degraded);

      now = now.add(const Duration(seconds: 6));
      controller.serviceTick();
      expect(
        controller.serviceSnapshot.state,
        ForegroundServiceState.reconnecting,
      );

      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(androidBridge.startCallCount, greaterThanOrEqualTo(2));
      expect(controller.lineHealthState, ScoutLineHealthState.offline);

      final Set<String> telemetryStates = controller.lineHealthTelemetryEvents
          .map((LineHealthTelemetryEvent event) => event.state)
          .toSet();
      expect(telemetryStates, contains('online'));
      expect(telemetryStates, contains('degraded'));
      expect(telemetryStates, contains('offline'));

      final List<ScoutBridgeCommand> syncCommands = bridge.commandLog
          .where(
            (ScoutBridgeCommand command) =>
                command.command == 'citadel.sync_state',
          )
          .toList(growable: false);
      expect(
        syncCommands.any(
          (ScoutBridgeCommand command) =>
              command.args['line_health'] == 'offline' &&
              command.args['tunnel_healthy'] == false,
        ),
        isTrue,
      );

      controller.dispose();
      await androidBridge.dispose();
    },
  );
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

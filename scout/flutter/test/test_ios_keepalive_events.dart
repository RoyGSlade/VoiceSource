import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:scout_flutter/bridge/scout_bridge_api.dart';
import 'package:scout_flutter/ios_keepalive/ios_keepalive_bridge.dart';
import 'package:scout_flutter/ios_keepalive/ios_keepalive_manager.dart';
import 'package:scout_flutter/state/scout_ui_controller.dart';

void main() {
  test('controller maps ios keepalive lifecycle to line-health transparency states',
      () async {
    final _FakeIosKeepaliveClient iosClient = _FakeIosKeepaliveClient();
    final IosKeepaliveManager iosManager = IosKeepaliveManager();
    final ScoutUiController controller = ScoutUiController(
      bridgeApi: InMemoryScoutFrbBridgeApi(),
      iosKeepaliveManager: iosManager,
      iosKeepaliveBridge: iosClient,
      serviceMonitorInterval: Duration.zero,
    );

    await controller.syncCitadelState(
      lineHealthState: ScoutLineHealthState.online,
      tunnelHealthy: true,
    );
    await controller.startIosKeepalive();
    expect(iosClient.startCalls, 1);

    iosClient.emit(
      const IosKeepaliveEvent(
        event: 'os_suspended',
        timestampUnixMs: 1771000000000,
        batteryDrainPercentPerHour: 3.2,
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(controller.lineHealthState, ScoutLineHealthState.suspendedByOs);

    iosClient.emit(
      const IosKeepaliveEvent(
        event: 'app_foregrounded',
        timestampUnixMs: 1771000005000,
        batteryDrainPercentPerHour: 3.4,
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(controller.lineHealthState, ScoutLineHealthState.resyncPending);

    iosClient.emit(
      const IosKeepaliveEvent(
        event: 'transport_recovered',
        timestampUnixMs: 1771000010000,
        batteryDrainPercentPerHour: 3.5,
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 10));
    await controller.runResyncNow(threadId: 'conversation-main');
    expect(controller.lineHealthState, ScoutLineHealthState.online);

    await controller.stopIosKeepalive();
    expect(iosClient.stopCalls, 1);
    controller.dispose();
    await iosClient.dispose();
  });
}

class _FakeIosKeepaliveClient implements IosKeepaliveClient {
  final StreamController<IosKeepaliveEvent> _eventsController =
      StreamController<IosKeepaliveEvent>.broadcast();
  int startCalls = 0;
  int stopCalls = 0;

  @override
  Stream<IosKeepaliveEvent> events() {
    return _eventsController.stream;
  }

  void emit(IosKeepaliveEvent event) {
    _eventsController.add(event);
  }

  @override
  Future<void> startSilentKeepalive() async {
    startCalls += 1;
  }

  @override
  Future<void> stopSilentKeepalive() async {
    stopCalls += 1;
  }

  Future<void> dispose() async {
    await _eventsController.close();
  }
}

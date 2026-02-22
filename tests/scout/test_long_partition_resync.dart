import 'package:flutter_test/flutter_test.dart';
import 'package:scout_flutter/bridge/scout_bridge_api.dart';
import 'package:scout_flutter/state/scout_ui_controller.dart';

void main() {
  test('long partition resync converges checkpoints after reconnect', () async {
    final InMemoryScoutFrbBridgeApi bridge = InMemoryScoutFrbBridgeApi();
    final ScoutUiController controller = ScoutUiController(
      bridgeApi: bridge,
      serviceMonitorInterval: Duration.zero,
    );

    await controller.bootstrap(
      citadelSessionId: 'citadel-session-1',
      deviceId: 'scout-device-1',
    );
    await controller.startSession(conversationId: 'conversation-main');
    await controller.syncCitadelState(
      lineHealthState: ScoutLineHealthState.online,
      tunnelHealthy: true,
    );

    await controller.sendChatText(
      conversationId: 'conversation-main',
      text: 'before partition',
    );
    await controller.runResyncNow(threadId: 'conversation-main');

    await controller.syncCitadelState(
      lineHealthState: ScoutLineHealthState.offline,
      tunnelHealthy: false,
    );
    await controller.sendChatText(
      conversationId: 'conversation-main',
      text: 'during partition 1',
    );
    await controller.sendChatText(
      conversationId: 'conversation-main',
      text: 'during partition 2',
    );

    await controller.syncCitadelState(
      lineHealthState: ScoutLineHealthState.online,
      tunnelHealthy: true,
    );
    await controller.runResyncNow(threadId: 'conversation-main');

    final int checkpoint =
        controller.resyncSnapshot.checkpointsByThread['conversation-main'] ?? 0;
    expect(checkpoint, greaterThanOrEqualTo(3));
    expect(controller.resyncSnapshot.state.name, 'converged');
    controller.dispose();
  });

  test('flapping reconnect does not duplicate applied event ids', () async {
    final InMemoryScoutFrbBridgeApi bridge = InMemoryScoutFrbBridgeApi();
    final ScoutUiController controller = ScoutUiController(
      bridgeApi: bridge,
      serviceMonitorInterval: Duration.zero,
    );

    await controller.bootstrap(
      citadelSessionId: 'citadel-session-2',
      deviceId: 'scout-device-2',
    );
    await controller.startSession(conversationId: 'conversation-main');
    await controller.syncCitadelState(
      lineHealthState: ScoutLineHealthState.online,
      tunnelHealthy: true,
    );

    for (int cycle = 0; cycle < 3; cycle += 1) {
      await controller.sendChatText(
        conversationId: 'conversation-main',
        text: 'flap-message-$cycle',
      );
      await controller.syncCitadelState(
        lineHealthState: ScoutLineHealthState.offline,
        tunnelHealthy: false,
      );
      await controller.syncCitadelState(
        lineHealthState: ScoutLineHealthState.online,
        tunnelHealthy: true,
      );
      await controller.runResyncNow(threadId: 'conversation-main');
    }

    final int checkpoint =
        controller.resyncSnapshot.checkpointsByThread['conversation-main'] ?? 0;
    final int applied =
        controller.resyncSnapshot.appliedEventsByThread['conversation-main'] ?? 0;
    expect(checkpoint, greaterThanOrEqualTo(3));
    expect(applied, checkpoint);
    controller.dispose();
  });
}

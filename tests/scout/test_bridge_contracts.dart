import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:scout_flutter/bridge/scout_bridge_api.dart';
import 'package:scout_flutter/state/scout_ui_controller.dart';

void main() {
  test('bridge command payloads stay command-only with no audio bytes', () {
    expect(
      () => ScoutBridgeCommand.raw(
        command: 'chat.send_text',
        args: <String, Object?>{
          'conversation_id': 'conversation-main',
          'text': 'hello',
          'pcm': Uint8List.fromList(<int>[1, 2, 3]),
        },
      ),
      throwsArgumentError,
    );
  });

  test('in-memory bridge flow remains typed and metadata-minimized', () async {
    final InMemoryScoutFrbBridgeApi bridge = InMemoryScoutFrbBridgeApi();
    final ScoutUiController controller = ScoutUiController(bridgeApi: bridge);

    await controller.bootstrap(
      citadelSessionId: 'citadel-session-test',
      deviceId: 'scout-device-test',
    );
    await controller.startSession(conversationId: 'conversation-main');
    await controller.sendChatText(
      conversationId: 'conversation-main',
      text: 'contract test',
    );

    expect(controller.sessionActive, isTrue);
    expect(controller.lastChatMessageId, isNotNull);
    expect(controller.lastError, isNull);
  });
}

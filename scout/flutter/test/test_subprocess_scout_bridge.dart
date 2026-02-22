import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:scout_flutter/bridge/scout_bridge_api.dart';

void main() {
  test('subprocess scout bridge dispatches command through daemon bridge',
      () async {
    final String pythonExecutable = Platform.environment['SCOUT_PYTHON_BIN'] ??
        Platform.environment['CITADEL_PYTHON_BIN'] ??
        'python';
    final bool pythonAvailable = await _commandAvailable(
      executable: pythonExecutable,
      args: const <String>['--version'],
    );
    if (!pythonAvailable) {
      return;
    }

    final Directory packageDir = Directory.current;
    final String repoRoot = packageDir.parent.parent.path;
    final SubprocessScoutFrbBridgeApi bridge = SubprocessScoutFrbBridgeApi(
      pythonExecutable: pythonExecutable,
      workingDirectory: repoRoot,
      persistentSession: true,
    );
    try {
      final ScoutBridgeEvent bootstrapEvent = await bridge.dispatch(
        ScoutBridgeCommand.bootstrap(
          citadelSessionId: 'citadel-session-subprocess',
          deviceId: 'scout-device-subprocess',
        ),
      );
      expect(bootstrapEvent.status, 'ok');
      expect(bootstrapEvent.data['security_boundary'], 'rust');
      expect(bootstrapEvent.data['handled_command'], 'bridge.bootstrap');

      final ScoutBridgeEvent sessionStartEvent = await bridge.dispatch(
        ScoutBridgeCommand.startSession(conversationId: 'conversation-main'),
      );
      expect(sessionStartEvent.status, 'ok');
      expect(sessionStartEvent.data['session_active'], isTrue);
      expect(sessionStartEvent.data['handled_command'], 'session.start');

      final ScoutBridgeEvent chatEvent = await bridge.dispatch(
        ScoutBridgeCommand.sendChatText(
          conversationId: 'conversation-main',
          text: 'subprocess message',
        ),
      );
      expect(chatEvent.status, 'ok');
      expect(chatEvent.data['message_id'], isNotNull);
      expect(chatEvent.data['chat_preview'], 'subprocess message');

      final ScoutBridgeEvent contactsEvent = await bridge.dispatch(
        ScoutBridgeCommand.listContacts(),
      );
      expect(contactsEvent.status, 'ok');
      expect(contactsEvent.data['contacts'], isNotNull);

      final ScoutBridgeEvent threadEvent = await bridge.dispatch(
        ScoutBridgeCommand.listThreads(),
      );
      expect(threadEvent.status, 'ok');
      expect(threadEvent.data['threads'], isNotNull);

      final ScoutBridgeEvent openWithContactEvent = await bridge.dispatch(
        ScoutBridgeCommand.openSessionWithContact(
          contactId: 'contact-alex',
          conversationId: 'conversation-contact-alex',
        ),
      );
      expect(openWithContactEvent.status, 'ok');
      expect(openWithContactEvent.data['active_contact_id'], 'contact-alex');

      final ScoutBridgeEvent pairedDevicesEvent = await bridge.dispatch(
        ScoutBridgeCommand.listPairedDevices(),
      );
      expect(pairedDevicesEvent.status, 'ok');
      expect(pairedDevicesEvent.data['paired_devices'], isNotNull);
    } finally {
      await bridge.close();
    }
  });
}

Future<bool> _commandAvailable({
  required String executable,
  required List<String> args,
}) async {
  try {
    final ProcessResult result = await Process.run(
      executable,
      args,
      runInShell: false,
    );
    return result.exitCode == 0;
  } on ProcessException {
    return false;
  }
}

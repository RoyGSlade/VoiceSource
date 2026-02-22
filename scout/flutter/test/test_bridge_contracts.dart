import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:scout_flutter/bridge/scout_bridge_api.dart';
import 'package:scout_flutter/bridge/generated/scout_bridge_contract.g.dart';
import 'package:scout_flutter/state/scout_ui_controller.dart';

void main() {
  test('bridge command schema rejects binary payloads', () {
    expect(
      () => ScoutBridgeCommand.raw(
        command: 'chat.send_text',
        args: <String, Object?>{
          'conversation_id': 'conversation-main',
          'text': 'hello',
          'audio_bytes': Uint8List.fromList(<int>[0, 1, 2]),
        },
      ),
      throwsArgumentError,
    );
  });

  test('bridge command schema rejects sensitive metadata fields', () {
    expect(
      () => ScoutBridgeCommand.raw(
        command: 'citadel.sync_state',
        args: <String, Object?>{
          'line_health': 'online',
          'tunnel_healthy': true,
          'session_secret': 'must-never-cross-bridge',
        },
      ),
      throwsArgumentError,
    );
  });

  test(
      'event sanitizer strips unapproved fields and redacts sensitive map keys',
      () {
    final ScoutBridgeEvent event = ScoutBridgeEvent(
      requestId: 'req-1',
      status: 'ok',
      data: <String, Object?>{
        'handled_command': 'session.start',
        'reason': <String, Object?>{
          'detail': 'ok',
          'private_key': 'forbidden',
        },
        'unapproved': 'drop-me',
      },
    );

    expect(event.data['handled_command'], 'session.start');
    expect(event.data.containsKey('unapproved'), isFalse);
    expect((event.data['reason'] as Map<String, Object?>)['detail'], 'ok');
    expect((event.data['reason'] as Map<String, Object?>)['private_key'],
        '[redacted]');
  });

  test('controller command flow updates session state from bridge events',
      () async {
    final InMemoryScoutFrbBridgeApi bridge = InMemoryScoutFrbBridgeApi();
    final ScoutUiController controller = ScoutUiController(bridgeApi: bridge);

    await controller.bootstrap(
      citadelSessionId: 'citadel-session-1',
      deviceId: 'scout-device-1',
    );
    await controller.startSession(conversationId: 'conversation-main');
    await controller.setMuted(true);
    await controller.setGain(1.3);
    await controller.sendChatText(
      conversationId: 'conversation-main',
      text: 'hello scout',
    );
    await controller.syncCitadelState(
      lineHealthState: ScoutLineHealthState.degraded,
      tunnelHealthy: true,
    );

    expect(controller.sessionActive, isTrue);
    expect(controller.muted, isTrue);
    expect(controller.gain, closeTo(1.3, 0.0001));
    expect(controller.lastChatMessageId, isNotNull);
    expect(controller.lastChatPreview, 'hello scout');
    expect(
      controller.lineHealthState == ScoutLineHealthState.degraded ||
          controller.lineHealthState == ScoutLineHealthState.resyncPending,
      isTrue,
    );

    final List<String> commandNames = bridge.commandLog
        .map((ScoutBridgeCommand command) => command.command)
        .toList(growable: false);
    expect(
      commandNames,
      containsAll(<String>[
        'bridge.bootstrap',
        'session.start',
        'call.set_mute',
        'call.set_gain',
        'chat.send_text',
        'citadel.sync_state',
      ]),
    );
  });

  test('pair ticket command rejects expired ticket and accepts live ticket',
      () async {
    final InMemoryScoutFrbBridgeApi bridge = InMemoryScoutFrbBridgeApi();
    final int nowUnix = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    final ScoutBridgeEvent expired = await bridge.dispatch(
      ScoutBridgeCommand.consumePairTicket(
        ticketId: 'ticket-expired',
        ticketCode: 'VSP-expired',
        deviceId: 'scout-device-1',
        pakeContext: 'ctx',
        fingerprint: 'AA:BB',
        expiresAtUnixSeconds: nowUnix - 10,
        relayHint: 'https://relay.example.com',
      ),
    );
    expect(expired.isOk, isFalse);
    expect(expired.data['reason'], 'ticket_expired');

    final ScoutBridgeEvent valid = await bridge.dispatch(
      ScoutBridgeCommand.consumePairTicket(
        ticketId: 'ticket-live',
        ticketCode: 'VSP-live',
        deviceId: 'scout-device-1',
        pakeContext: 'ctx',
        fingerprint: 'AA:BB',
        expiresAtUnixSeconds: nowUnix + 120,
        relayHint: 'https://relay.example.com',
      ),
    );
    expect(valid.isOk, isTrue);
    expect(valid.data['pairing_status'], 'accepted');
  });

  test('new product commands are accepted by contract', () {
    expect(() => ScoutBridgeCommand.listContacts(), returnsNormally);
    expect(
      () => ScoutBridgeCommand.upsertContact(
        contactId: 'contact-1',
        displayName: 'Contact One',
      ),
      returnsNormally,
    );
    expect(() => ScoutBridgeCommand.listThreads(), returnsNormally);
    expect(
      () => ScoutBridgeCommand.loadThread(conversationId: 'conversation-1'),
      returnsNormally,
    );
    expect(
      () => ScoutBridgeCommand.openSessionWithContact(
        contactId: 'contact-1',
        conversationId: 'conversation-1',
      ),
      returnsNormally,
    );
    expect(() => ScoutBridgeCommand.listPairedDevices(), returnsNormally);
  });

  test('event allowlist includes product ux fields', () {
    expect(kScoutApprovedEventFields, contains('contacts'));
    expect(kScoutApprovedEventFields, contains('threads'));
    expect(kScoutApprovedEventFields, contains('messages'));
    expect(kScoutApprovedEventFields, contains('active_contact_id'));
    expect(kScoutApprovedEventFields, contains('paired_devices'));
    expect(kScoutApprovedEventFields, contains('pairing_status_ux'));
    expect(kScoutApprovedEventFields, contains('session_status_ux'));
  });
}

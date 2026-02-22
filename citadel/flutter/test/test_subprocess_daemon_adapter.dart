import 'dart:convert';
import 'dart:io';

import 'package:citadel_flutter/daemon/citadel_daemon_api.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('subprocess adapter executes daemon bridge command', () async {
    final Directory packageDir = Directory.current;
    final String repoRoot = packageDir.parent.parent.path;

    final SubprocessCitadelDaemonApi api = SubprocessCitadelDaemonApi(
      workingDirectory: repoRoot,
      pythonExecutable: Platform.environment['CITADEL_PYTHON_BIN'] ?? 'python',
    );

    final DaemonEvent event = await api.execute(
      DaemonCommand(command: 'daemon.status'),
    );

    expect(event.status, 'ok');
    expect(event.data['vault_unlocked'], isNotNull);

    final DaemonEvent contactsEvent = await api.execute(
      DaemonCommand(command: 'contacts.list'),
    );
    expect(contactsEvent.status, 'ok');
    expect(contactsEvent.data['contacts'], isNotNull);

    final DaemonEvent threadsEvent = await api.execute(
      DaemonCommand(command: 'chat.list_threads'),
    );
    expect(threadsEvent.status, 'ok');
    expect(threadsEvent.data['threads'], isNotNull);

    final DaemonEvent pairedDevicesEvent = await api.execute(
      DaemonCommand(command: 'pairing.devices'),
    );
    expect(pairedDevicesEvent.status, 'ok');
    expect(pairedDevicesEvent.data['paired_devices'], isNotNull);
  });

  test('persistent subprocess adapter preserves PAKE state across commands',
      () async {
    final String pythonExecutable =
        Platform.environment['CITADEL_PYTHON_BIN'] ?? 'python';
    final bool pythonAvailable = await _commandAvailable(
      executable: pythonExecutable,
      args: const <String>['--version'],
    );
    if (!pythonAvailable) {
      return;
    }

    final Directory packageDir = Directory.current;
    final String repoRoot = packageDir.parent.parent.path;
    final PersistentSubprocessCitadelDaemonApi api =
        PersistentSubprocessCitadelDaemonApi(
      workingDirectory: repoRoot,
      pythonExecutable: pythonExecutable,
      sessionId: 'ui-session-persistent-test',
      nodeId: 'ui-node-persistent-test',
      fingerprint: 'trusted-fingerprint',
      heartbeatInterval: const Duration(milliseconds: 250),
      heartbeatTimeout: const Duration(seconds: 2),
    );

    try {
      final DaemonEvent issueEvent = await api.execute(
        DaemonCommand(
          command: 'pairing.ticket.issue',
          args: <String, Object?>{
            'device_label': 'Scout Test',
            'relay_hint': 'https://relay.example.com',
            'ttl_seconds': 180,
          },
        ),
      );
      expect(issueEvent.status, 'ok');
      final Map<Object?, Object?> ticket =
          issueEvent.data['pairing_ticket'] as Map<Object?, Object?>;
      await Future<void>.delayed(const Duration(seconds: 3));

      const String deviceId = 'scout-persistent-test';
      const String devicePublicKey = 'scout-pubkey-persistent-test';
      const String clientNonce = 'nonce-persistent-test';

      final DaemonEvent beginEvent = await api.execute(
        DaemonCommand(
          command: 'pairing.pake.begin',
          args: <String, Object?>{
            'ticket_code': ticket['ticket_code'],
            'device_id': deviceId,
            'device_label': 'Scout Test',
            'fingerprint': 'trusted-fingerprint',
            'device_public_key': devicePublicKey,
            'client_nonce': clientNonce,
          },
        ),
      );
      expect(beginEvent.status, 'ok');
      final Map<Object?, Object?> challenge =
          beginEvent.data['pake_challenge'] as Map<Object?, Object?>;
      final String clientProof = _deriveClientProof(
        ticketId: beginEvent.data['ticket_id'] as String,
        ticketCode: beginEvent.data['ticket_code'] as String,
        pakeContext: beginEvent.data['pake_context'] as String,
        issuerNodeId: beginEvent.data['issuer_node_id'] as String,
        deviceId: deviceId,
        deviceFingerprint: 'trusted-fingerprint',
        devicePublicKey: devicePublicKey,
        clientNonce: clientNonce,
        serverNonce: challenge['server_nonce'] as String,
      );

      final DaemonEvent finishEvent = await api.execute(
        DaemonCommand(
          command: 'pairing.pake.finish',
          args: <String, Object?>{
            'pake_session_id': challenge['pake_session_id'],
            'client_proof': clientProof,
          },
        ),
      );
      expect(finishEvent.status, 'ok');
      expect(finishEvent.data['pairing_status'], 'accepted');
    } finally {
      await api.close();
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

String _deriveClientProof({
  required String ticketId,
  required String ticketCode,
  required String pakeContext,
  required String issuerNodeId,
  required String deviceId,
  required String deviceFingerprint,
  required String devicePublicKey,
  required String clientNonce,
  required String serverNonce,
}) {
  final String publicKeyHash =
      sha256.convert(utf8.encode(devicePublicKey.trim())).toString();
  final String transcript = <String>[
    'voicesource-pake-v1',
    ticketId.trim(),
    ticketCode.trim(),
    pakeContext.trim(),
    issuerNodeId.trim(),
    deviceId.trim(),
    deviceFingerprint.trim(),
    publicKeyHash,
    clientNonce.trim(),
    serverNonce.trim(),
  ].join('|');
  return sha256.convert(utf8.encode(transcript)).toString();
}

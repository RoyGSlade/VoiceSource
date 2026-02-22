import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'generated/scout_bridge_contract.g.dart';

class ScoutBridgeCommand {
  ScoutBridgeCommand.raw({
    required String command,
    Map<String, Object?> args = const <String, Object?>{},
    String? requestId,
  })  : command = command.trim(),
        requestId = (requestId ?? _newRequestId()).trim(),
        args =
            Map<String, Object?>.unmodifiable(Map<String, Object?>.from(args)) {
    if (this.command.isEmpty) {
      throw ArgumentError.value(
          command, 'command', 'command must be non-empty');
    }
    if (!kScoutAllowedArgsByCommand.containsKey(this.command)) {
      throw ArgumentError.value(
          command, 'command', 'unsupported bridge command');
    }
    if (this.requestId.isEmpty) {
      throw ArgumentError.value(
          requestId, 'requestId', 'request_id must be non-empty');
    }

    _assertJsonSafe(this.args, 'args');
    _assertNoSensitiveFields(this.args, 'args');
    _assertAllowedArgs(this.command, this.args);
    _assertValueShapes(this.command, this.args);
  }

  factory ScoutBridgeCommand.bootstrap({
    required String citadelSessionId,
    required String deviceId,
  }) {
    return ScoutBridgeCommand.raw(
      command: 'bridge.bootstrap',
      args: <String, Object?>{
        'citadel_session_id': citadelSessionId.trim(),
        'device_id': deviceId.trim(),
      },
    );
  }

  factory ScoutBridgeCommand.startSession({required String conversationId}) {
    return ScoutBridgeCommand.raw(
      command: 'session.start',
      args: <String, Object?>{'conversation_id': conversationId.trim()},
    );
  }

  factory ScoutBridgeCommand.stopSession({String reason = 'user_request'}) {
    return ScoutBridgeCommand.raw(
      command: 'session.stop',
      args: <String, Object?>{'reason': reason.trim()},
    );
  }

  factory ScoutBridgeCommand.openSessionWithContact({
    required String contactId,
    required String conversationId,
  }) {
    return ScoutBridgeCommand.raw(
      command: 'session.open_with_contact',
      args: <String, Object?>{
        'contact_id': contactId.trim(),
        'conversation_id': conversationId.trim(),
      },
    );
  }

  factory ScoutBridgeCommand.setMute({required bool muted}) {
    return ScoutBridgeCommand.raw(
      command: 'call.set_mute',
      args: <String, Object?>{'muted': muted},
    );
  }

  factory ScoutBridgeCommand.setGain({required double gain}) {
    return ScoutBridgeCommand.raw(
      command: 'call.set_gain',
      args: <String, Object?>{'gain': gain},
    );
  }

  factory ScoutBridgeCommand.listContacts() {
    return ScoutBridgeCommand.raw(command: 'contacts.list');
  }

  factory ScoutBridgeCommand.upsertContact({
    required String contactId,
    required String displayName,
    String notePreview = '',
    String avatarAsset = '',
    bool online = false,
  }) {
    return ScoutBridgeCommand.raw(
      command: 'contacts.upsert',
      args: <String, Object?>{
        'contact_id': contactId.trim(),
        'display_name': displayName.trim(),
        'note_preview': notePreview.trim(),
        'avatar_asset': avatarAsset.trim(),
        'online': online,
      },
    );
  }

  factory ScoutBridgeCommand.sendChatText({
    required String conversationId,
    required String text,
  }) {
    return ScoutBridgeCommand.raw(
      command: 'chat.send_text',
      args: <String, Object?>{
        'conversation_id': conversationId.trim(),
        'text': text.trim(),
      },
    );
  }

  factory ScoutBridgeCommand.listThreads() {
    return ScoutBridgeCommand.raw(command: 'chat.list_threads');
  }

  factory ScoutBridgeCommand.loadThread({
    required String conversationId,
  }) {
    return ScoutBridgeCommand.raw(
      command: 'chat.load_thread',
      args: <String, Object?>{'conversation_id': conversationId.trim()},
    );
  }

  factory ScoutBridgeCommand.syncCitadelState({
    required String lineHealth,
    required bool tunnelHealthy,
  }) {
    return ScoutBridgeCommand.raw(
      command: 'citadel.sync_state',
      args: <String, Object?>{
        'line_health': lineHealth.trim(),
        'tunnel_healthy': tunnelHealthy,
      },
    );
  }

  factory ScoutBridgeCommand.lineHealthSnapshot() {
    return ScoutBridgeCommand.raw(command: 'line_health.snapshot');
  }

  factory ScoutBridgeCommand.syncPullEvents({
    required String threadId,
    required int fromSequenceId,
    int maxEvents = 128,
  }) {
    return ScoutBridgeCommand.raw(
      command: 'sync.pull_events',
      args: <String, Object?>{
        'thread_id': threadId.trim(),
        'from_sequence_id': fromSequenceId,
        'max_events': maxEvents,
      },
    );
  }

  factory ScoutBridgeCommand.syncAckCheckpoint({
    required String deviceId,
    required String threadId,
    required int sequenceId,
  }) {
    return ScoutBridgeCommand.raw(
      command: 'sync.ack_checkpoint',
      args: <String, Object?>{
        'device_id': deviceId.trim(),
        'thread_id': threadId.trim(),
        'sequence_id': sequenceId,
      },
    );
  }

  factory ScoutBridgeCommand.syncStateHash({
    required String threadId,
  }) {
    return ScoutBridgeCommand.raw(
      command: 'sync.state_hash',
      args: <String, Object?>{'thread_id': threadId.trim()},
    );
  }

  factory ScoutBridgeCommand.consumePairTicket({
    required String ticketId,
    required String ticketCode,
    required String deviceId,
    required String pakeContext,
    required String fingerprint,
    required int expiresAtUnixSeconds,
    required String relayHint,
  }) {
    return ScoutBridgeCommand.raw(
      command: 'pairing.consume_ticket',
      args: <String, Object?>{
        'ticket_id': ticketId.trim(),
        'ticket_code': ticketCode.trim(),
        'device_id': deviceId.trim(),
        'pake_context': pakeContext.trim(),
        'fingerprint': fingerprint.trim(),
        'expires_at_unix': expiresAtUnixSeconds,
        'relay_hint': relayHint.trim(),
      },
    );
  }

  factory ScoutBridgeCommand.listPairedDevices() {
    return ScoutBridgeCommand.raw(command: 'pairing.devices');
  }

  final String command;
  final String requestId;
  final Map<String, Object?> args;

  Map<String, Object?> toPayload() {
    return <String, Object?>{
      'command': command,
      'request_id': requestId,
      'args': Map<String, Object?>.from(args),
    };
  }

  static void _assertAllowedArgs(String command, Map<String, Object?> args) {
    final Set<String> allowed = kScoutAllowedArgsByCommand[command]!;
    final Set<String> required = kScoutRequiredArgsByCommand[command]!;

    for (final String key in args.keys) {
      if (!allowed.contains(key)) {
        throw ArgumentError('unknown arg key `$key` for command `$command`');
      }
    }
    for (final String key in required) {
      if (!args.containsKey(key)) {
        throw ArgumentError(
            'missing required arg key `$key` for command `$command`');
      }
    }
  }

  static void _assertValueShapes(String command, Map<String, Object?> args) {
    switch (command) {
      case 'bridge.bootstrap':
        _assertNonEmptyString(args['citadel_session_id'], 'citadel_session_id');
        _assertNonEmptyString(args['device_id'], 'device_id');
        return;
      case 'session.start':
        _assertNonEmptyString(args['conversation_id'], 'conversation_id');
        return;
      case 'session.stop':
        _assertNonEmptyString(args['reason'], 'reason');
        return;
      case 'session.open_with_contact':
        _assertNonEmptyString(args['contact_id'], 'contact_id');
        _assertNonEmptyString(args['conversation_id'], 'conversation_id');
        return;
      case 'call.set_mute':
        if (args['muted'] is! bool) {
          throw ArgumentError('muted must be bool');
        }
        return;
      case 'call.set_gain':
        final Object? gainRaw = args['gain'];
        if (gainRaw is! num) {
          throw ArgumentError('gain must be numeric');
        }
        final double gain = gainRaw.toDouble();
        if (gain < 0.0 || gain > 2.0) {
          throw ArgumentError('gain must be in [0.0, 2.0]');
        }
        return;
      case 'chat.send_text':
        _assertNonEmptyString(args['conversation_id'], 'conversation_id');
        _assertNonEmptyString(args['text'], 'text');
        return;
      case 'contacts.list':
      case 'chat.list_threads':
      case 'pairing.devices':
        // no args
        return;
      case 'contacts.upsert':
        _assertNonEmptyString(args['contact_id'], 'contact_id');
        _assertNonEmptyString(args['display_name'], 'display_name');
        final Object? noteRaw = args['note_preview'];
        if (noteRaw != null && noteRaw is! String) {
          throw ArgumentError('note_preview must be string');
        }
        final Object? avatarRaw = args['avatar_asset'];
        if (avatarRaw != null && avatarRaw is! String) {
          throw ArgumentError('avatar_asset must be string');
        }
        if (args['online'] is! bool) {
          throw ArgumentError('online must be bool');
        }
        return;
      case 'chat.load_thread':
        _assertNonEmptyString(args['conversation_id'], 'conversation_id');
        return;
      case 'citadel.sync_state':
        final Object? lineHealthRaw = args['line_health'];
        if (lineHealthRaw is! String || lineHealthRaw.trim().isEmpty) {
          throw ArgumentError('line_health must be non-empty string');
        }
        if (!<String>{
          'online',
          'degraded',
          'offline',
          'suspended_by_os',
          'resync_pending',
        }
            .contains(lineHealthRaw.trim())) {
          throw ArgumentError(
            'line_health must be one of '
            'online, degraded, offline, suspended_by_os, resync_pending',
          );
        }
        if (args['tunnel_healthy'] is! bool) {
          throw ArgumentError('tunnel_healthy must be bool');
        }
        return;
      case 'line_health.snapshot':
        // no args
        return;
      case 'sync.pull_events':
        _assertNonEmptyString(args['thread_id'], 'thread_id');
        final Object? fromSequenceRaw = args['from_sequence_id'];
        if (fromSequenceRaw is! int || fromSequenceRaw <= 0) {
          throw ArgumentError('from_sequence_id must be positive integer');
        }
        final Object? maxEventsRaw = args['max_events'];
        if (maxEventsRaw is! int || maxEventsRaw <= 0) {
          throw ArgumentError('max_events must be positive integer');
        }
        return;
      case 'sync.ack_checkpoint':
        _assertNonEmptyString(args['device_id'], 'device_id');
        _assertNonEmptyString(args['thread_id'], 'thread_id');
        final Object? sequenceRaw = args['sequence_id'];
        if (sequenceRaw is! int || sequenceRaw < 0) {
          throw ArgumentError('sequence_id must be zero or positive integer');
        }
        return;
      case 'sync.state_hash':
        _assertNonEmptyString(args['thread_id'], 'thread_id');
        return;
      case 'pairing.consume_ticket':
        _assertNonEmptyString(args['ticket_id'], 'ticket_id');
        _assertNonEmptyString(args['ticket_code'], 'ticket_code');
        _assertNonEmptyString(args['device_id'], 'device_id');
        _assertNonEmptyString(args['pake_context'], 'pake_context');
        _assertNonEmptyString(args['fingerprint'], 'fingerprint');
        _assertNonEmptyString(args['relay_hint'], 'relay_hint');
        final Object? expiresAtRaw = args['expires_at_unix'];
        if (expiresAtRaw is! int) {
          throw ArgumentError('expires_at_unix must be integer');
        }
        if (expiresAtRaw <= 0) {
          throw ArgumentError('expires_at_unix must be positive');
        }
        return;
      default:
        throw ArgumentError('unsupported command `$command`');
    }
  }

  static void _assertNonEmptyString(Object? value, String key) {
    if (value is! String || value.trim().isEmpty) {
      throw ArgumentError('$key must be non-empty string');
    }
  }

  static void _assertJsonSafe(Object? value, String path) {
    if (value == null || value is num || value is String || value is bool) {
      return;
    }
    if (value is ByteBuffer || value is TypedData) {
      throw ArgumentError(
          'binary payload is forbidden at $path; audio bytes must remain in Rust');
    }
    if (value is List<Object?>) {
      for (int idx = 0; idx < value.length; idx++) {
        _assertJsonSafe(value[idx], '$path[$idx]');
      }
      return;
    }
    if (value is Map<Object?, Object?>) {
      for (final MapEntry<Object?, Object?> entry in value.entries) {
        if (entry.key is! String) {
          throw ArgumentError('non-string key at $path');
        }
        _assertJsonSafe(entry.value, '$path.${entry.key as String}');
      }
      return;
    }
    throw ArgumentError(
        'unsupported payload type `${value.runtimeType}` at $path');
  }

  static void _assertNoSensitiveFields(Object? value, String path) {
    if (value is Map<Object?, Object?>) {
      for (final MapEntry<Object?, Object?> entry in value.entries) {
        if (entry.key is! String) {
          continue;
        }
        final String key = entry.key as String;
        if (kScoutSensitiveFieldDenylist.contains(key)) {
          throw ArgumentError('sensitive field `$key` is forbidden at $path');
        }
        _assertNoSensitiveFields(entry.value, '$path.$key');
      }
      return;
    }
    if (value is List<Object?>) {
      for (int idx = 0; idx < value.length; idx++) {
        _assertNoSensitiveFields(value[idx], '$path[$idx]');
      }
    }
  }

  static String _newRequestId() {
    final int nowMicros = DateTime.now().microsecondsSinceEpoch;
    final int nonce = Random().nextInt(1 << 31);
    return '${nowMicros.toRadixString(36)}-${nonce.toRadixString(36)}';
  }
}

class ScoutBridgeEvent {
  ScoutBridgeEvent({
    required this.requestId,
    required this.status,
    Map<String, Object?> data = const <String, Object?>{},
  }) : data = Map<String, Object?>.unmodifiable(_sanitizeEventData(data));

  final String requestId;
  final String status;
  final Map<String, Object?> data;

  bool get isOk => status == 'ok';

  static Map<String, Object?> _sanitizeEventData(Map<String, Object?> input) {
    final Map<String, Object?> output = <String, Object?>{};
    for (final MapEntry<String, Object?> entry in input.entries) {
      final String key = entry.key;
      if (!kScoutApprovedEventFields.contains(key)) {
        continue;
      }
      output[key] = _sanitizeValue(entry.value, key);
    }
    return output;
  }

  static Object? _sanitizeValue(Object? value, String path) {
    if (value == null || value is num || value is String || value is bool) {
      return value;
    }
    if (value is ByteBuffer || value is TypedData) {
      return '[redacted]';
    }
    if (value is List<Object?>) {
      return value
          .asMap()
          .entries
          .map((MapEntry<int, Object?> entry) =>
              _sanitizeValue(entry.value, '$path[${entry.key}]'))
          .toList(growable: false);
    }
    if (value is Map<Object?, Object?>) {
      final Map<String, Object?> output = <String, Object?>{};
      for (final MapEntry<Object?, Object?> entry in value.entries) {
        final Object? rawKey = entry.key;
        if (rawKey is! String) {
          continue;
        }
        if (kScoutSensitiveFieldDenylist.contains(rawKey)) {
          output[rawKey] = '[redacted]';
          continue;
        }
        output[rawKey] = _sanitizeValue(entry.value, '$path.$rawKey');
      }
      return output;
    }
    return value.toString();
  }
}

abstract interface class ScoutFrbBridgeApi {
  Future<ScoutBridgeEvent> dispatch(ScoutBridgeCommand command);
}

abstract interface class ClosableScoutFrbBridgeApi {
  Future<void> close();
}

class InMemoryScoutFrbBridgeApi implements ScoutFrbBridgeApi {
  InMemoryScoutFrbBridgeApi() {
    _seedFixtures();
  }

  bool sessionActive = false;
  bool muted = false;
  double gain = 1.0;
  String lineHealth = 'offline';
  String? citadelSessionId;
  String? deviceId;
  String? _activeContactId;
  int _messageCounter = 0;
  int _syncSequenceCounter = 0;
  final Map<String, List<Map<String, Object?>>> _threadEvents =
      <String, List<Map<String, Object?>>>{};
  final Map<String, int> _checkpointsByThread = <String, int>{};
  final Map<String, Map<String, Object?>> _contactsById =
      <String, Map<String, Object?>>{};
  final Map<String, List<Map<String, Object?>>> _messagesByThread =
      <String, List<Map<String, Object?>>>{};
  final List<Map<String, Object?>> _pairedDevices = <Map<String, Object?>>[];
  final List<ScoutBridgeCommand> commandLog = <ScoutBridgeCommand>[];

  @override
  Future<ScoutBridgeEvent> dispatch(ScoutBridgeCommand command) async {
    commandLog.add(command);
    switch (command.command) {
      case 'bridge.bootstrap':
        citadelSessionId = command.args['citadel_session_id'] as String;
        deviceId = command.args['device_id'] as String;
        return ScoutBridgeEvent(
          requestId: command.requestId,
          status: 'ok',
          data: <String, Object?>{
            'citadel_session_id': citadelSessionId,
            'device_id': deviceId,
            'session_active': sessionActive,
            'line_health': lineHealth,
            'security_boundary': 'rust',
            'handled_command': command.command,
          },
        );
      case 'session.start':
        sessionActive = true;
        return _statusEvent(command.requestId, command.command);
      case 'session.stop':
        sessionActive = false;
        return _statusEvent(command.requestId, command.command);
      case 'session.open_with_contact':
        sessionActive = true;
        _activeContactId = command.args['contact_id'] as String;
        return ScoutBridgeEvent(
          requestId: command.requestId,
          status: 'ok',
          data: <String, Object?>{
            'active_contact_id': _activeContactId,
            'thread_id': command.args['conversation_id'],
            'session_status_ux': 'Voice session active',
            ..._statusData(command.command),
          },
        );
      case 'call.set_mute':
        muted = command.args['muted'] as bool;
        return _statusEvent(command.requestId, command.command);
      case 'call.set_gain':
        gain = (command.args['gain'] as num).toDouble();
        return _statusEvent(command.requestId, command.command);
      case 'contacts.list':
        return ScoutBridgeEvent(
          requestId: command.requestId,
          status: 'ok',
          data: <String, Object?>{
            'contacts': _contactsById.values
                .map((Map<String, Object?> item) => Map<String, Object?>.from(item))
                .toList(growable: false),
            ..._statusData(command.command),
          },
        );
      case 'contacts.upsert':
        final String contactId = command.args['contact_id'] as String;
        final Map<String, Object?> contact = _contactsById.putIfAbsent(
          contactId,
          () => <String, Object?>{
            'contact_id': contactId,
            'display_name': command.args['display_name'] as String,
            'note_preview': '',
            'avatar_asset': '',
            'online': false,
          },
        );
        contact['display_name'] = command.args['display_name'] as String;
        contact['note_preview'] = command.args['note_preview'] as String? ?? '';
        contact['avatar_asset'] = command.args['avatar_asset'] as String? ?? '';
        contact['online'] = command.args['online'] == true;
        return ScoutBridgeEvent(
          requestId: command.requestId,
          status: 'ok',
          data: <String, Object?>{
            'contacts': _contactsById.values
                .map((Map<String, Object?> item) => Map<String, Object?>.from(item))
                .toList(growable: false),
            ..._statusData(command.command),
          },
        );
      case 'chat.send_text':
        _messageCounter += 1;
        final String conversationId = command.args['conversation_id'] as String;
        final String contactId = _contactIdFromConversationId(conversationId);
        _syncSequenceCounter += 1;
        _threadEvents.putIfAbsent(
          conversationId,
          () => <Map<String, Object?>>[],
        ).add(
          <String, Object?>{
            'thread_id': conversationId,
            'sequence_id': _syncSequenceCounter,
            'event_id': 'msg-$_messageCounter',
            'payload': <String, Object?>{
              'message_id': 'msg-$_messageCounter',
              'chat_preview': command.args['text'],
            },
          },
        );
        _messagesByThread
            .putIfAbsent(conversationId, () => <Map<String, Object?>>[])
            .add(<String, Object?>{
          'message_id': 'msg-$_messageCounter',
          'conversation_id': conversationId,
          'sender_id': 'self',
          'preview_text': command.args['text'],
          'created_at_unix': DateTime.now().millisecondsSinceEpoch ~/ 1000,
          'outgoing': true,
        });
        _activeContactId = contactId;
        return ScoutBridgeEvent(
          requestId: command.requestId,
          status: 'ok',
          data: <String, Object?>{
            'message_id': 'msg-$_messageCounter',
            'chat_preview': command.args['text'],
            'thread_id': conversationId,
            'active_contact_id': contactId,
            'messages': _messagesByThread[conversationId]!
                .map((Map<String, Object?> item) => Map<String, Object?>.from(item))
                .toList(growable: false),
            'session_active': sessionActive,
            'line_health': lineHealth,
            'muted': muted,
            'gain': gain,
            'handled_command': command.command,
            'security_boundary': 'rust',
          },
        );
      case 'chat.list_threads':
        return ScoutBridgeEvent(
          requestId: command.requestId,
          status: 'ok',
          data: <String, Object?>{
            'threads': _threads(),
            ..._statusData(command.command),
          },
        );
      case 'chat.load_thread':
        final String conversationId = command.args['conversation_id'] as String;
        return ScoutBridgeEvent(
          requestId: command.requestId,
          status: 'ok',
          data: <String, Object?>{
            'thread_id': conversationId,
            'messages': (_messagesByThread[conversationId] ?? <Map<String, Object?>>[])
                .map((Map<String, Object?> item) => Map<String, Object?>.from(item))
                .toList(growable: false),
            ..._statusData(command.command),
          },
        );
      case 'citadel.sync_state':
        lineHealth = command.args['line_health'] as String;
        return _statusEvent(command.requestId, command.command);
      case 'line_health.snapshot':
        return _statusEvent(command.requestId, command.command);
      case 'sync.pull_events':
        final String threadId = command.args['thread_id'] as String;
        final int fromSequenceId = command.args['from_sequence_id'] as int;
        final int maxEvents = command.args['max_events'] as int;
        final List<Map<String, Object?>> events =
            _threadEvents[threadId] ?? <Map<String, Object?>>[];
        final List<Map<String, Object?>> candidates = events
            .where(
              (Map<String, Object?> event) =>
                  ((event['sequence_id'] as int?) ?? 0) >= fromSequenceId,
            )
            .toList(growable: false);
        final List<Map<String, Object?>> selected =
            candidates.take(maxEvents).toList(growable: false);
        return ScoutBridgeEvent(
          requestId: command.requestId,
          status: 'ok',
          data: <String, Object?>{
            'thread_id': threadId,
            'sync_events': selected
                .map((Map<String, Object?> event) => Map<String, Object?>.from(event))
                .toList(growable: false),
            'has_more': candidates.length > selected.length,
            'latest_sequence_id': events.isEmpty
                ? 0
                : ((events.last['sequence_id'] as int?) ?? 0),
            'state_hash': _threadStateHash(threadId),
            'handled_command': command.command,
            'security_boundary': 'rust',
          },
        );
      case 'sync.ack_checkpoint':
        final String threadId = command.args['thread_id'] as String;
        final String deviceId = command.args['device_id'] as String;
        final int sequenceId = command.args['sequence_id'] as int;
        _checkpointsByThread['$deviceId::$threadId'] = sequenceId;
        return ScoutBridgeEvent(
          requestId: command.requestId,
          status: 'ok',
          data: <String, Object?>{
            'checkpoint': <String, Object?>{
              'device_id': deviceId,
              'thread_id': threadId,
              'sequence_id': sequenceId,
            },
            'handled_command': command.command,
            'security_boundary': 'rust',
          },
        );
      case 'sync.state_hash':
        final String threadId = command.args['thread_id'] as String;
        final List<Map<String, Object?>> events =
            _threadEvents[threadId] ?? <Map<String, Object?>>[];
        return ScoutBridgeEvent(
          requestId: command.requestId,
          status: 'ok',
          data: <String, Object?>{
            'thread_id': threadId,
            'state_hash': _threadStateHash(threadId),
            'latest_sequence_id': events.isEmpty
                ? 0
                : ((events.last['sequence_id'] as int?) ?? 0),
            'handled_command': command.command,
            'security_boundary': 'rust',
          },
        );
      case 'pairing.consume_ticket':
        final int expiresAtUnix = command.args['expires_at_unix'] as int;
        final int nowUnix = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        if (expiresAtUnix <= nowUnix) {
          return ScoutBridgeEvent(
            requestId: command.requestId,
            status: 'error',
            data: <String, Object?>{
              'pairing_status': 'rejected',
              'pairing_status_ux': 'Ticket expired. Generate a new ticket.',
              'reason': 'ticket_expired',
              'handled_command': command.command,
              'security_boundary': 'rust',
            },
          );
        }
        final String pairedId = (command.args['device_id'] as String? ?? '')
            .trim()
            .isEmpty
            ? 'scout-device'
            : (command.args['device_id'] as String).trim();
        _pairedDevices.removeWhere(
            (Map<String, Object?> item) => item['device_id'] == pairedId);
        _pairedDevices.add(<String, Object?>{
          'device_id': pairedId,
          'device_alias': 'VoiceSource Desktop',
          'platform': 'Windows',
          'trust_state': 'approved',
          'paired_at_unix': nowUnix,
        });
        return ScoutBridgeEvent(
          requestId: command.requestId,
          status: 'ok',
          data: <String, Object?>{
            'pairing_status': 'accepted',
            'pairing_status_ux': 'Paired with VoiceSource Desktop on Windows',
            'paired_devices': _pairedDevices
                .map((Map<String, Object?> item) => Map<String, Object?>.from(item))
                .toList(growable: false),
            'handled_command': command.command,
            'security_boundary': 'rust',
          },
        );
      case 'pairing.devices':
        return ScoutBridgeEvent(
          requestId: command.requestId,
          status: 'ok',
          data: <String, Object?>{
            'paired_devices': _pairedDevices
                .map((Map<String, Object?> item) => Map<String, Object?>.from(item))
                .toList(growable: false),
            ..._statusData(command.command),
          },
        );
      default:
        return ScoutBridgeEvent(
          requestId: command.requestId,
          status: 'error',
          data: <String, Object?>{
            'reason': 'unsupported_command',
            'handled_command': command.command,
            'security_boundary': 'rust',
          },
        );
    }
  }

  ScoutBridgeEvent _statusEvent(String requestId, String command) {
    return ScoutBridgeEvent(
      requestId: requestId,
      status: 'ok',
      data: _statusData(command),
    );
  }

  Map<String, Object?> _statusData(String command) {
    return <String, Object?>{
      'session_active': sessionActive,
      'line_health': lineHealth,
      'muted': muted,
      'gain': gain,
      'handled_command': command,
      'security_boundary': 'rust',
    };
  }

  String _threadStateHash(String threadId) {
    final List<Map<String, Object?>> events =
        _threadEvents[threadId] ?? <Map<String, Object?>>[];
    final List<Map<String, Object?>> normalized = events
        .map(
          (Map<String, Object?> event) => <String, Object?>{
            'sequence_id': event['sequence_id'],
            'event_id': event['event_id'],
            'payload': event['payload'],
          },
        )
        .toList(growable: false);
    final List<int> bytes = utf8.encode(jsonEncode(normalized));
    final int digest = bytes.fold<int>(
      0,
      (int hash, int value) => (hash * 37 + value) & 0x7fffffff,
    );
    return digest.toRadixString(16).padLeft(8, '0');
  }

  List<Map<String, Object?>> _threads() {
    final int nowUnix = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final List<Map<String, Object?>> items = <Map<String, Object?>>[];
    final List<String> conversationIds = _messagesByThread.keys.toList()..sort();
    for (final String conversationId in conversationIds) {
      final List<Map<String, Object?>> messages =
          _messagesByThread[conversationId] ?? <Map<String, Object?>>[];
      final Map<String, Object?>? latest =
          messages.isEmpty ? null : messages.last;
      items.add(<String, Object?>{
        'conversation_id': conversationId,
        'contact_id': _contactIdFromConversationId(conversationId),
        'last_preview': (latest?['preview_text'] as String?) ?? '',
        'last_message_at_unix':
            (latest?['created_at_unix'] as int?) ?? nowUnix,
        'unread_count': 0,
      });
    }
    return items;
  }

  void _seedFixtures() {
    if (_contactsById.isNotEmpty) {
      return;
    }
    final int nowUnix = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    _contactsById['contact-alex'] = <String, Object?>{
      'contact_id': 'contact-alex',
      'display_name': 'Alex Carter',
      'note_preview': 'Prefers voice after 6pm',
      'avatar_asset': '',
      'online': true,
      'updated_at_unix': nowUnix,
    };
    _contactsById['contact-riley'] = <String, Object?>{
      'contact_id': 'contact-riley',
      'display_name': 'Riley Kim',
      'note_preview': 'Emergency coordination contact',
      'avatar_asset': '',
      'online': false,
      'updated_at_unix': nowUnix,
    };
    _messagesByThread['conversation-contact-alex'] = <Map<String, Object?>>[
      <String, Object?>{
        'message_id': 'msg-seed-1',
        'conversation_id': 'conversation-contact-alex',
        'sender_id': 'contact-alex',
        'preview_text': 'Ping me when you are online.',
        'created_at_unix': nowUnix - 60,
        'outgoing': false,
      },
    ];
    _messagesByThread['conversation-contact-riley'] = <Map<String, Object?>>[
      <String, Object?>{
        'message_id': 'msg-seed-2',
        'conversation_id': 'conversation-contact-riley',
        'sender_id': 'self',
        'preview_text': 'Status check complete.',
        'created_at_unix': nowUnix - 120,
        'outgoing': true,
      },
    ];
  }

  String _contactIdFromConversationId(String conversationId) {
    const String prefix = 'conversation-';
    if (conversationId.startsWith(prefix) &&
        conversationId.length > prefix.length) {
      return conversationId.substring(prefix.length);
    }
    return _activeContactId ?? 'contact-alex';
  }
}

class SubprocessScoutFrbBridgeApi
    implements ScoutFrbBridgeApi, ClosableScoutFrbBridgeApi {
  SubprocessScoutFrbBridgeApi({
    this.pythonExecutable = 'python',
    this.bridgeModule = 'citadel.daemon.ui_bridge',
    this.workingDirectory,
    this.sessionId = 'scout-ui-session',
    this.nodeId = 'scout-ui-node',
    this.fingerprint = 'trusted-fingerprint',
    this.transport = 'named_pipe',
    this.peerId = 'local-process',
    this.sandboxProfile = 'restricted',
    this.unlockSecret = 'ui-unlock-secret-12345',
    this.commandTimeout = const Duration(seconds: 15),
    this.persistentSession = false,
    this.environment = const <String, String>{},
  });

  final String pythonExecutable;
  final String bridgeModule;
  final String? workingDirectory;
  final String sessionId;
  final String nodeId;
  final String fingerprint;
  final String transport;
  final String peerId;
  final String sandboxProfile;
  final String unlockSecret;
  final Duration commandTimeout;
  final bool persistentSession;
  final Map<String, String> environment;

  bool _sessionActive = false;
  bool _muted = false;
  double _gain = 1.0;
  String _lineHealth = 'offline';
  String? _citadelSessionId;
  String? _deviceId;
  String? _activeContactId;
  int _messageCounter = 0;
  Process? _process;
  StreamSubscription<String>? _stdoutSubscription;
  StreamSubscription<String>? _stderrSubscription;
  final Queue<Completer<Map<String, Object?>>> _pending =
      Queue<Completer<Map<String, Object?>>>();
  final StringBuffer _stderrBuffer = StringBuffer();
  Future<void>? _startFuture;

  @override
  Future<ScoutBridgeEvent> dispatch(ScoutBridgeCommand command) async {
    if (_isUiOnlyCommand(command.command)) {
      final Map<String, Object?> localEvent = _dispatchUiOnlyCommand(command);
      final String localStatus = (localEvent['status'] as String? ?? '').trim();
      final Map<Object?, Object?> localRaw =
          _extractDataMap(localEvent['data']);
      final Map<String, Object?> normalized = _normalizeData(
        command: command,
        status: localStatus,
        dataRaw: localRaw,
      );
      return ScoutBridgeEvent(
        requestId: command.requestId,
        status: localStatus,
        data: normalized,
      );
    }
    final Map<String, Object?> daemonEvent =
        command.command == 'pairing.consume_ticket'
            ? await _dispatchPairingConsume(command)
            : await _executeDaemonPayload(_toDaemonPayload(command));

    final String requestId =
        (daemonEvent['request_id'] as String? ?? '').trim();
    final String status = (daemonEvent['status'] as String? ?? '').trim();
    final Object? dataRaw = daemonEvent['data'];
    if (requestId.isEmpty ||
        status.isEmpty ||
        dataRaw is! Map<Object?, Object?>) {
      throw StateError(
          'scout bridge returned invalid event payload: $daemonEvent');
    }

    final Map<String, Object?> data = _normalizeData(
      command: command,
      status: status,
      dataRaw: dataRaw,
    );
    return ScoutBridgeEvent(requestId: requestId, status: status, data: data);
  }

  @override
  Future<void> close() async {
    final Process? process = _process;
    if (process != null) {
      try {
        process.stdin.writeln(
          jsonEncode(
            <String, Object?>{
              'request_id': 'shutdown',
              'control': 'shutdown',
            },
          ),
        );
      } catch (_) {
        // Ignore shutdown write failures.
      }
      try {
        await process.exitCode.timeout(const Duration(seconds: 2));
      } on TimeoutException {
        process.kill(ProcessSignal.sigterm);
      }
    }
    await _stdoutSubscription?.cancel();
    await _stderrSubscription?.cancel();
    _stdoutSubscription = null;
    _stderrSubscription = null;
    _process = null;
    _failPending('scout bridge closed');
  }

  Map<String, Object?> _normalizeData({
    required ScoutBridgeCommand command,
    required String status,
    required Map<Object?, Object?> dataRaw,
  }) {
    final Map<String, Object?> data = <String, Object?>{};
    for (final MapEntry<Object?, Object?> entry in dataRaw.entries) {
      if (entry.key is String) {
        data[entry.key as String] = entry.value;
      }
    }

    if (status == 'ok') {
      switch (command.command) {
        case 'bridge.bootstrap':
          _citadelSessionId = command.args['citadel_session_id'] as String;
          _deviceId = command.args['device_id'] as String;
          break;
        case 'session.start':
          _sessionActive = true;
          break;
        case 'session.stop':
          _sessionActive = false;
          break;
        case 'session.open_with_contact':
          _activeContactId = command.args['contact_id'] as String;
          _sessionActive = true;
          break;
        case 'call.set_mute':
          _muted = command.args['muted'] as bool;
          break;
        case 'call.set_gain':
          _gain = (command.args['gain'] as num).toDouble();
          break;
        case 'citadel.sync_state':
          _lineHealth = command.args['line_health'] as String;
          break;
        case 'chat.send_text':
          _messageCounter += 1;
          break;
      }
    }

    data.putIfAbsent('session_active', () => _sessionActive);
    data.putIfAbsent('line_health', () => _lineHealth);
    data.putIfAbsent('muted', () => _muted);
    data.putIfAbsent('gain', () => _gain);
    data.putIfAbsent('handled_command', () => command.command);
    data.putIfAbsent('security_boundary', () => 'rust');

    if (command.command == 'bridge.bootstrap') {
      data.putIfAbsent('citadel_session_id', () => _citadelSessionId);
      data.putIfAbsent('device_id', () => _deviceId);
    }
    if (command.command == 'chat.send_text' && status == 'ok') {
      data.putIfAbsent('message_id', () => 'msg-$_messageCounter');
      data.putIfAbsent('chat_preview', () => command.args['text']);
    }
    if (command.command == 'pairing.consume_ticket') {
      if (status == 'ok') {
        data.putIfAbsent('pairing_status', () => 'accepted');
        data.putIfAbsent(
            'pairing_status_ux', () => 'Paired with VoiceSource Desktop');
      } else {
        data.putIfAbsent('pairing_status', () => 'rejected');
        data.putIfAbsent(
            'pairing_status_ux', () => 'Pairing failed. Try a fresh ticket.');
      }
    }
    if (command.command == 'session.open_with_contact') {
      data.putIfAbsent('active_contact_id', () => _activeContactId);
      data.putIfAbsent('thread_id', () => command.args['conversation_id']);
      data.putIfAbsent('session_status_ux', () => 'Voice session active');
    }

    return data;
  }

  bool _isUiOnlyCommand(String command) {
    return command == 'contacts.list' ||
        command == 'contacts.upsert' ||
        command == 'chat.list_threads' ||
        command == 'chat.load_thread' ||
        command == 'session.open_with_contact' ||
        command == 'pairing.devices';
  }

  Map<String, Object?> _dispatchUiOnlyCommand(ScoutBridgeCommand command) {
    final int nowUnix = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final List<Map<String, Object?>> contacts = <Map<String, Object?>>[
      <String, Object?>{
        'contact_id': 'contact-alex',
        'display_name': 'Alex Carter',
        'note_preview': 'Prefers voice after 6pm',
        'avatar_asset': '',
        'online': true,
        'updated_at_unix': nowUnix,
      },
      <String, Object?>{
        'contact_id': 'contact-riley',
        'display_name': 'Riley Kim',
        'note_preview': 'Emergency coordination contact',
        'avatar_asset': '',
        'online': false,
        'updated_at_unix': nowUnix,
      },
    ];
    final List<Map<String, Object?>> threads = <Map<String, Object?>>[
      <String, Object?>{
        'conversation_id': 'conversation-contact-alex',
        'contact_id': 'contact-alex',
        'last_preview': 'Ping me when you are online.',
        'last_message_at_unix': nowUnix - 60,
        'unread_count': 0,
      },
      <String, Object?>{
        'conversation_id': 'conversation-contact-riley',
        'contact_id': 'contact-riley',
        'last_preview': 'Status check complete.',
        'last_message_at_unix': nowUnix - 120,
        'unread_count': 0,
      },
    ];
    final List<Map<String, Object?>> pairedDevices = <Map<String, Object?>>[
      <String, Object?>{
        'device_id': _deviceId ?? 'scout-device',
        'device_alias': 'VoiceSource Desktop',
        'platform': 'Windows',
        'trust_state': 'approved',
        'paired_at_unix': nowUnix - 300,
      },
    ];
    switch (command.command) {
      case 'contacts.list':
      case 'contacts.upsert':
        return <String, Object?>{
          'request_id': command.requestId,
          'status': 'ok',
          'data': <String, Object?>{'contacts': contacts},
        };
      case 'chat.list_threads':
        return <String, Object?>{
          'request_id': command.requestId,
          'status': 'ok',
          'data': <String, Object?>{'threads': threads},
        };
      case 'chat.load_thread':
        final String conversationId = command.args['conversation_id'] as String;
        return <String, Object?>{
          'request_id': command.requestId,
          'status': 'ok',
          'data': <String, Object?>{
            'thread_id': conversationId,
            'messages': <Map<String, Object?>>[
              <String, Object?>{
                'message_id': 'msg-ui-1',
                'conversation_id': conversationId,
                'sender_id': 'contact',
                'preview_text': 'Subprocess thread loaded.',
                'created_at_unix': nowUnix - 30,
                'outgoing': false,
              },
            ],
          },
        };
      case 'session.open_with_contact':
        _activeContactId = command.args['contact_id'] as String;
        _sessionActive = true;
        return <String, Object?>{
          'request_id': command.requestId,
          'status': 'ok',
          'data': <String, Object?>{
            'active_contact_id': _activeContactId,
            'thread_id': command.args['conversation_id'],
            'session_status_ux': 'Voice session active',
          },
        };
      case 'pairing.devices':
        return <String, Object?>{
          'request_id': command.requestId,
          'status': 'ok',
          'data': <String, Object?>{'paired_devices': pairedDevices},
        };
      default:
        return <String, Object?>{
          'request_id': command.requestId,
          'status': 'error',
          'data': const <String, Object?>{'reason': 'unsupported_command'},
        };
    }
  }

  Map<String, Object?> _toDaemonPayload(ScoutBridgeCommand command) {
    return command.toPayload();
  }

  Future<Map<String, Object?>> _dispatchPairingConsume(
      ScoutBridgeCommand command) async {
    final int expiresAtUnix = command.args['expires_at_unix'] as int;
    final int nowUnix = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    if (expiresAtUnix <= nowUnix) {
      return <String, Object?>{
        'request_id': command.requestId,
        'status': 'error',
        'data': <String, Object?>{'reason': 'ticket_expired'},
      };
    }

    final String ticketCode =
        (command.args['ticket_code'] as String?)?.trim() ?? '';
    final String deviceId =
        (command.args['device_id'] as String?)?.trim() ?? '';
    final String deviceLabel =
        'Scout ${deviceId.isEmpty ? 'Device' : deviceId}';
    final String devicePublicKey = _devicePublicKeyFor(deviceId);
    final String clientNonce = _newClientNonce();
    final String deviceFingerprint =
        (command.args['fingerprint'] as String?)?.trim() ?? '';

    final Map<String, Object?> beginPayload = <String, Object?>{
      'command': 'pairing.pake.begin',
      'request_id': '${command.requestId}-begin',
      'args': <String, Object?>{
        'ticket_code': ticketCode,
        'device_id': deviceId,
        'device_label': deviceLabel,
        'fingerprint': deviceFingerprint,
        'device_public_key': devicePublicKey,
        'client_nonce': clientNonce,
      },
    };
    final Map<String, Object?> beginEvent =
        await _executeDaemonPayload(beginPayload);
    final String beginStatus = (beginEvent['status'] as String? ?? '').trim();
    if (beginStatus != 'ok') {
      return <String, Object?>{
        'request_id': command.requestId,
        'status': 'error',
        'data': Map<String, Object?>.from(_extractDataMap(beginEvent['data'])),
      };
    }

    final Map<Object?, Object?> beginData = _extractDataMap(beginEvent['data']);
    final Map<Object?, Object?> challenge =
        _extractDataMap(beginData['pake_challenge']);
    final String clientProof = _deriveClientProof(
      ticketId: _requiredString(beginData, 'ticket_id'),
      ticketCode: _requiredString(beginData, 'ticket_code'),
      pakeContext: _requiredString(beginData, 'pake_context'),
      issuerNodeId: _requiredString(beginData, 'issuer_node_id'),
      deviceId: deviceId,
      deviceFingerprint: deviceFingerprint,
      devicePublicKey: devicePublicKey,
      clientNonce: clientNonce,
      serverNonce: _requiredString(challenge, 'server_nonce'),
    );

    final Map<String, Object?> finishPayload = <String, Object?>{
      'command': 'pairing.pake.finish',
      'request_id': command.requestId,
      'args': <String, Object?>{
        'pake_session_id': _requiredString(challenge, 'pake_session_id'),
        'client_proof': clientProof,
      },
    };
    return _executeDaemonPayload(finishPayload);
  }

  Future<Map<String, Object?>> _executeDaemonPayload(
      Map<String, Object?> payload) async {
    if (persistentSession) {
      return _executeDaemonPayloadPersistent(payload);
    }
    return _executeDaemonPayloadSingle(payload);
  }

  Future<Map<String, Object?>> _executeDaemonPayloadSingle(
      Map<String, Object?> payload) async {
    final String payloadJson = jsonEncode(payload);
    late final ProcessResult result;
    try {
      result = await Process.run(
        pythonExecutable,
        <String>[
          '-m',
          bridgeModule,
          '--payload-json',
          payloadJson,
          '--unlock-secret',
          unlockSecret,
          '--session-id',
          sessionId,
          '--node-id',
          nodeId,
          '--fingerprint',
          fingerprint,
          '--transport',
          transport,
          '--peer-id',
          peerId,
          '--sandbox-profile',
          sandboxProfile,
        ],
        workingDirectory: workingDirectory,
        environment: environment,
        runInShell: false,
      ).timeout(commandTimeout);
    } on TimeoutException {
      throw StateError(
        'scout bridge subprocess timed out after ${commandTimeout.inSeconds}s',
      );
    }

    if (result.exitCode != 0) {
      throw StateError(
        'scout bridge process failed with exit ${result.exitCode}: ${result.stderr}',
      );
    }

    final String stdout = (result.stdout ?? '').toString().trim();
    if (stdout.isEmpty) {
      throw StateError('scout bridge returned empty output');
    }
    final Object? decoded = jsonDecode(stdout);
    if (decoded is! Map<Object?, Object?>) {
      throw StateError('scout bridge returned non-object JSON: $stdout');
    }
    return _coerceStringKeyMap(decoded);
  }

  Future<Map<String, Object?>> _executeDaemonPayloadPersistent(
      Map<String, Object?> payload) async {
    await _ensurePersistentProcess();
    final Process process = _process!;
    final Completer<Map<String, Object?>> completer =
        Completer<Map<String, Object?>>();
    _pending.addLast(completer);
    try {
      process.stdin.writeln(jsonEncode(payload));
    } catch (error) {
      _removePending(completer);
      throw StateError('failed to write payload to scout bridge: $error');
    }

    return completer.future.timeout(
      commandTimeout,
      onTimeout: () {
        _removePending(completer);
        throw TimeoutException(
          'scout bridge response timed out after ${commandTimeout.inSeconds}s',
        );
      },
    );
  }

  Future<void> _ensurePersistentProcess() async {
    if (_process != null) {
      return;
    }
    final Future<void>? inFlight = _startFuture;
    if (inFlight != null) {
      await inFlight;
      return;
    }
    final Future<void> startFuture = _startPersistentProcess();
    _startFuture = startFuture;
    try {
      await startFuture;
    } finally {
      if (identical(_startFuture, startFuture)) {
        _startFuture = null;
      }
    }
  }

  Future<void> _startPersistentProcess() async {
    final Process process = await Process.start(
      pythonExecutable,
      <String>[
        '-u',
        '-m',
        bridgeModule,
        '--stream',
        '--unlock-secret',
        unlockSecret,
        '--session-id',
        sessionId,
        '--node-id',
        nodeId,
        '--fingerprint',
        fingerprint,
        '--transport',
        transport,
        '--peer-id',
        peerId,
        '--sandbox-profile',
        sandboxProfile,
      ],
      workingDirectory: workingDirectory,
      environment: environment,
      runInShell: false,
    );
    _process = process;
    _stdoutSubscription = process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(
          _handlePersistentStdoutLine,
          onError: (Object error) =>
              _failPending('scout bridge stdout error: $error'),
          onDone: () => _failPending('scout bridge stdout closed'),
          cancelOnError: false,
        );
    _stderrSubscription = process.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((String line) {
      if (_stderrBuffer.isNotEmpty) {
        _stderrBuffer.write('\n');
      }
      _stderrBuffer.write(line);
    }, cancelOnError: false);

    unawaited(
      process.exitCode.then((int code) {
        final String stderr = _stderrBuffer.toString().trim();
        final String suffix = stderr.isEmpty ? '' : ' | stderr: $stderr';
        _failPending('scout bridge exited with code $code$suffix');
        _process = null;
      }),
    );
  }

  void _handlePersistentStdoutLine(String line) {
    if (_pending.isEmpty) {
      return;
    }
    final Completer<Map<String, Object?>> completer = _pending.removeFirst();
    try {
      final Object? decoded = jsonDecode(line);
      if (decoded is! Map<Object?, Object?>) {
        throw StateError('scout bridge returned non-object JSON: $line');
      }
      completer.complete(_coerceStringKeyMap(decoded));
    } catch (error) {
      completer.completeError(error);
    }
  }

  Map<String, Object?> _coerceStringKeyMap(Map<Object?, Object?> input) {
    final Map<String, Object?> output = <String, Object?>{};
    for (final MapEntry<Object?, Object?> entry in input.entries) {
      if (entry.key is String) {
        output[entry.key as String] = entry.value;
      }
    }
    return output;
  }

  Map<Object?, Object?> _extractDataMap(Object? raw) {
    if (raw is Map<Object?, Object?>) {
      return raw;
    }
    return <Object?, Object?>{};
  }

  String _requiredString(Map<Object?, Object?> value, String key) {
    final String result = (value[key] as String? ?? '').trim();
    if (result.isEmpty) {
      throw StateError('missing `$key` in daemon payload');
    }
    return result;
  }

  String _devicePublicKeyFor(String deviceId) {
    final String normalized =
        deviceId.trim().isEmpty ? 'scout-device' : deviceId.trim();
    return 'scout-public-key::$normalized';
  }

  String _newClientNonce() {
    final int nowMicros = DateTime.now().microsecondsSinceEpoch;
    return 'cn-${nowMicros.toRadixString(16)}';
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

  void _removePending(Completer<Map<String, Object?>> target) {
    final Queue<Completer<Map<String, Object?>>> replacement =
        Queue<Completer<Map<String, Object?>>>();
    while (_pending.isNotEmpty) {
      final Completer<Map<String, Object?>> current = _pending.removeFirst();
      if (!identical(current, target)) {
        replacement.addLast(current);
      }
    }
    _pending.addAll(replacement);
  }

  void _failPending(String reason) {
    while (_pending.isNotEmpty) {
      final Completer<Map<String, Object?>> completer = _pending.removeFirst();
      if (!completer.isCompleted) {
        completer.completeError(StateError(reason));
      }
    }
  }
}

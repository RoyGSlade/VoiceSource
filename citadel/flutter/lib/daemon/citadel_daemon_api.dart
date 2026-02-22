import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

class DaemonCommand {
  DaemonCommand({
    required this.command,
    Map<String, Object?> args = const <String, Object?>{},
    this.capabilityToken,
    String? requestId,
  })  : requestId = (requestId ?? _newRequestId()).trim(),
        args =
            Map<String, Object?>.unmodifiable(Map<String, Object?>.from(args)) {
    if (command.trim().isEmpty) {
      throw ArgumentError.value(
          command, 'command', 'command must be non-empty');
    }
    if (this.requestId.isEmpty) {
      throw ArgumentError.value(
          requestId, 'requestId', 'request_id must be non-empty');
    }
    if (capabilityToken != null && capabilityToken!.trim().isEmpty) {
      throw ArgumentError.value(
        capabilityToken,
        'capabilityToken',
        'capability_token must be non-empty when provided',
      );
    }
    _assertJsonSafe(this.args, 'args');
  }

  final String command;
  final String requestId;
  final Map<String, Object?> args;
  final String? capabilityToken;

  Map<String, Object?> toPayload() {
    final Map<String, Object?> payload = <String, Object?>{
      'command': command,
      'request_id': requestId,
      'args': Map<String, Object?>.from(args),
    };
    final String? token = capabilityToken;
    if (token != null) {
      payload['capability_token'] = token;
    }
    return payload;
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

  static String _newRequestId() {
    final int nowMicros = DateTime.now().microsecondsSinceEpoch;
    final int nonce = Random().nextInt(1 << 31);
    return '${nowMicros.toRadixString(36)}-${nonce.toRadixString(36)}';
  }
}

class DaemonEvent {
  DaemonEvent({
    required this.requestId,
    required this.status,
    Map<String, Object?> data = const <String, Object?>{},
  }) : data =
            Map<String, Object?>.unmodifiable(Map<String, Object?>.from(data));

  final String requestId;
  final String status;
  final Map<String, Object?> data;

  bool get isOk => status == 'ok';
}

abstract interface class CitadelDaemonApi {
  Future<DaemonEvent> execute(DaemonCommand command);
}

abstract interface class ClosableCitadelDaemonApi {
  Future<void> close();
}

class InMemoryCitadelDaemonApi implements CitadelDaemonApi {
  InMemoryCitadelDaemonApi({
    this.vaultUnlocked = true,
    this.lineHealth = 'online',
    this.suspendedByOs = false,
    this.resyncPending = false,
  }) {
    _seedFixtures();
  }

  bool vaultUnlocked;
  String lineHealth;
  bool suspendedByOs;
  bool resyncPending;
  int _deviceCounter = 0;
  int _ticketCounter = 0;
  int _pakeCounter = 0;
  int _syncSequenceCounter = 0;
  final List<DaemonCommand> commandLog = <DaemonCommand>[];
  final List<Map<String, Object?>> _lineHealthHistory =
      <Map<String, Object?>>[];
  final Map<String, List<Map<String, Object?>>> _syncThreadEvents =
      <String, List<Map<String, Object?>>>{};
  final Map<String, int> _syncCheckpoints = <String, int>{};
  final Map<String, String> _deviceTrust = <String, String>{};
  final Map<String, String> _deviceCertificates = <String, String>{};
  final Set<String> _revokedCertificates = <String>{};
  final Map<String, Map<String, Object?>> _pairTickets =
      <String, Map<String, Object?>>{};
  final Map<String, Map<String, Object?>> _pakeSessions =
      <String, Map<String, Object?>>{};
  bool _audioMuted = false;
  double _audioGain = 1.05;
  double _audioGatingSensitivity = 0.55;
  String _audioProfileId = 'office';
  final Map<String, String> _audioHotkeys = <String, String>{
    'push_to_talk': 'CTRL+SHIFT+M',
  };
  final String _activeInputDevice = 'id:input-default';
  final String _activeOutputDevice = 'id:output-default';
  final Map<String, List<Map<String, Object?>>> _notesByContact =
      <String, List<Map<String, Object?>>>{};
  final Map<String, Map<String, Object?>> _contactsById =
      <String, Map<String, Object?>>{};
  final Map<String, List<Map<String, Object?>>> _messagesByThread =
      <String, List<Map<String, Object?>>>{};

  @override
  Future<DaemonEvent> execute(DaemonCommand command) async {
    commandLog.add(command);
    switch (command.command) {
      case 'daemon.status':
        return DaemonEvent(
          requestId: command.requestId,
          status: 'ok',
          data: <String, Object?>{
            'vault_unlocked': vaultUnlocked,
            'line_health': lineHealth,
            'line_health_ux': _lineHealthUxState(),
            'suspended_by_os': suspendedByOs,
            'resync_pending': resyncPending,
            'line_health_history':
                List<Map<String, Object?>>.from(_lineHealthHistory),
            'sync': _syncSnapshot(),
            'audio': <String, Object?>{
              'active_profile_id': _audioProfileId,
              'muted': _audioMuted,
              'gain': _audioGain,
              'gating_sensitivity': _audioGatingSensitivity,
              'hotkeys': Map<String, String>.from(_audioHotkeys),
              'active_input_device': _activeInputDevice,
              'active_output_device': _activeOutputDevice,
            },
            'notes': <String, Object?>{
              'note_count': _notesByContact.values.fold<int>(0,
                  (int total, List<Map<String, Object?>> notes) {
                return total + notes.length;
              }),
              'contact_count': _notesByContact.length,
              'sync_enabled_contacts': 0,
            },
            'devices': _deviceTrust.entries
                .map(
                  (MapEntry<String, String> entry) => <String, Object?>{
                    'device_id': entry.key,
                    'device_alias': _deviceAlias(entry.key),
                    'platform': _devicePlatform(entry.key),
                    'paired_at_unix': _devicePairedAt(entry.key),
                    'trust_state': entry.value,
                  },
                )
                .toList(growable: false),
          },
        );
      case 'citadel.sync_state':
        final String nextState =
            (command.args['line_health'] as String? ?? '').trim().toLowerCase();
        if (!<String>{
          'online',
          'degraded',
          'offline',
          'suspended_by_os',
          'resync_pending',
        }.contains(nextState)) {
          return DaemonEvent(
            requestId: command.requestId,
            status: 'error',
            data: const <String, Object?>{'reason': 'invalid_line_health'},
          );
        }
        if (nextState == 'suspended_by_os') {
          lineHealth = 'degraded';
          suspendedByOs = true;
          resyncPending = true;
        } else if (nextState == 'resync_pending') {
          lineHealth = 'degraded';
          suspendedByOs = false;
          resyncPending = true;
        } else {
          lineHealth = nextState;
          suspendedByOs = false;
          final bool tunnelHealthy =
              (command.args['tunnel_healthy'] as bool?) ?? false;
          resyncPending = lineHealth != 'online' && !tunnelHealthy;
        }
        _recordLineHealth(source: 'citadel_sync_state');
        return DaemonEvent(
          requestId: command.requestId,
          status: 'ok',
          data: <String, Object?>{
            'line_health': lineHealth,
            'line_health_ux': _lineHealthUxState(),
            'suspended_by_os': suspendedByOs,
            'resync_pending': resyncPending,
            'tunnel_healthy':
                (command.args['tunnel_healthy'] as bool?) ?? false,
          },
        );
      case 'line_health.snapshot':
        return DaemonEvent(
          requestId: command.requestId,
          status: 'ok',
          data: <String, Object?>{
            'line_health': lineHealth,
            'line_health_ux': _lineHealthUxState(),
            'suspended_by_os': suspendedByOs,
            'resync_pending': resyncPending,
            'events': List<Map<String, Object?>>.from(_lineHealthHistory),
          },
        );
      case 'sync.enqueue_event':
        final String threadId =
            (command.args['thread_id'] as String? ?? '').trim();
        final String eventId =
            (command.args['event_id'] as String? ?? '').trim();
        if (threadId.isEmpty || eventId.isEmpty) {
          return DaemonEvent(
            requestId: command.requestId,
            status: 'error',
            data: const <String, Object?>{'reason': 'invalid_sync_args'},
          );
        }
        final Map<String, Object?> payload =
            (command.args['payload'] as Map<String, Object?>?) ??
                <String, Object?>{};
        final List<Map<String, Object?>> thread = _syncThreadEvents.putIfAbsent(
            threadId, () => <Map<String, Object?>>[]);
        final int existingIndex = thread.indexWhere(
          (Map<String, Object?> item) => item['event_id'] == eventId,
        );
        Map<String, Object?> event;
        if (existingIndex >= 0) {
          event = thread[existingIndex];
        } else {
          _syncSequenceCounter += 1;
          event = <String, Object?>{
            'thread_id': threadId,
            'sequence_id': _syncSequenceCounter,
            'event_id': eventId,
            'payload': payload,
            'created_at_unix': DateTime.now().millisecondsSinceEpoch ~/ 1000,
          };
          thread.add(event);
        }
        resyncPending = true;
        _recordLineHealth(source: 'sync_enqueue_event');
        return DaemonEvent(
          requestId: command.requestId,
          status: 'ok',
          data: <String, Object?>{
            'sync_event': Map<String, Object?>.from(event),
            'resync_pending': resyncPending,
          },
        );
      case 'sync.pull_events':
        final String threadId =
            (command.args['thread_id'] as String? ?? '').trim();
        final int fromSequenceId =
            (command.args['from_sequence_id'] as int?) ?? 1;
        final int maxEvents = (command.args['max_events'] as int?) ?? 128;
        if (threadId.isEmpty || fromSequenceId <= 0 || maxEvents <= 0) {
          return DaemonEvent(
            requestId: command.requestId,
            status: 'error',
            data: const <String, Object?>{'reason': 'invalid_sync_pull_args'},
          );
        }
        final List<Map<String, Object?>> thread =
            _syncThreadEvents[threadId] ?? <Map<String, Object?>>[];
        final List<Map<String, Object?>> candidates = thread
            .where(
              (Map<String, Object?> event) =>
                  ((event['sequence_id'] as int?) ?? 0) >= fromSequenceId,
            )
            .toList(growable: false);
        final List<Map<String, Object?>> selected =
            candidates.take(maxEvents).toList(growable: false);
        return DaemonEvent(
          requestId: command.requestId,
          status: 'ok',
          data: <String, Object?>{
            'thread_id': threadId,
            'sync_events': selected
                .map((Map<String, Object?> event) =>
                    Map<String, Object?>.from(event))
                .toList(growable: false),
            'has_more': candidates.length > selected.length,
            'latest_sequence_id': thread.isEmpty
                ? 0
                : ((thread.last['sequence_id'] as int?) ?? 0),
            'state_hash': _threadStateHash(threadId),
          },
        );
      case 'sync.ack_checkpoint':
        final String threadId =
            (command.args['thread_id'] as String? ?? '').trim();
        final String deviceId =
            (command.args['device_id'] as String? ?? '').trim();
        final int sequenceId = (command.args['sequence_id'] as int?) ?? -1;
        if (threadId.isEmpty || deviceId.isEmpty || sequenceId < 0) {
          return DaemonEvent(
            requestId: command.requestId,
            status: 'error',
            data: const <String, Object?>{'reason': 'invalid_sync_ack_args'},
          );
        }
        final List<Map<String, Object?>> thread =
            _syncThreadEvents[threadId] ?? <Map<String, Object?>>[];
        final int latest =
            thread.isEmpty ? 0 : ((thread.last['sequence_id'] as int?) ?? 0);
        if (sequenceId > latest) {
          return DaemonEvent(
            requestId: command.requestId,
            status: 'error',
            data: const <String, Object?>{'reason': 'invalid_sync_checkpoint'},
          );
        }
        _syncCheckpoints['$deviceId::$threadId'] = sequenceId;
        resyncPending = sequenceId < latest;
        _recordLineHealth(source: 'sync_ack_checkpoint');
        return DaemonEvent(
          requestId: command.requestId,
          status: 'ok',
          data: <String, Object?>{
            'checkpoint': <String, Object?>{
              'device_id': deviceId,
              'thread_id': threadId,
              'sequence_id': sequenceId,
              'updated_at_unix': DateTime.now().millisecondsSinceEpoch ~/ 1000,
            },
            'latest_sequence_id': latest,
            'resync_pending': resyncPending,
          },
        );
      case 'sync.status':
        return DaemonEvent(
          requestId: command.requestId,
          status: 'ok',
          data: <String, Object?>{'sync': _syncSnapshot()},
        );
      case 'sync.state_hash':
        final String threadId =
            (command.args['thread_id'] as String? ?? '').trim();
        return DaemonEvent(
          requestId: command.requestId,
          status: 'ok',
          data: <String, Object?>{
            'thread_id': threadId,
            'state_hash': _threadStateHash(threadId),
            'latest_sequence_id': (_syncThreadEvents[threadId]?.isNotEmpty ??
                    false)
                ? ((_syncThreadEvents[threadId]!.last['sequence_id'] as int?) ??
                    0)
                : 0,
          },
        );
      case 'pairing.start':
        if (!vaultUnlocked) {
          return DaemonEvent(
            requestId: command.requestId,
            status: 'error',
            data: const <String, Object?>{'reason': 'vault_locked'},
          );
        }
        _deviceCounter += 1;
        final String deviceId = 'device-$_deviceCounter';
        _deviceTrust[deviceId] = 'pending';
        return DaemonEvent(
          requestId: command.requestId,
          status: 'ok',
          data: <String, Object?>{
            'device': <String, Object?>{
              'device_id': deviceId,
              'trust_state': 'pending',
            },
          },
        );
      case 'pairing.ticket.issue':
        if (!vaultUnlocked) {
          return DaemonEvent(
            requestId: command.requestId,
            status: 'error',
            data: const <String, Object?>{'reason': 'vault_locked'},
          );
        }
        final String label =
            (command.args['device_label'] as String? ?? '').trim();
        final String relayHint =
            (command.args['relay_hint'] as String? ?? '').trim();
        if (label.isEmpty || relayHint.isEmpty) {
          return DaemonEvent(
            requestId: command.requestId,
            status: 'error',
            data: const <String, Object?>{'reason': 'invalid_issue_args'},
          );
        }
        _ticketCounter += 1;
        final int nowUnix = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        final int ttlSeconds = (command.args['ttl_seconds'] as int?) ?? 180;
        final Map<String, Object?> ticket = <String, Object?>{
          'ticket_id': 'ticket-$_ticketCounter',
          'ticket_code': 'VSP-$_ticketCounter',
          'pake_context': 'ctx-$_ticketCounter',
          'fingerprint': 'trusted-fingerprint',
          'relay_hint': relayHint,
          'expires_at_unix': nowUnix + ttlSeconds,
          'consumed': false,
        };
        _pairTickets[ticket['ticket_code'] as String] = ticket;
        return DaemonEvent(
          requestId: command.requestId,
          status: 'ok',
          data: <String, Object?>{
            'pairing_ticket': <String, Object?>{
              'ticket_id': ticket['ticket_id'],
              'ticket_code': ticket['ticket_code'],
              'pake_context': ticket['pake_context'],
              'fingerprint': ticket['fingerprint'],
              'relay_hint': ticket['relay_hint'],
              'expires_at_unix': ticket['expires_at_unix'],
            },
            'pairing_ticket_audit': Map<String, Object?>.from(ticket),
          },
        );
      case 'pairing.ticket.consume':
        final String ticketCode =
            (command.args['ticket_code'] as String? ?? '').trim();
        final String deviceId =
            (command.args['device_id'] as String? ?? '').trim();
        final String fingerprint =
            (command.args['fingerprint'] as String? ?? '').trim();
        final Map<String, Object?>? ticket = _pairTickets[ticketCode];
        if (ticket == null) {
          return DaemonEvent(
            requestId: command.requestId,
            status: 'error',
            data: const <String, Object?>{'reason': 'ticket_not_found'},
          );
        }
        if (ticket['consumed'] == true) {
          return DaemonEvent(
            requestId: command.requestId,
            status: 'error',
            data: const <String, Object?>{'reason': 'ticket_consumed'},
          );
        }
        if (ticket['fingerprint'] != fingerprint || deviceId.isEmpty) {
          return DaemonEvent(
            requestId: command.requestId,
            status: 'error',
            data: const <String, Object?>{'reason': 'fingerprint_mismatch'},
          );
        }
        ticket['consumed'] = true;
        ticket['consumed_by_device_id'] = deviceId;
        return DaemonEvent(
          requestId: command.requestId,
          status: 'ok',
          data: <String, Object?>{
            'pairing_status': 'accepted',
            'pairing_ticket_audit': Map<String, Object?>.from(ticket),
          },
        );
      case 'pairing.pake.begin':
        final String ticketCode =
            (command.args['ticket_code'] as String? ?? '').trim();
        final String deviceId =
            (command.args['device_id'] as String? ?? '').trim();
        final String deviceLabel =
            (command.args['device_label'] as String? ?? '').trim();
        final String fingerprint =
            (command.args['fingerprint'] as String? ?? '').trim();
        final String devicePublicKey =
            (command.args['device_public_key'] as String? ?? '').trim();
        final String clientNonce =
            (command.args['client_nonce'] as String? ?? '').trim();
        final Map<String, Object?>? ticket = _pairTickets[ticketCode];
        if (ticket == null) {
          return DaemonEvent(
            requestId: command.requestId,
            status: 'error',
            data: const <String, Object?>{'reason': 'ticket_not_found'},
          );
        }
        if (ticket['consumed'] == true) {
          return DaemonEvent(
            requestId: command.requestId,
            status: 'error',
            data: const <String, Object?>{'reason': 'ticket_consumed'},
          );
        }
        if (deviceId.isEmpty ||
            deviceLabel.isEmpty ||
            fingerprint.isEmpty ||
            devicePublicKey.isEmpty ||
            clientNonce.isEmpty) {
          return DaemonEvent(
            requestId: command.requestId,
            status: 'error',
            data: const <String, Object?>{'reason': 'invalid_pake_begin_args'},
          );
        }
        _pakeCounter += 1;
        final Map<String, Object?> session = <String, Object?>{
          'pake_session_id': 'pake-$_pakeCounter',
          'ticket_code': ticketCode,
          'ticket_id': ticket['ticket_id'],
          'pake_context': ticket['pake_context'],
          'device_id': deviceId,
          'device_label': deviceLabel,
          'fingerprint': fingerprint,
          'device_public_key': devicePublicKey,
          'client_nonce': clientNonce,
          'server_nonce': 'server-nonce-$_pakeCounter',
          'issuer_node_id': 'ui-node',
        };
        _pakeSessions[session['pake_session_id'] as String] = session;
        return DaemonEvent(
          requestId: command.requestId,
          status: 'ok',
          data: <String, Object?>{
            'pake_challenge': <String, Object?>{
              'pake_session_id': session['pake_session_id'],
              'server_nonce': session['server_nonce'],
              'expires_at_unix':
                  DateTime.now().millisecondsSinceEpoch ~/ 1000 + 90,
              'transcript_commitment': 'mock-commitment',
            },
            'ticket_id': session['ticket_id'],
            'ticket_code': session['ticket_code'],
            'pake_context': session['pake_context'],
            'issuer_node_id': session['issuer_node_id'],
          },
        );
      case 'pairing.pake.finish':
        final String sessionId =
            (command.args['pake_session_id'] as String? ?? '').trim();
        final String clientProof =
            (command.args['client_proof'] as String? ?? '').trim();
        final Map<String, Object?>? session = _pakeSessions.remove(sessionId);
        if (session == null) {
          return DaemonEvent(
            requestId: command.requestId,
            status: 'error',
            data: const <String, Object?>{'reason': 'pake_session_not_found'},
          );
        }
        if (clientProof.isEmpty) {
          return DaemonEvent(
            requestId: command.requestId,
            status: 'error',
            data: const <String, Object?>{'reason': 'pake_proof_invalid'},
          );
        }
        final String ticketCode = session['ticket_code'] as String;
        final Map<String, Object?>? ticket = _pairTickets[ticketCode];
        if (ticket == null || ticket['consumed'] == true) {
          return DaemonEvent(
            requestId: command.requestId,
            status: 'error',
            data: const <String, Object?>{'reason': 'ticket_consumed'},
          );
        }
        ticket['consumed'] = true;
        ticket['consumed_by_device_id'] = session['device_id'];
        final String deviceId = session['device_id'] as String;
        final String certificateSerial = 'CERT-${deviceId.hashCode.abs()}';
        _deviceCertificates[deviceId] = certificateSerial;
        _deviceTrust[deviceId] = 'approved';
        return DaemonEvent(
          requestId: command.requestId,
          status: 'ok',
          data: <String, Object?>{
            'pairing_status': 'accepted',
            'device_certificate': <String, Object?>{
              'certificate_serial': certificateSerial,
              'device_id': deviceId,
              'device_label': session['device_label'],
              'fingerprint': session['fingerprint'],
            },
            'allowlist_entry': <String, Object?>{
              'device_id': deviceId,
              'trust_state': 'approved',
              'certificate_serial': certificateSerial,
              'fingerprint': session['fingerprint'],
              'device_label': session['device_label'],
            },
            'trust_audit': <String, Object?>{
              'event': 'pairing_committed',
              'device_id': deviceId,
              'certificate_serial': certificateSerial,
            },
          },
        );
      case 'pairing.auth.check':
        final String deviceId =
            (command.args['device_id'] as String? ?? '').trim();
        final String certificateSerial =
            (command.args['certificate_serial'] as String? ?? '').trim();
        final bool isRevoked = _revokedCertificates.contains(certificateSerial);
        final bool isApproved = _deviceTrust[deviceId] == 'approved';
        final bool matchesCert =
            _deviceCertificates[deviceId] == certificateSerial;
        final bool authorized = isApproved && matchesCert && !isRevoked;
        return DaemonEvent(
          requestId: command.requestId,
          status: 'ok',
          data: <String, Object?>{
            'authorized': authorized,
            'certificate_status': isRevoked
                ? 'certificate_revoked'
                : matchesCert
                    ? 'ok'
                    : 'certificate_mismatch',
            'allowlist_status': isApproved ? 'ok' : 'device_not_allowlisted',
            'reason': authorized ? 'ok' : 'unauthorized',
          },
        );
      case 'pairing.allowlist.status':
        return DaemonEvent(
          requestId: command.requestId,
          status: 'ok',
          data: <String, Object?>{
            'allowlist': <String, Object?>{
              'total_devices': _deviceTrust.length,
              'approved_devices': _deviceTrust.values
                  .where((String state) => state == 'approved')
                  .length,
              'revoked_devices': _deviceTrust.values
                  .where((String state) => state == 'revoked')
                  .length,
              'quarantined_devices': _deviceTrust.values
                  .where((String state) => state == 'quarantined')
                  .length,
              'entries': _deviceTrust.entries
                  .map(
                    (MapEntry<String, String> entry) => <String, Object?>{
                      'device_id': entry.key,
                      'trust_state': entry.value,
                      'certificate_serial':
                          _deviceCertificates[entry.key] ?? '',
                    },
                  )
                  .toList(growable: false),
            },
            'certificates': <String, Object?>{
              'total_certificates': _deviceCertificates.length,
              'revoked_certificates': _revokedCertificates.length,
              'active_certificates':
                  _deviceCertificates.length - _revokedCertificates.length,
            },
            'trust_audit': <Object?>[],
          },
        );
      case 'pairing.revoke_device':
        final String deviceId =
            (command.args['device_id'] as String? ?? '').trim();
        final String reason =
            (command.args['reason'] as String? ?? 'manual_revoke').trim();
        if (!_deviceTrust.containsKey(deviceId)) {
          return DaemonEvent(
            requestId: command.requestId,
            status: 'error',
            data: const <String, Object?>{'reason': 'unknown_device'},
          );
        }
        _deviceTrust[deviceId] = 'revoked';
        final String certificateSerial = _deviceCertificates[deviceId] ?? '';
        if (certificateSerial.isNotEmpty) {
          _revokedCertificates.add(certificateSerial);
        }
        return DaemonEvent(
          requestId: command.requestId,
          status: 'ok',
          data: <String, Object?>{
            'revocation': <String, Object?>{
              'device_id': deviceId,
              'reason': reason,
              'revoked_certificate_serials': <String>[
                if (certificateSerial.isNotEmpty) certificateSerial,
              ],
              'torn_down_sessions': <String>[],
            },
          },
        );
      case 'trust.approve':
      case 'trust.revoke':
      case 'trust.quarantine':
        final String? deviceId = command.args['device_id'] as String?;
        if (deviceId == null || deviceId.trim().isEmpty) {
          return DaemonEvent(
            requestId: command.requestId,
            status: 'error',
            data: const <String, Object?>{'reason': 'missing_device_id'},
          );
        }
        if (!_deviceTrust.containsKey(deviceId)) {
          return DaemonEvent(
            requestId: command.requestId,
            status: 'error',
            data: const <String, Object?>{'reason': 'unknown_device'},
          );
        }
        final String trustState = switch (command.command) {
          'trust.approve' => 'approved',
          'trust.revoke' => 'revoked',
          _ => 'quarantined',
        };
        _deviceTrust[deviceId] = trustState;
        return DaemonEvent(
          requestId: command.requestId,
          status: 'ok',
          data: <String, Object?>{
            'device': <String, Object?>{
              'device_id': deviceId,
              'trust_state': trustState,
            },
          },
        );
      case 'audio.state':
        return DaemonEvent(
          requestId: command.requestId,
          status: 'ok',
          data: <String, Object?>{
            'audio': _audioSnapshot(),
          },
        );
      case 'audio.profile.apply':
        final String profileId =
            (command.args['profile_id'] as String? ?? '').trim().toLowerCase();
        if (!<String>{'streaming', 'office', 'headset'}.contains(profileId)) {
          return DaemonEvent(
            requestId: command.requestId,
            status: 'error',
            data: const <String, Object?>{'reason': 'unknown_audio_profile'},
          );
        }
        _audioProfileId = profileId;
        switch (profileId) {
          case 'streaming':
            _audioGain = 1.35;
            _audioGatingSensitivity = 0.42;
          case 'office':
            _audioGain = 1.05;
            _audioGatingSensitivity = 0.55;
          default:
            _audioGain = 1.15;
            _audioGatingSensitivity = 0.34;
        }
        return DaemonEvent(
          requestId: command.requestId,
          status: 'ok',
          data: <String, Object?>{
            'audio': _audioSnapshot(),
            'audio_event': <String, Object?>{
              'profile_id': _audioProfileId,
            },
          },
        );
      case 'audio.mute.set':
        final bool? muted = command.args['muted'] as bool?;
        if (muted == null) {
          return DaemonEvent(
            requestId: command.requestId,
            status: 'error',
            data: const <String, Object?>{'reason': 'invalid_audio_mute'},
          );
        }
        _audioMuted = muted;
        return DaemonEvent(
          requestId: command.requestId,
          status: 'ok',
          data: <String, Object?>{
            'audio': _audioSnapshot(),
            'audio_event': <String, Object?>{'muted': muted},
          },
        );
      case 'audio.gain.set':
        final num? gain = command.args['gain'] as num?;
        if (gain == null || gain < 0 || gain > 4) {
          return DaemonEvent(
            requestId: command.requestId,
            status: 'error',
            data: const <String, Object?>{'reason': 'invalid_audio_gain'},
          );
        }
        _audioGain = gain.toDouble();
        return DaemonEvent(
          requestId: command.requestId,
          status: 'ok',
          data: <String, Object?>{
            'audio': _audioSnapshot(),
            'audio_event': <String, Object?>{'gain': _audioGain},
          },
        );
      case 'audio.gating.set':
        final num? sensitivity = command.args['sensitivity'] as num?;
        if (sensitivity == null || sensitivity < 0 || sensitivity > 1) {
          return DaemonEvent(
            requestId: command.requestId,
            status: 'error',
            data: const <String, Object?>{'reason': 'invalid_audio_gating'},
          );
        }
        _audioGatingSensitivity = sensitivity.toDouble();
        return DaemonEvent(
          requestId: command.requestId,
          status: 'ok',
          data: <String, Object?>{
            'audio': _audioSnapshot(),
            'audio_event': <String, Object?>{
              'gating_sensitivity': _audioGatingSensitivity,
            },
          },
        );
      case 'audio.hotkey.bind':
        final String action =
            (command.args['action'] as String? ?? '').trim().toLowerCase();
        final String chord =
            (command.args['key_chord'] as String? ?? '').trim().toUpperCase();
        if (!<String>{'push_to_talk', 'toggle_mute'}.contains(action) ||
            chord.isEmpty) {
          return DaemonEvent(
            requestId: command.requestId,
            status: 'error',
            data: const <String, Object?>{'reason': 'invalid_audio_hotkey'},
          );
        }
        _audioHotkeys[action] = chord;
        return DaemonEvent(
          requestId: command.requestId,
          status: 'ok',
          data: <String, Object?>{
            'audio': _audioSnapshot(),
            'audio_event': <String, Object?>{
              'hotkeys': Map<String, String>.from(_audioHotkeys),
            },
          },
        );
      case 'contacts.list':
        return DaemonEvent(
          requestId: command.requestId,
          status: 'ok',
          data: <String, Object?>{
            'contacts': _contactsById.values
                .map((Map<String, Object?> item) =>
                    Map<String, Object?>.from(item))
                .toList(growable: false),
          },
        );
      case 'contacts.upsert':
        final String contactId =
            (command.args['contact_id'] as String? ?? '').trim();
        final String displayName =
            (command.args['display_name'] as String? ?? '').trim();
        if (contactId.isEmpty || displayName.isEmpty) {
          return DaemonEvent(
            requestId: command.requestId,
            status: 'error',
            data: const <String, Object?>{'reason': 'invalid_contact_upsert'},
          );
        }
        final int nowUnix = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        final Map<String, Object?> next = <String, Object?>{
          'contact_id': contactId,
          'display_name': displayName,
          'note_preview':
              (command.args['note_preview'] as String? ?? '').trim(),
          'avatar_asset':
              (command.args['avatar_asset'] as String? ?? '').trim(),
          'online': command.args['online'] == true,
          'updated_at_unix': nowUnix,
        };
        _contactsById[contactId] = next;
        return DaemonEvent(
          requestId: command.requestId,
          status: 'ok',
          data: <String, Object?>{
            'contact': Map<String, Object?>.from(next),
            'contacts': _contactsById.values
                .map((Map<String, Object?> item) =>
                    Map<String, Object?>.from(item))
                .toList(growable: false),
          },
        );
      case 'chat.list_threads':
        return DaemonEvent(
          requestId: command.requestId,
          status: 'ok',
          data: <String, Object?>{
            'threads': _threadSummaries(),
          },
        );
      case 'chat.load_thread':
        final String conversationId =
            (command.args['conversation_id'] as String? ?? '').trim();
        if (conversationId.isEmpty) {
          return DaemonEvent(
            requestId: command.requestId,
            status: 'error',
            data: const <String, Object?>{'reason': 'invalid_conversation_id'},
          );
        }
        return DaemonEvent(
          requestId: command.requestId,
          status: 'ok',
          data: <String, Object?>{
            'thread_id': conversationId,
            'messages':
                (_messagesByThread[conversationId] ?? <Map<String, Object?>>[])
                    .map((Map<String, Object?> item) =>
                        Map<String, Object?>.from(item))
                    .toList(growable: false),
          },
        );
      case 'pairing.devices':
        return DaemonEvent(
          requestId: command.requestId,
          status: 'ok',
          data: <String, Object?>{
            'paired_devices': _deviceTrust.entries
                .map((MapEntry<String, String> entry) => <String, Object?>{
                      'device_id': entry.key,
                      'device_alias': _deviceAlias(entry.key),
                      'platform': _devicePlatform(entry.key),
                      'trust_state': entry.value,
                      'paired_at_unix': _devicePairedAt(entry.key),
                    })
                .toList(growable: false),
          },
        );
      case 'notes.upsert':
        final String contactId =
            (command.args['contact_id'] as String? ?? '').trim();
        final String noteId = (command.args['note_id'] as String? ?? '').trim();
        final String bodyCiphertext =
            (command.args['body_ciphertext'] as String? ?? '').trim();
        if (contactId.isEmpty || noteId.isEmpty || bodyCiphertext.isEmpty) {
          return DaemonEvent(
            requestId: command.requestId,
            status: 'error',
            data: const <String, Object?>{'reason': 'invalid_note_upsert'},
          );
        }
        final int nowUnix = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        final List<Map<String, Object?>> notes = _notesByContact.putIfAbsent(
            contactId, () => <Map<String, Object?>>[]);
        final int idx = notes.indexWhere(
          (Map<String, Object?> item) => item['note_id'] == noteId,
        );
        final Map<String, Object?> note = <String, Object?>{
          'note_id': noteId,
          'contact_id': contactId,
          'body_ciphertext': bodyCiphertext,
          'created_at_unix': idx >= 0 ? notes[idx]['created_at_unix'] : nowUnix,
          'updated_at_unix': nowUnix,
        };
        if (idx >= 0) {
          notes[idx] = note;
        } else {
          notes.add(note);
        }
        return DaemonEvent(
          requestId: command.requestId,
          status: 'ok',
          data: <String, Object?>{'note': note},
        );
      case 'notes.list':
        final String contactId =
            (command.args['contact_id'] as String? ?? '').trim();
        if (contactId.isEmpty) {
          return DaemonEvent(
            requestId: command.requestId,
            status: 'error',
            data: const <String, Object?>{'reason': 'invalid_note_contact'},
          );
        }
        final List<Map<String, Object?>> notes =
            _notesByContact[contactId] ?? <Map<String, Object?>>[];
        return DaemonEvent(
          requestId: command.requestId,
          status: 'ok',
          data: <String, Object?>{
            'notes': notes.map((Map<String, Object?> item) {
              return Map<String, Object?>.from(item);
            }).toList(growable: false),
          },
        );
      case 'notes.sync_policy':
        final String contactId =
            (command.args['contact_id'] as String? ?? '').trim();
        final bool enabled = (command.args['enabled'] as bool?) ?? false;
        if (contactId.isEmpty) {
          return DaemonEvent(
            requestId: command.requestId,
            status: 'error',
            data: const <String, Object?>{'reason': 'invalid_note_contact'},
          );
        }
        return DaemonEvent(
          requestId: command.requestId,
          status: 'ok',
          data: <String, Object?>{
            'sync_enabled': enabled,
            'contact_id': contactId,
          },
        );
      default:
        return DaemonEvent(
          requestId: command.requestId,
          status: 'error',
          data: <String, Object?>{'reason': 'unsupported_command'},
        );
    }
  }

  void _seedFixtures() {
    final int nowUnix = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    _contactsById.putIfAbsent('contact-alex', () {
      return <String, Object?>{
        'contact_id': 'contact-alex',
        'display_name': 'Alex Carter',
        'note_preview': 'Prefers voice after 6pm',
        'avatar_asset': '',
        'online': true,
        'updated_at_unix': nowUnix,
      };
    });
    _contactsById.putIfAbsent('contact-riley', () {
      return <String, Object?>{
        'contact_id': 'contact-riley',
        'display_name': 'Riley Kim',
        'note_preview': 'Emergency coordination contact',
        'avatar_asset': '',
        'online': false,
        'updated_at_unix': nowUnix,
      };
    });
    _messagesByThread.putIfAbsent(
      'conversation-contact-alex',
      () => <Map<String, Object?>>[
        <String, Object?>{
          'message_id': 'msg-seed-1',
          'conversation_id': 'conversation-contact-alex',
          'sender_id': 'contact-alex',
          'preview_text': 'Ping me when you are online.',
          'created_at_unix': nowUnix - 60,
          'outgoing': false,
        },
      ],
    );
    _messagesByThread.putIfAbsent(
      'conversation-contact-riley',
      () => <Map<String, Object?>>[
        <String, Object?>{
          'message_id': 'msg-seed-2',
          'conversation_id': 'conversation-contact-riley',
          'sender_id': 'self',
          'preview_text': 'Status check complete.',
          'created_at_unix': nowUnix - 120,
          'outgoing': true,
        },
      ],
    );
  }

  List<Map<String, Object?>> _threadSummaries() {
    final int nowUnix = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final List<Map<String, Object?>> items = <Map<String, Object?>>[];
    final List<String> threadIds = _messagesByThread.keys.toList()..sort();
    for (final String threadId in threadIds) {
      final List<Map<String, Object?>> messages =
          _messagesByThread[threadId] ?? <Map<String, Object?>>[];
      final Map<String, Object?>? latest =
          messages.isEmpty ? null : messages.last;
      final String contactId = _contactIdFromThreadId(threadId);
      items.add(<String, Object?>{
        'conversation_id': threadId,
        'contact_id': contactId,
        'last_preview': (latest?['preview_text'] as String?) ?? '',
        'last_message_at_unix': (latest?['created_at_unix'] as int?) ?? nowUnix,
        'unread_count': 0,
      });
    }
    return items;
  }

  String _contactIdFromThreadId(String threadId) {
    const String prefix = 'conversation-';
    if (threadId.startsWith(prefix) && threadId.length > prefix.length) {
      return threadId.substring(prefix.length);
    }
    return 'contact-alex';
  }

  String _deviceAlias(String deviceId) {
    final String trimmed = deviceId.trim();
    if (trimmed.isEmpty) {
      return 'Scout Device';
    }
    final List<String> segments = trimmed.split('-');
    final List<String> readable = segments
        .where((String segment) => segment.trim().isNotEmpty)
        .map((String segment) =>
            '${segment[0].toUpperCase()}${segment.substring(1)}')
        .toList(growable: false);
    if (readable.isEmpty) {
      return 'Scout Device';
    }
    return readable.join(' ');
  }

  String _devicePlatform(String deviceId) {
    if (deviceId.contains('desktop') || deviceId.contains('laptop')) {
      return 'Windows';
    }
    return 'Android';
  }

  int _devicePairedAt(String deviceId) {
    final String? certificate = _deviceCertificates[deviceId];
    if (certificate == null) {
      return DateTime.now().millisecondsSinceEpoch ~/ 1000;
    }
    return DateTime.now().millisecondsSinceEpoch ~/ 1000;
  }

  String _lineHealthUxState() {
    if (suspendedByOs) {
      return 'suspended_by_os';
    }
    if (resyncPending) {
      return 'resync_pending';
    }
    return lineHealth;
  }

  Map<String, Object?> _audioSnapshot() {
    return <String, Object?>{
      'active_profile_id': _audioProfileId,
      'muted': _audioMuted,
      'gain': _audioGain,
      'gating_sensitivity': _audioGatingSensitivity,
      'hotkeys': Map<String, String>.from(_audioHotkeys),
      'active_input_device': _activeInputDevice,
      'active_output_device': _activeOutputDevice,
    };
  }

  void _recordLineHealth({required String source}) {
    _lineHealthHistory.add(
      <String, Object?>{
        'state': lineHealth,
        'state_ux': _lineHealthUxState(),
        'suspended_by_os': suspendedByOs,
        'resync_pending': resyncPending,
        'source': source,
        'timestamp_unix_ms': DateTime.now().millisecondsSinceEpoch,
      },
    );
    if (_lineHealthHistory.length > 512) {
      _lineHealthHistory.removeRange(0, _lineHealthHistory.length - 512);
    }
  }

  Map<String, Object?> _syncSnapshot() {
    final List<Map<String, Object?>> threads = <Map<String, Object?>>[];
    final List<String> threadIds = _syncThreadEvents.keys.toList()..sort();
    for (final String threadId in threadIds) {
      final List<Map<String, Object?>> events =
          _syncThreadEvents[threadId] ?? <Map<String, Object?>>[];
      threads.add(
        <String, Object?>{
          'thread_id': threadId,
          'event_count': events.length,
          'latest_sequence_id':
              events.isEmpty ? 0 : ((events.last['sequence_id'] as int?) ?? 0),
          'state_hash': _threadStateHash(threadId),
        },
      );
    }
    final List<Map<String, Object?>> checkpoints =
        _syncCheckpoints.entries.map((MapEntry<String, int> entry) {
      final List<String> parts = entry.key.split('::');
      return <String, Object?>{
        'device_id': parts.isEmpty ? '' : parts.first,
        'thread_id': parts.length > 1 ? parts.last : '',
        'sequence_id': entry.value,
      };
    }).toList(growable: false);
    return <String, Object?>{
      'threads': threads,
      'checkpoints': checkpoints,
    };
  }

  String _threadStateHash(String threadId) {
    final List<Map<String, Object?>> events =
        _syncThreadEvents[threadId] ?? <Map<String, Object?>>[];
    final List<Map<String, Object?>> normalized = events
        .map(
          (Map<String, Object?> event) => <String, Object?>{
            'sequence_id': event['sequence_id'],
            'event_id': event['event_id'],
            'payload': event['payload'],
          },
        )
        .toList(growable: false);
    final List<int> bytes = utf8
        .encode(jsonEncode(normalized, toEncodable: (Object? value) => value));
    return bytes
        .fold<int>(0, (int hash, int value) => (hash * 31 + value) & 0x7fffffff)
        .toRadixString(16)
        .padLeft(8, '0');
  }
}

class SubprocessCitadelDaemonApi implements CitadelDaemonApi {
  SubprocessCitadelDaemonApi({
    this.pythonExecutable = 'python',
    this.bridgeModule = 'citadel.daemon.ui_bridge',
    this.workingDirectory,
    this.sessionId = 'ui-session',
    this.nodeId = 'ui-node',
    this.fingerprint = 'trusted-fingerprint',
    this.transport = 'named_pipe',
    this.peerId = 'local-process',
    this.sandboxProfile = 'restricted',
    this.unlockSecret = 'ui-unlock-secret-12345',
    this.commandTimeout = const Duration(seconds: 15),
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
  final Map<String, String> environment;

  @override
  Future<DaemonEvent> execute(DaemonCommand command) async {
    if (_isUiOnlyProductCommand(command.command)) {
      return DaemonEvent(
        requestId: command.requestId,
        status: 'ok',
        data: _uiOnlyProductData(command, sessionId: sessionId),
      );
    }
    final String payloadJson = jsonEncode(command.toPayload());
    final ProcessResult result = await Process.run(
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

    if (result.exitCode != 0) {
      throw StateError(
        'daemon bridge process failed with exit ${result.exitCode}: ${result.stderr}',
      );
    }

    final String stdout = (result.stdout ?? '').toString().trim();
    if (stdout.isEmpty) {
      throw StateError('daemon bridge returned empty output');
    }
    final Object? decoded = jsonDecode(stdout);
    if (decoded is! Map<Object?, Object?>) {
      throw StateError('daemon bridge returned non-object JSON: $stdout');
    }

    final String requestId = (decoded['request_id'] as String? ?? '').trim();
    final String status = (decoded['status'] as String? ?? '').trim();
    final Object? dataRaw = decoded['data'];
    if (requestId.isEmpty ||
        status.isEmpty ||
        dataRaw is! Map<Object?, Object?>) {
      throw StateError(
          'daemon bridge returned invalid event payload: $decoded');
    }
    final Map<String, Object?> data = <String, Object?>{};
    for (final MapEntry<Object?, Object?> entry in dataRaw.entries) {
      if (entry.key is String) {
        data[entry.key as String] = entry.value;
      }
    }
    return DaemonEvent(requestId: requestId, status: status, data: data);
  }
}

class PersistentSubprocessCitadelDaemonApi
    implements CitadelDaemonApi, ClosableCitadelDaemonApi {
  PersistentSubprocessCitadelDaemonApi({
    this.pythonExecutable = 'python',
    this.bridgeModule = 'citadel.daemon.ui_bridge',
    this.workingDirectory,
    this.sessionId = 'ui-session',
    this.nodeId = 'ui-node',
    this.fingerprint = 'trusted-fingerprint',
    this.transport = 'named_pipe',
    this.peerId = 'local-process',
    this.sandboxProfile = 'restricted',
    this.unlockSecret = 'ui-unlock-secret-12345',
    this.commandTimeout = const Duration(seconds: 20),
    this.heartbeatInterval = const Duration(seconds: 2),
    this.heartbeatTimeout = const Duration(seconds: 8),
    this.environment = const <String, String>{},
  })  : assert(heartbeatInterval > Duration.zero),
        assert(heartbeatTimeout > Duration.zero);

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
  final Duration heartbeatInterval;
  final Duration heartbeatTimeout;
  final Map<String, String> environment;

  Process? _process;
  StreamSubscription<String>? _stdoutSubscription;
  StreamSubscription<String>? _stderrSubscription;
  Timer? _heartbeatTimer;
  final Map<String, Completer<DaemonEvent>> _pendingByRequestId =
      <String, Completer<DaemonEvent>>{};
  final Set<String> _heartbeatRequestIds = <String>{};
  final StringBuffer _stderrBuffer = StringBuffer();
  Future<void>? _startFuture;
  bool _closed = false;

  @override
  Future<DaemonEvent> execute(DaemonCommand command) async {
    if (_closed) {
      throw StateError('persistent daemon api is closed');
    }
    if (_isUiOnlyProductCommand(command.command)) {
      return DaemonEvent(
        requestId: command.requestId,
        status: 'ok',
        data: _uiOnlyProductData(command, sessionId: sessionId),
      );
    }
    await _ensureProcess();

    final Process process = _process!;
    final Completer<DaemonEvent> completer = Completer<DaemonEvent>();
    if (_pendingByRequestId.containsKey(command.requestId)) {
      throw StateError(
        'duplicate daemon request_id `${command.requestId}` while previous request is still pending',
      );
    }
    _pendingByRequestId[command.requestId] = completer;
    try {
      process.stdin.writeln(jsonEncode(command.toPayload()));
    } catch (error) {
      _pendingByRequestId.remove(command.requestId);
      throw StateError('failed to write command to daemon bridge: $error');
    }

    return completer.future.timeout(
      commandTimeout,
      onTimeout: () {
        _pendingByRequestId.remove(command.requestId);
        throw TimeoutException(
          'daemon bridge response timed out after ${commandTimeout.inSeconds}s',
        );
      },
    );
  }

  @override
  Future<void> close() async {
    if (_closed) {
      return;
    }
    _closed = true;
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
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
        // Ignore shutdown write failures; process may already be gone.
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
    _heartbeatRequestIds.clear();
    _failPending('daemon bridge closed');
  }

  Future<void> _ensureProcess() async {
    if (_process != null) {
      return;
    }
    final Future<void>? inFlight = _startFuture;
    if (inFlight != null) {
      await inFlight;
      return;
    }
    final Future<void> startFuture = _startProcess();
    _startFuture = startFuture;
    try {
      await startFuture;
    } finally {
      if (identical(_startFuture, startFuture)) {
        _startFuture = null;
      }
    }
  }

  Future<void> _startProcess() async {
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
        '--parent-pid',
        pid.toString(),
        '--heartbeat-timeout-secs',
        _durationSeconds(heartbeatTimeout),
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
          _handleStdoutLine,
          onError: (Object error) => _failPending(
            'daemon bridge stdout error: $error',
          ),
          onDone: () => _failPending('daemon bridge stdout closed'),
          cancelOnError: false,
        );
    _stderrSubscription = process.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(
      (String line) {
        if (_stderrBuffer.isNotEmpty) {
          _stderrBuffer.write('\n');
        }
        _stderrBuffer.write(line);
      },
      cancelOnError: false,
    );
    _heartbeatTimer?.cancel();
    _heartbeatTimer = Timer.periodic(
      heartbeatInterval,
      (_) => _sendHeartbeat(),
    );
    _sendHeartbeat();
    unawaited(
      process.exitCode.then((int code) {
        if (_closed) {
          return;
        }
        _heartbeatTimer?.cancel();
        _heartbeatTimer = null;
        final String stderr = _stderrBuffer.toString().trim();
        final String suffix = stderr.isEmpty ? '' : ' | stderr: $stderr';
        _failPending('daemon bridge exited with code $code$suffix');
        _heartbeatRequestIds.clear();
        _process = null;
      }),
    );
  }

  void _handleStdoutLine(String line) {
    try {
      final Object? decoded = jsonDecode(line);
      if (decoded is! Map<Object?, Object?>) {
        throw StateError('daemon bridge returned non-object JSON: $line');
      }
      final String requestId = (decoded['request_id'] as String? ?? '').trim();
      final String status = (decoded['status'] as String? ?? '').trim();
      final Object? dataRaw = decoded['data'];
      if (requestId.isEmpty ||
          status.isEmpty ||
          dataRaw is! Map<Object?, Object?>) {
        throw StateError(
            'daemon bridge returned invalid event payload: $decoded');
      }
      final Map<String, Object?> data = <String, Object?>{};
      for (final MapEntry<Object?, Object?> entry in dataRaw.entries) {
        if (entry.key is String) {
          data[entry.key as String] = entry.value;
        }
      }
      if (_heartbeatRequestIds.remove(requestId)) {
        return;
      }
      final Completer<DaemonEvent>? completer =
          _pendingByRequestId.remove(requestId);
      if (completer == null) {
        return;
      }
      completer.complete(
          DaemonEvent(requestId: requestId, status: status, data: data));
    } catch (error) {
      _failPending('daemon bridge decode error: $error');
    }
  }

  void _sendHeartbeat() {
    if (_closed) {
      return;
    }
    final Process? process = _process;
    if (process == null) {
      return;
    }
    final String requestId = _newHeartbeatRequestId();
    _heartbeatRequestIds.add(requestId);
    try {
      process.stdin.writeln(
        jsonEncode(
          <String, Object?>{
            'request_id': requestId,
            'control': 'heartbeat',
          },
        ),
      );
    } catch (error) {
      _heartbeatRequestIds.remove(requestId);
      _failPending('failed to write heartbeat to daemon bridge: $error');
    }
  }

  void _failPending(String reason) {
    final List<Completer<DaemonEvent>> pending =
        _pendingByRequestId.values.toList(growable: false);
    _pendingByRequestId.clear();
    for (final Completer<DaemonEvent> completer in pending) {
      if (!completer.isCompleted) {
        completer.completeError(StateError(reason));
      }
    }
  }

  String _newHeartbeatRequestId() {
    final int nowMicros = DateTime.now().microsecondsSinceEpoch;
    final int nonce = Random().nextInt(1 << 31);
    return 'heartbeat-${nowMicros.toRadixString(36)}-${nonce.toRadixString(36)}';
  }

  String _durationSeconds(Duration value) {
    if (value.inMilliseconds % 1000 == 0) {
      return value.inSeconds.toString();
    }
    return (value.inMilliseconds / 1000).toStringAsFixed(3);
  }
}

bool _isUiOnlyProductCommand(String command) {
  return command == 'contacts.list' ||
      command == 'contacts.upsert' ||
      command == 'chat.list_threads' ||
      command == 'chat.load_thread' ||
      command == 'pairing.devices';
}

Map<String, Object?> _uiOnlyProductData(
  DaemonCommand command, {
  required String sessionId,
}) {
  final int nowUnix = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  final List<Map<String, Object?>> contacts = <Map<String, Object?>>[
    <String, Object?>{
      'contact_id': 'contact-alex',
      'display_name': 'Alex Carter',
      'note_preview': 'Prefers voice after 6:00 PM',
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
      'device_id': 'scout-device',
      'device_alias': 'VoiceSource Desktop',
      'platform': 'Windows',
      'trust_state': 'approved',
      'paired_at_unix': nowUnix - 300,
      'session_id': sessionId,
    },
  ];

  switch (command.command) {
    case 'contacts.list':
    case 'contacts.upsert':
      return <String, Object?>{'contacts': contacts};
    case 'chat.list_threads':
      return <String, Object?>{'threads': threads};
    case 'chat.load_thread':
      final String conversationId =
          (command.args['conversation_id'] as String? ?? '').trim();
      return <String, Object?>{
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
      };
    case 'pairing.devices':
      return <String, Object?>{'paired_devices': pairedDevices};
    default:
      return const <String, Object?>{'reason': 'unsupported_command'};
  }
}

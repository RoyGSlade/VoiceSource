import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import '../daemon/citadel_daemon_api.dart';

enum LineHealthState {
  online,
  degraded,
  offline,
  suspendedByOs,
  resyncPending,
}

enum DeviceTrustState { pending, approved, quarantined, revoked }

enum TrustAction { approve, revoke, quarantine }

enum CitadelAccentTheme { sand, ocean, ember, forest }

class UiPersonalization {
  const UiPersonalization({
    required this.theme,
    required this.compactMode,
    required this.motionEnabled,
    required this.fontScale,
    required this.cornerRadius,
    required this.signatureLine,
  });

  const UiPersonalization.defaults()
      : this(
          theme: CitadelAccentTheme.ocean,
          compactMode: false,
          motionEnabled: true,
          fontScale: 1.0,
          cornerRadius: 18,
          signatureLine: 'Quiet by design',
        );

  final CitadelAccentTheme theme;
  final bool compactMode;
  final bool motionEnabled;
  final double fontScale;
  final double cornerRadius;
  final String signatureLine;

  UiPersonalization copyWith({
    CitadelAccentTheme? theme,
    bool? compactMode,
    bool? motionEnabled,
    double? fontScale,
    double? cornerRadius,
    String? signatureLine,
  }) {
    return UiPersonalization(
      theme: theme ?? this.theme,
      compactMode: compactMode ?? this.compactMode,
      motionEnabled: motionEnabled ?? this.motionEnabled,
      fontScale: fontScale ?? this.fontScale,
      cornerRadius: cornerRadius ?? this.cornerRadius,
      signatureLine: signatureLine ?? this.signatureLine,
    );
  }
}

class DeviceTrustRecord {
  const DeviceTrustRecord({
    required this.deviceId,
    required this.deviceAlias,
    required this.platform,
    required this.pairedAtUnix,
    required this.trustState,
  });

  final String deviceId;
  final String deviceAlias;
  final String platform;
  final int pairedAtUnix;
  final DeviceTrustState trustState;

  DeviceTrustRecord copyWith({DeviceTrustState? trustState}) {
    return DeviceTrustRecord(
      deviceId: deviceId,
      deviceAlias: deviceAlias,
      platform: platform,
      pairedAtUnix: pairedAtUnix,
      trustState: trustState ?? this.trustState,
    );
  }

  factory DeviceTrustRecord.fromDaemonMap(Map<Object?, Object?> payload) {
    final String deviceId = (payload['device_id'] as String? ?? '').trim();
    final String alias = (payload['device_alias'] as String? ?? '').trim();
    final String platform = (payload['platform'] as String? ?? '').trim();
    final int pairedAtUnix = (payload['paired_at_unix'] as int?) ??
        (DateTime.now().millisecondsSinceEpoch ~/ 1000);
    final String rawState = (payload['trust_state'] as String? ?? '').trim();
    if (deviceId.isEmpty) {
      throw ArgumentError.value(
          payload, 'payload', 'device_id must be non-empty');
    }
    return DeviceTrustRecord(
      deviceId: deviceId,
      deviceAlias: alias.isEmpty ? _aliasFromDeviceId(deviceId) : alias,
      platform: platform.isEmpty ? 'Android' : platform,
      pairedAtUnix: pairedAtUnix,
      trustState: _stateFromWire(rawState),
    );
  }

  static DeviceTrustState _stateFromWire(String rawState) {
    return switch (rawState) {
      'approved' => DeviceTrustState.approved,
      'quarantined' => DeviceTrustState.quarantined,
      'revoked' => DeviceTrustState.revoked,
      _ => DeviceTrustState.pending,
    };
  }

  static String _aliasFromDeviceId(String deviceId) {
    final List<String> segments = deviceId
        .split('-')
        .where((String item) => item.trim().isNotEmpty)
        .toList(growable: false);
    if (segments.isEmpty) {
      return 'Scout Device';
    }
    return segments
        .map((String item) => '${item[0].toUpperCase()}${item.substring(1)}')
        .join(' ');
  }
}

class CitadelUiController extends ChangeNotifier {
  CitadelUiController({required CitadelDaemonApi daemonApi})
      : _daemonApi = daemonApi;

  final CitadelDaemonApi _daemonApi;

  bool _busy = false;
  bool _vaultUnlocked = false;
  LineHealthState _lineHealthState = LineHealthState.offline;
  String? _lastError;
  String? _lastPairTicketJson;
  String? _lastPairTicketCode;
  String? _lastPairingAudit;
  String? _lastStudioEvent;
  final List<DeviceTrustRecord> _devices = <DeviceTrustRecord>[];
  UiPersonalization _personalization = const UiPersonalization.defaults();
  bool _micMuted = false;
  double _micGain = 1.0;
  double _micGatingSensitivity = 0.55;
  String _micProfileId = 'office';
  String _activeInputDevice = 'id:unknown';
  String _activeOutputDevice = 'id:unknown';
  final Map<String, List<Map<String, Object?>>> _notesByContact =
      <String, List<Map<String, Object?>>>{};

  bool get busy => _busy;
  bool get vaultUnlocked => _vaultUnlocked;
  LineHealthState get lineHealthState => _lineHealthState;
  String? get lastError => _lastError;
  String? get lastPairTicketJson => _lastPairTicketJson;
  String? get lastPairTicketCode => _lastPairTicketCode;
  String? get lastPairingAudit => _lastPairingAudit;
  String? get lastStudioEvent => _lastStudioEvent;
  UiPersonalization get personalization => _personalization;
  bool get micMuted => _micMuted;
  double get micGain => _micGain;
  double get micGatingSensitivity => _micGatingSensitivity;
  String get micProfileId => _micProfileId;
  String get activeInputDevice => _activeInputDevice;
  String get activeOutputDevice => _activeOutputDevice;
  List<DeviceTrustRecord> get devices =>
      List<DeviceTrustRecord>.unmodifiable(_devices);

  String get lineHealthUxLabel {
    return switch (_lineHealthState) {
      LineHealthState.online => 'Connected',
      LineHealthState.degraded => 'Limited connectivity',
      LineHealthState.offline => 'Disconnected',
      LineHealthState.suspendedByOs => 'Paused by device',
      LineHealthState.resyncPending => 'Syncing',
    };
  }

  List<Map<String, Object?>> notesForContact(String contactId) {
    final String key = contactId.trim();
    final List<Map<String, Object?>> notes =
        _notesByContact[key] ?? const <Map<String, Object?>>[];
    return List<Map<String, Object?>>.unmodifiable(notes);
  }

  @override
  void dispose() {
    if (_daemonApi is ClosableCitadelDaemonApi) {
      unawaited((_daemonApi as ClosableCitadelDaemonApi).close());
    }
    super.dispose();
  }

  Future<void> bootstrap() async {
    await _runGuarded(() async {
      final DaemonEvent event = await _daemonApi.execute(
        DaemonCommand(command: 'daemon.status'),
      );
      if (!event.isOk) {
        throw StateError('daemon.status rejected: ${event.data}');
      }
      _vaultUnlocked = event.data['vault_unlocked'] == true;
      _lineHealthState = _lineHealthFromDaemon(event.data);
      _replaceDevicesFromWire(event.data['devices']);
      _ingestAudioStatus(event.data['audio']);
    });
  }

  Future<void> startPairing({
    required String ticketCode,
    required String deviceLabel,
  }) async {
    await _runGuarded(() async {
      final String sanitizedTicket = ticketCode.trim();
      final String sanitizedLabel = deviceLabel.trim();
      if (sanitizedTicket.isEmpty || sanitizedLabel.isEmpty) {
        throw ArgumentError(
            'ticketCode and deviceLabel must both be non-empty');
      }
      final String deviceId = _deviceIdFromLabel(sanitizedLabel);
      final String devicePublicKey = _devicePublicKeyFor(deviceId);
      final String clientNonce = _newClientNonce();

      final DaemonEvent beginEvent = await _daemonApi.execute(
        DaemonCommand(
          command: 'pairing.pake.begin',
          args: <String, Object?>{
            'ticket_code': sanitizedTicket,
            'device_id': deviceId,
            'device_label': sanitizedLabel,
            'fingerprint': 'trusted-fingerprint',
            'device_public_key': devicePublicKey,
            'client_nonce': clientNonce,
          },
        ),
      );
      if (!beginEvent.isOk) {
        throw StateError('pairing.pake.begin rejected: ${beginEvent.data}');
      }
      final Map<Object?, Object?> challenge = _requiredObjectMap(
          beginEvent.data['pake_challenge'], 'pake_challenge');
      final String ticketId = _requiredString(beginEvent.data, 'ticket_id');
      final String beginTicketCode =
          _requiredString(beginEvent.data, 'ticket_code');
      final String pakeContext =
          _requiredString(beginEvent.data, 'pake_context');
      final String issuerNodeId =
          _requiredString(beginEvent.data, 'issuer_node_id');
      final String serverNonce = _requiredString(challenge, 'server_nonce');
      final String pakeSessionId =
          _requiredString(challenge, 'pake_session_id');

      final String clientProof = _deriveClientProof(
        ticketId: ticketId,
        ticketCode: beginTicketCode,
        pakeContext: pakeContext,
        issuerNodeId: issuerNodeId,
        deviceId: deviceId,
        deviceFingerprint: 'trusted-fingerprint',
        devicePublicKey: devicePublicKey,
        clientNonce: clientNonce,
        serverNonce: serverNonce,
      );
      final DaemonEvent finishEvent = await _daemonApi.execute(
        DaemonCommand(
          command: 'pairing.pake.finish',
          args: <String, Object?>{
            'pake_session_id': pakeSessionId,
            'client_proof': clientProof,
          },
        ),
      );
      if (!finishEvent.isOk) {
        throw StateError('pairing.pake.finish rejected: ${finishEvent.data}');
      }
      final Object? allowlistRaw = finishEvent.data['allowlist_entry'];
      if (allowlistRaw is Map<Object?, Object?>) {
        _upsert(DeviceTrustRecord.fromDaemonMap(allowlistRaw));
      }
      final Object? trustAuditRaw = finishEvent.data['trust_audit'];
      if (trustAuditRaw is Map<Object?, Object?>) {
        _lastPairingAudit = jsonEncode(trustAuditRaw);
      } else {
        _lastPairingAudit = null;
      }
    });
  }

  Future<void> issuePairTicket({
    required String deviceLabel,
    String relayHint = 'https://relay.example.com',
    int ttlSeconds = 180,
  }) async {
    await _runGuarded(() async {
      final String sanitizedLabel = deviceLabel.trim();
      if (sanitizedLabel.isEmpty) {
        throw ArgumentError('deviceLabel must be non-empty');
      }
      final DaemonEvent event = await _daemonApi.execute(
        DaemonCommand(
          command: 'pairing.ticket.issue',
          args: <String, Object?>{
            'device_label': sanitizedLabel,
            'relay_hint': relayHint.trim(),
            'ttl_seconds': ttlSeconds,
          },
        ),
      );
      if (!event.isOk) {
        throw StateError('pairing.ticket.issue rejected: ${event.data}');
      }
      final Map<Object?, Object?> ticket =
          _requiredObjectMap(event.data['pairing_ticket'], 'pairing_ticket');
      _lastPairTicketCode = _requiredString(ticket, 'ticket_code');
      _lastPairTicketJson = jsonEncode(ticket);
    });
  }

  Future<void> applyTrustAction({
    required String deviceId,
    required TrustAction action,
  }) async {
    await _runGuarded(() async {
      final String command = switch (action) {
        TrustAction.approve => 'trust.approve',
        TrustAction.revoke => 'trust.revoke',
        TrustAction.quarantine => 'trust.quarantine',
      };
      final String normalizedDeviceId = deviceId.trim();
      if (normalizedDeviceId.isEmpty) {
        throw ArgumentError('deviceId must be non-empty');
      }

      final DaemonEvent event = await _daemonApi.execute(
        DaemonCommand(
          command: command,
          args: <String, Object?>{'device_id': normalizedDeviceId},
        ),
      );
      if (!event.isOk) {
        throw StateError('$command rejected: ${event.data}');
      }
      final Object? deviceRaw = event.data['device'];
      if (deviceRaw is Map<Object?, Object?>) {
        _upsert(DeviceTrustRecord.fromDaemonMap(deviceRaw));
      }
    });
  }

  Future<void> setAccentTheme(CitadelAccentTheme theme) async {
    _personalization = _personalization.copyWith(theme: theme);
    notifyListeners();
  }

  Future<void> setCompactMode(bool compact) async {
    _personalization = _personalization.copyWith(compactMode: compact);
    notifyListeners();
  }

  Future<void> setMotionEnabled(bool enabled) async {
    _personalization = _personalization.copyWith(motionEnabled: enabled);
    notifyListeners();
  }

  Future<void> setFontScale(double value) async {
    if (!value.isFinite) {
      return;
    }
    final double next = value.clamp(0.85, 1.3).toDouble();
    if ((next - _personalization.fontScale).abs() < 0.0001) {
      return;
    }
    _personalization = _personalization.copyWith(fontScale: next);
    notifyListeners();
  }

  Future<void> setCornerRadius(double value) async {
    if (!value.isFinite) {
      return;
    }
    final double next = value.clamp(10.0, 28.0).toDouble();
    if ((next - _personalization.cornerRadius).abs() < 0.0001) {
      return;
    }
    _personalization = _personalization.copyWith(cornerRadius: next);
    notifyListeners();
  }

  Future<void> setSignatureLine(String value) async {
    final String normalized = value.trim();
    if (normalized.isEmpty) {
      return;
    }
    _personalization = _personalization.copyWith(signatureLine: normalized);
    notifyListeners();
  }

  Future<void> refreshAudioState() async {
    await _runGuarded(() async {
      final DaemonEvent event = await _daemonApi.execute(
        DaemonCommand(command: 'audio.state'),
      );
      if (!event.isOk) {
        throw StateError('audio.state rejected: ${event.data}');
      }
      _ingestAudioStatus(event.data['audio']);
    });
  }

  Future<void> setMicMute(bool muted) async {
    await _runGuarded(() async {
      final DaemonEvent event = await _daemonApi.execute(
        DaemonCommand(
          command: 'audio.mute.set',
          args: <String, Object?>{'muted': muted},
        ),
      );
      if (!event.isOk) {
        throw StateError('audio.mute.set rejected: ${event.data}');
      }
      _ingestAudioStatus(event.data['audio']);
      _lastStudioEvent = 'Mute ${muted ? "enabled" : "disabled"}';
    });
  }

  Future<void> setMicGain(double gain) async {
    await _runGuarded(() async {
      final double normalized = gain.clamp(0.0, 4.0);
      final DaemonEvent event = await _daemonApi.execute(
        DaemonCommand(
          command: 'audio.gain.set',
          args: <String, Object?>{'gain': normalized},
        ),
      );
      if (!event.isOk) {
        throw StateError('audio.gain.set rejected: ${event.data}');
      }
      _ingestAudioStatus(event.data['audio']);
      _lastStudioEvent = 'Gain ${normalized.toStringAsFixed(2)}';
    });
  }

  Future<void> setMicGating(double sensitivity) async {
    await _runGuarded(() async {
      final double normalized = sensitivity.clamp(0.0, 1.0);
      final DaemonEvent event = await _daemonApi.execute(
        DaemonCommand(
          command: 'audio.gating.set',
          args: <String, Object?>{'sensitivity': normalized},
        ),
      );
      if (!event.isOk) {
        throw StateError('audio.gating.set rejected: ${event.data}');
      }
      _ingestAudioStatus(event.data['audio']);
      _lastStudioEvent = 'Gate ${normalized.toStringAsFixed(2)}';
    });
  }

  Future<void> applyMicProfile(String profileId) async {
    await _runGuarded(() async {
      final String normalized = profileId.trim().toLowerCase();
      final DaemonEvent event = await _daemonApi.execute(
        DaemonCommand(
          command: 'audio.profile.apply',
          args: <String, Object?>{'profile_id': normalized},
        ),
      );
      if (!event.isOk) {
        throw StateError('audio.profile.apply rejected: ${event.data}');
      }
      _ingestAudioStatus(event.data['audio']);
      _lastStudioEvent = 'Profile ${normalized.toUpperCase()}';
    });
  }

  Future<void> bindHotkey({
    required String action,
    required String keyChord,
  }) async {
    await _runGuarded(() async {
      final DaemonEvent event = await _daemonApi.execute(
        DaemonCommand(
          command: 'audio.hotkey.bind',
          args: <String, Object?>{
            'action': action.trim().toLowerCase(),
            'key_chord': keyChord.trim().toUpperCase(),
          },
        ),
      );
      if (!event.isOk) {
        throw StateError('audio.hotkey.bind rejected: ${event.data}');
      }
      _ingestAudioStatus(event.data['audio']);
      _lastStudioEvent = 'Hotkey bound';
    });
  }

  Future<void> saveContactNote({
    required String contactId,
    required String noteId,
    required String ciphertext,
  }) async {
    await _runGuarded(() async {
      final String normalizedContact = contactId.trim();
      final String normalizedNote = noteId.trim();
      final String normalizedCipher = ciphertext.trim();
      if (normalizedContact.isEmpty ||
          normalizedNote.isEmpty ||
          normalizedCipher.isEmpty) {
        throw ArgumentError('contactId, noteId, and ciphertext must be set');
      }
      final DaemonEvent event = await _daemonApi.execute(
        DaemonCommand(
          command: 'notes.upsert',
          args: <String, Object?>{
            'contact_id': normalizedContact,
            'note_id': normalizedNote,
            'body_ciphertext': normalizedCipher,
          },
        ),
      );
      if (!event.isOk) {
        throw StateError('notes.upsert rejected: ${event.data}');
      }
      await _loadContactNotesUnsafe(normalizedContact);
      _lastStudioEvent = 'Note saved';
    });
  }

  Future<void> setNoteSyncPolicy({
    required String contactId,
    required bool enabled,
  }) async {
    await _runGuarded(() async {
      final String normalized = contactId.trim();
      if (normalized.isEmpty) {
        throw ArgumentError('contactId must be non-empty');
      }
      final DaemonEvent event = await _daemonApi.execute(
        DaemonCommand(
          command: 'notes.sync_policy',
          args: <String, Object?>{
            'contact_id': normalized,
            'enabled': enabled,
          },
        ),
      );
      if (!event.isOk) {
        throw StateError('notes.sync_policy rejected: ${event.data}');
      }
      _lastStudioEvent = enabled ? 'Sync enabled' : 'Sync disabled';
    });
  }

  Future<void> loadContactNotes(String contactId) async {
    await _runGuarded(() async {
      await _loadContactNotesUnsafe(contactId.trim());
    });
  }

  Future<void> _loadContactNotesUnsafe(String contactId) async {
    if (contactId.isEmpty) {
      throw ArgumentError('contactId must be non-empty');
    }
    final DaemonEvent event = await _daemonApi.execute(
      DaemonCommand(
        command: 'notes.list',
        args: <String, Object?>{'contact_id': contactId},
      ),
    );
    if (!event.isOk) {
      throw StateError('notes.list rejected: ${event.data}');
    }
    final Object? raw = event.data['notes'];
    if (raw is List<Object?>) {
      final List<Map<String, Object?>> notes = <Map<String, Object?>>[];
      for (final Object? item in raw) {
        if (item is Map<Object?, Object?>) {
          final Map<String, Object?> map = <String, Object?>{};
          item.forEach((Object? key, Object? value) {
            if (key is String) {
              map[key] = value;
            }
          });
          notes.add(map);
        }
      }
      _notesByContact[contactId] = notes;
    } else {
      _notesByContact[contactId] = <Map<String, Object?>>[];
    }
  }

  Future<void> _runGuarded(Future<void> Function() callback) async {
    if (_busy) {
      return;
    }
    _busy = true;
    _lastError = null;
    notifyListeners();

    try {
      await callback();
    } catch (error) {
      _lastError = error.toString();
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  void _replaceDevicesFromWire(Object? rawDevices) {
    _devices.clear();
    if (rawDevices is! List<Object?>) {
      return;
    }
    for (final Object? item in rawDevices) {
      if (item is! Map<Object?, Object?>) {
        continue;
      }
      _devices.add(DeviceTrustRecord.fromDaemonMap(item));
    }
  }

  void _upsert(DeviceTrustRecord record) {
    final int idx = _devices.indexWhere(
        (DeviceTrustRecord item) => item.deviceId == record.deviceId);
    if (idx >= 0) {
      _devices[idx] = record;
    } else {
      _devices.add(record);
    }
  }

  void _ingestAudioStatus(Object? rawAudio) {
    if (rawAudio is! Map<Object?, Object?>) {
      return;
    }
    final Object? muted = rawAudio['muted'];
    final Object? gain = rawAudio['gain'];
    final Object? gating = rawAudio['gating_sensitivity'];
    final Object? profile = rawAudio['active_profile_id'];
    final Object? inputDevice = rawAudio['active_input_device'];
    final Object? outputDevice = rawAudio['active_output_device'];
    if (muted is bool) {
      _micMuted = muted;
    }
    if (gain is num) {
      _micGain = gain.toDouble();
    }
    if (gating is num) {
      _micGatingSensitivity = gating.toDouble();
    }
    if (profile is String && profile.trim().isNotEmpty) {
      _micProfileId = profile.trim();
    }
    if (inputDevice is String && inputDevice.trim().isNotEmpty) {
      _activeInputDevice = inputDevice.trim();
    }
    if (outputDevice is String && outputDevice.trim().isNotEmpty) {
      _activeOutputDevice = outputDevice.trim();
    }
  }

  static LineHealthState _lineHealthFromWire(String value) {
    return switch (value.trim()) {
      'online' => LineHealthState.online,
      'degraded' => LineHealthState.degraded,
      'suspended_by_os' => LineHealthState.suspendedByOs,
      'resync_pending' => LineHealthState.resyncPending,
      _ => LineHealthState.offline,
    };
  }

  static LineHealthState _lineHealthFromDaemon(Map<String, Object?> data) {
    final String ux = (data['line_health_ux'] as String? ?? '').trim();
    if (ux.isNotEmpty) {
      return _lineHealthFromWire(ux);
    }
    if (data['suspended_by_os'] == true) {
      return LineHealthState.suspendedByOs;
    }
    if (data['resync_pending'] == true) {
      return LineHealthState.resyncPending;
    }
    return _lineHealthFromWire((data['line_health'] as String? ?? '').trim());
  }

  static Map<Object?, Object?> _requiredObjectMap(
      Object? value, String fieldName) {
    if (value is Map<Object?, Object?>) {
      return value;
    }
    throw StateError('$fieldName missing or invalid');
  }

  static String _requiredString(Map<Object?, Object?> value, String key) {
    final String raw = (value[key] as String? ?? '').trim();
    if (raw.isEmpty) {
      throw StateError('$key missing or invalid');
    }
    return raw;
  }

  static String _deviceIdFromLabel(String label) {
    final String compact = label
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
        .replaceAll(RegExp(r'-+'), '-')
        .replaceAll(RegExp(r'^-|-$'), '');
    if (compact.isEmpty) {
      return 'scout-device';
    }
    return 'scout-$compact';
  }

  static String _devicePublicKeyFor(String deviceId) {
    return 'scout-public-key::$deviceId';
  }

  static String _newClientNonce() {
    final int nowMicros = DateTime.now().microsecondsSinceEpoch;
    return 'cn-${nowMicros.toRadixString(16)}';
  }

  static String _deriveClientProof({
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
}

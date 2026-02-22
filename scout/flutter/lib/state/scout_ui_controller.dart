import 'dart:async';

import 'package:flutter/foundation.dart';

import '../bridge/scout_bridge_api.dart';
import '../cache/ram_only_secure_cache.dart';
import '../ios_keepalive/ios_keepalive_bridge.dart';
import '../ios_keepalive/ios_keepalive_manager.dart';
import '../line_health/line_health_telemetry.dart';
import '../pairing/pair_ticket.dart';
import '../sync/android_foreground_service_bridge.dart';
import '../sync/foreground_service_manager.dart';
import '../sync/resync_manager.dart';

enum ScoutLineHealthState {
  online,
  degraded,
  offline,
  suspendedByOs,
  resyncPending,
}

class ScoutContact {
  const ScoutContact({
    required this.contactId,
    required this.displayName,
    required this.notePreview,
    required this.avatarAsset,
    required this.online,
  });

  final String contactId;
  final String displayName;
  final String notePreview;
  final String avatarAsset;
  final bool online;

  factory ScoutContact.fromMap(Map<String, Object?> payload) {
    return ScoutContact(
      contactId: (payload['contact_id'] as String? ?? '').trim(),
      displayName: (payload['display_name'] as String? ?? '').trim(),
      notePreview: (payload['note_preview'] as String? ?? '').trim(),
      avatarAsset: (payload['avatar_asset'] as String? ?? '').trim(),
      online: payload['online'] == true,
    );
  }
}

class ScoutThreadSummary {
  const ScoutThreadSummary({
    required this.conversationId,
    required this.contactId,
    required this.lastPreview,
    required this.unreadCount,
    required this.lastMessageAtUnix,
  });

  final String conversationId;
  final String contactId;
  final String lastPreview;
  final int unreadCount;
  final int lastMessageAtUnix;

  factory ScoutThreadSummary.fromMap(Map<String, Object?> payload) {
    return ScoutThreadSummary(
      conversationId: (payload['conversation_id'] as String? ?? '').trim(),
      contactId: (payload['contact_id'] as String? ?? '').trim(),
      lastPreview: (payload['last_preview'] as String? ?? '').trim(),
      unreadCount: (payload['unread_count'] as int?) ?? 0,
      lastMessageAtUnix: (payload['last_message_at_unix'] as int?) ?? 0,
    );
  }
}

class ScoutMessage {
  const ScoutMessage({
    required this.messageId,
    required this.conversationId,
    required this.senderId,
    required this.previewText,
    required this.createdAtUnix,
    required this.outgoing,
  });

  final String messageId;
  final String conversationId;
  final String senderId;
  final String previewText;
  final int createdAtUnix;
  final bool outgoing;

  factory ScoutMessage.fromMap(Map<String, Object?> payload) {
    return ScoutMessage(
      messageId: (payload['message_id'] as String? ?? '').trim(),
      conversationId: (payload['conversation_id'] as String? ?? '').trim(),
      senderId: (payload['sender_id'] as String? ?? '').trim(),
      previewText: (payload['preview_text'] as String? ?? '').trim(),
      createdAtUnix: (payload['created_at_unix'] as int?) ?? 0,
      outgoing: payload['outgoing'] == true,
    );
  }
}

class ScoutPairedDevice {
  const ScoutPairedDevice({
    required this.deviceId,
    required this.deviceAlias,
    required this.platform,
    required this.trustState,
    required this.pairedAtUnix,
  });

  final String deviceId;
  final String deviceAlias;
  final String platform;
  final String trustState;
  final int pairedAtUnix;

  factory ScoutPairedDevice.fromMap(Map<String, Object?> payload) {
    return ScoutPairedDevice(
      deviceId: (payload['device_id'] as String? ?? '').trim(),
      deviceAlias: (payload['device_alias'] as String? ?? '').trim(),
      platform: (payload['platform'] as String? ?? '').trim(),
      trustState: (payload['trust_state'] as String? ?? '').trim(),
      pairedAtUnix: (payload['paired_at_unix'] as int?) ?? 0,
    );
  }
}

class ScoutSessionRecord {
  const ScoutSessionRecord({
    required this.conversationId,
    required this.contactId,
    required this.startedAtUnix,
    this.endedAtUnix,
  });

  final String conversationId;
  final String contactId;
  final int startedAtUnix;
  final int? endedAtUnix;
}

class ScoutUiController extends ChangeNotifier {
  ScoutUiController({
    required ScoutFrbBridgeApi bridgeApi,
    RamOnlySecureCache? volatileCache,
    ForegroundServiceManager? foregroundService,
    AndroidForegroundServiceClient? androidForegroundBridge,
    IosKeepaliveManager? iosKeepaliveManager,
    IosKeepaliveClient? iosKeepaliveBridge,
    ResyncManager? resyncManager,
    LineHealthTelemetryBuffer? lineHealthTelemetry,
    Duration serviceMonitorInterval = const Duration(seconds: 2),
    bool autoSyncLineHealthToCitadel = true,
    bool autoResync = true,
  })  : _bridgeApi = bridgeApi,
        _volatileCache = volatileCache ?? RamOnlySecureCache(),
        _foregroundService = foregroundService ?? ForegroundServiceManager(),
        _androidForegroundBridge = androidForegroundBridge,
        _iosKeepaliveManager = iosKeepaliveManager,
        _iosKeepaliveBridge = iosKeepaliveBridge,
        _resyncManager = resyncManager ?? ResyncManager(),
        _lineHealthTelemetry =
            lineHealthTelemetry ?? LineHealthTelemetryBuffer(),
        _serviceMonitorInterval = serviceMonitorInterval,
        _autoSyncLineHealthToCitadel = autoSyncLineHealthToCitadel,
        _autoResync = autoResync {
    _foregroundService.addListener(_onForegroundServiceUpdate);
    _iosKeepaliveManager?.addListener(_onIosKeepaliveUpdate);
    _resyncManager.addListener(_onResyncUpdate);
    _recordLineHealth(_bridgeLineHealthState, source: 'controller_bootstrap');
    _onLineHealthEvaluated();
    _androidEventSubscription = _androidForegroundBridge?.events().listen(
      _handleAndroidForegroundEvent,
      onError: (Object error) {
        _lastError = 'android service event error: $error';
        _notifyIfActive();
      },
    );
    _iosEventSubscription = _iosKeepaliveBridge?.events().listen(
      _handleIosKeepaliveEvent,
      onError: (Object error) {
        _lastError = 'ios keepalive event error: $error';
        _notifyIfActive();
      },
    );
    _seedFallbackData();
  }

  final ScoutFrbBridgeApi _bridgeApi;
  final RamOnlySecureCache _volatileCache;
  final ForegroundServiceManager _foregroundService;
  final AndroidForegroundServiceClient? _androidForegroundBridge;
  final IosKeepaliveManager? _iosKeepaliveManager;
  final IosKeepaliveClient? _iosKeepaliveBridge;
  final ResyncManager _resyncManager;
  final LineHealthTelemetryBuffer _lineHealthTelemetry;
  final Duration _serviceMonitorInterval;
  final bool _autoSyncLineHealthToCitadel;
  final bool _autoResync;
  StreamSubscription<AndroidForegroundServiceEvent>? _androidEventSubscription;
  StreamSubscription<IosKeepaliveEvent>? _iosEventSubscription;
  Timer? _serviceMonitorTimer;
  Timer? _resyncRetryTimer;
  Future<void>? _resyncRunFuture;
  bool _lineHealthSyncInFlight = false;
  bool _lineHealthSyncPending = false;
  bool _resyncInFlight = false;
  ScoutLineHealthState? _lastSyncedLineHealthState;
  bool? _lastSyncedTunnelHealthy;
  ScoutLineHealthState? _lastRecordedLineHealthState;
  ScoutLineHealthState? _lastEvaluatedLineHealthState;
  int _lastReconnectRestartAttempt = 0;
  bool _disposed = false;
  String _activeThreadId = 'conversation-main';
  String? _activeContactId;
  String _deviceLabel = 'Scout Phone';
  String _themePreset = 'Forest';
  bool _showDiagnostics = false;

  bool _busy = false;
  bool _sessionActive = false;
  bool _muted = false;
  double _gain = 1.0;
  String? _lastError;
  String? _lastChatMessageId;
  String _lastChatPreview = '';
  ScoutLineHealthState _bridgeLineHealthState = ScoutLineHealthState.offline;
  String? _lastPairingStatus;
  String? _lastPairingStatusUx;
  String _sessionStatusUx = 'No active session';
  final List<ScoutContact> _contacts = <ScoutContact>[];
  final List<ScoutThreadSummary> _threads = <ScoutThreadSummary>[];
  final Map<String, List<ScoutMessage>> _messagesByThread =
      <String, List<ScoutMessage>>{};
  final List<ScoutPairedDevice> _pairedDevices = <ScoutPairedDevice>[];
  final List<ScoutSessionRecord> _sessionHistory = <ScoutSessionRecord>[];
  int? _activeSessionRecordIndex;

  bool get busy => _busy;
  bool get sessionActive => _sessionActive;
  bool get muted => _muted;
  double get gain => _gain;
  String? get lastError => _lastError;
  String? get lastChatMessageId => _lastChatMessageId;
  String get lastChatPreview => _lastChatPreview;
  String? get lastPairingStatus => _lastPairingStatus;
  String get pairingStatusUx =>
      _lastPairingStatusUx ?? _pairingStatusToUx(_lastPairingStatus);
  String get sessionStatusUx => _sessionStatusUx;
  String? get activeContactId => _activeContactId;
  String get activeConversationId => _activeThreadId;
  String get deviceLabel => _deviceLabel;
  String get themePreset => _themePreset;
  bool get showDiagnostics => _showDiagnostics;
  ScoutContact? get activeContact => _findContactById(_activeContactId);
  List<ScoutContact> get contacts => List<ScoutContact>.unmodifiable(_contacts);
  List<ScoutThreadSummary> get threads =>
      List<ScoutThreadSummary>.unmodifiable(_threads);
  List<ScoutPairedDevice> get pairedDevices =>
      List<ScoutPairedDevice>.unmodifiable(_pairedDevices);
  List<ScoutSessionRecord> get sessionHistory =>
      List<ScoutSessionRecord>.unmodifiable(_sessionHistory);
  ForegroundServiceSnapshot get serviceSnapshot =>
      _foregroundService.snapshot();
  IosKeepaliveSnapshot? get iosKeepaliveSnapshot =>
      _iosKeepaliveManager?.snapshot();
  ResyncSnapshot get resyncSnapshot => _resyncManager.snapshot();
  VolatileCacheSnapshot get volatileCacheSnapshot => _volatileCache.snapshot();
  bool get memoryPressureActive => _volatileCache.memoryPressureActive;
  List<LineHealthTelemetryEvent> get lineHealthTelemetryEvents =>
      _lineHealthTelemetry.snapshot();

  List<ScoutMessage> messagesForConversation(String conversationId) {
    return List<ScoutMessage>.unmodifiable(
      _messagesByThread[conversationId.trim()] ?? const <ScoutMessage>[],
    );
  }

  ScoutThreadSummary? threadForContact(String contactId) {
    final String normalized = contactId.trim();
    if (normalized.isEmpty) {
      return null;
    }
    for (final ScoutThreadSummary thread in _threads) {
      if (thread.contactId == normalized) {
        return thread;
      }
    }
    return null;
  }

  String conversationIdForContact(String contactId) {
    final ScoutThreadSummary? summary = threadForContact(contactId);
    if (summary != null) {
      return summary.conversationId;
    }
    final String normalized = contactId.trim();
    if (normalized.isEmpty) {
      return 'conversation-main';
    }
    return 'conversation-$normalized';
  }

  String displayNameForContact(String? contactId) {
    if (contactId == null || contactId.trim().isEmpty) {
      return 'Unknown contact';
    }
    final ScoutContact? contact = _findContactById(contactId);
    if (contact != null) {
      return contact.displayName;
    }
    return contactId.trim();
  }

  String get lineHealthUxLabel {
    return switch (lineHealthState) {
      ScoutLineHealthState.online => 'Connected',
      ScoutLineHealthState.degraded => 'Limited connectivity',
      ScoutLineHealthState.offline => 'Disconnected',
      ScoutLineHealthState.suspendedByOs => 'Paused by device',
      ScoutLineHealthState.resyncPending => 'Syncing',
    };
  }

  String get foregroundServiceUxLabel {
    return switch (serviceSnapshot.state) {
      ForegroundServiceState.running => 'Background service on',
      ForegroundServiceState.starting => 'Starting background service',
      ForegroundServiceState.degraded => 'Background service degraded',
      ForegroundServiceState.reconnecting => 'Reconnecting service',
      ForegroundServiceState.stopped => 'Background service off',
    };
  }

  ScoutLineHealthState get lineHealthState {
    final IosKeepaliveSnapshot? ios = _iosKeepaliveManager?.snapshot();
    if (ios != null) {
      if (ios.state == IosKeepaliveState.suspendedByOs) {
        return ScoutLineHealthState.suspendedByOs;
      }
      if (ios.state == IosKeepaliveState.reconnectRequired) {
        return ScoutLineHealthState.resyncPending;
      }
    }
    final ResyncState resyncState = _resyncManager.state;
    if (resyncState == ResyncState.pending || resyncState == ResyncState.syncing) {
      return ScoutLineHealthState.resyncPending;
    }
    if (ios != null) {
      if (ios.state == IosKeepaliveState.degraded) {
        return ScoutLineHealthState.degraded;
      }
      if (ios.state == IosKeepaliveState.starting ||
          ios.state == IosKeepaliveState.active) {
        return ScoutLineHealthState.online;
      }
    }

    final ForegroundServiceSnapshot service = _foregroundService.snapshot();
    if (service.state == ForegroundServiceState.stopped) {
      return _bridgeLineHealthState;
    }
    final ScoutLineHealthState serviceState =
        _lineHealthFromService(service.lineHealth);
    return _combineLineHealth(_bridgeLineHealthState, serviceState);
  }

  @override
  void dispose() {
    _disposed = true;
    _lineHealthSyncPending = false;
    _serviceMonitorTimer?.cancel();
    _serviceMonitorTimer = null;
    _resyncRetryTimer?.cancel();
    _resyncRetryTimer = null;
    _foregroundService.removeListener(_onForegroundServiceUpdate);
    _iosKeepaliveManager?.removeListener(_onIosKeepaliveUpdate);
    _resyncManager.removeListener(_onResyncUpdate);
    unawaited(_androidEventSubscription?.cancel() ?? Future<void>.value());
    unawaited(_iosEventSubscription?.cancel() ?? Future<void>.value());
    if (_bridgeApi is ClosableScoutFrbBridgeApi) {
      unawaited((_bridgeApi as ClosableScoutFrbBridgeApi).close());
    }
    _volatileCache.clear();
    super.dispose();
  }

  Future<void> bootstrap({
    required String citadelSessionId,
    required String deviceId,
  }) async {
    await _runGuarded(() async {
      final ScoutBridgeEvent event = await _bridgeApi.dispatch(
        ScoutBridgeCommand.bootstrap(
          citadelSessionId: citadelSessionId,
          deviceId: deviceId,
        ),
      );
      _volatileCache.putText(
        key: 'citadel_session_id',
        value: citadelSessionId.trim(),
        ttl: const Duration(minutes: 20),
      );
      _volatileCache.putText(
        key: 'device_id',
        value: deviceId.trim(),
        ttl: const Duration(minutes: 20),
      );
      _applyEvent(event);
      await _refreshCollectionsUnsafe(includeActiveThread: true);
    });
  }

  Future<void> refreshProductData() async {
    await _runGuarded(() async {
      await _refreshCollectionsUnsafe(includeActiveThread: true);
    });
  }

  Future<void> refreshContacts() async {
    await _runGuarded(() async {
      final ScoutBridgeEvent event = await _bridgeApi.dispatch(
        ScoutBridgeCommand.listContacts(),
      );
      _applyEvent(event);
    });
  }

  Future<void> refreshThreads() async {
    await _runGuarded(() async {
      final ScoutBridgeEvent event = await _bridgeApi.dispatch(
        ScoutBridgeCommand.listThreads(),
      );
      _applyEvent(event);
    });
  }

  Future<void> refreshPairedDevices() async {
    await _runGuarded(() async {
      final ScoutBridgeEvent event = await _bridgeApi.dispatch(
        ScoutBridgeCommand.listPairedDevices(),
      );
      _applyEvent(event);
    });
  }

  Future<void> upsertContact({
    required String contactId,
    required String displayName,
    String notePreview = '',
    bool online = false,
  }) async {
    await _runGuarded(() async {
      final ScoutBridgeEvent event = await _bridgeApi.dispatch(
        ScoutBridgeCommand.upsertContact(
          contactId: contactId,
          displayName: displayName,
          notePreview: notePreview,
          online: online,
        ),
      );
      _applyEvent(event);
      final ScoutBridgeEvent threadEvent = await _bridgeApi.dispatch(
        ScoutBridgeCommand.listThreads(),
      );
      _applyEvent(threadEvent);
    });
  }

  Future<void> openConversation({
    required String contactId,
    required String conversationId,
  }) async {
    await _runGuarded(() async {
      final String normalizedContact = contactId.trim();
      final String normalizedThread = conversationId.trim();
      if (normalizedThread.isNotEmpty) {
        _activeThreadId = normalizedThread;
      }
      if (normalizedContact.isNotEmpty) {
        _activeContactId = normalizedContact;
      }
      final ScoutBridgeEvent event = await _bridgeApi.dispatch(
        ScoutBridgeCommand.loadThread(conversationId: _activeThreadId),
      );
      _applyEvent(event);
      _sessionStatusUx = _sessionActive
          ? _sessionStatusUx
          : 'Ready to start a voice session';
    });
  }

  Future<void> openSessionWithContact({
    required String contactId,
    required String conversationId,
  }) async {
    await _runGuarded(() async {
      final String normalizedContact = contactId.trim();
      final String normalizedThread = conversationId.trim();
      if (normalizedThread.isNotEmpty) {
        _activeThreadId = normalizedThread;
      }
      if (normalizedContact.isNotEmpty) {
        _activeContactId = normalizedContact;
      }
      final ScoutBridgeEvent event = await _bridgeApi.dispatch(
        ScoutBridgeCommand.openSessionWithContact(
          contactId: normalizedContact,
          conversationId: normalizedThread,
        ),
      );
      _applyEvent(event);
      _recordSessionStart(
        conversationId: _activeThreadId,
        contactId: _activeContactId ?? normalizedContact,
      );
      await _startIosKeepaliveIfConfigured();
    });
  }

  Future<void> startSession({required String conversationId}) async {
    await _runGuarded(() async {
      final String normalizedThreadId = conversationId.trim();
      if (normalizedThreadId.isNotEmpty) {
        _activeThreadId = normalizedThreadId;
      }
      final ScoutBridgeEvent event = await _bridgeApi.dispatch(
        ScoutBridgeCommand.startSession(conversationId: conversationId),
      );
      _applyEvent(event);
      _recordSessionStart(
        conversationId: _activeThreadId,
        contactId: _activeContactId ?? _contactIdFromConversation(_activeThreadId),
      );
      await _startIosKeepaliveIfConfigured();
    });
  }

  Future<void> stopSession({String reason = 'user_request'}) async {
    await _runGuarded(() async {
      final ScoutBridgeEvent event = await _bridgeApi.dispatch(
        ScoutBridgeCommand.stopSession(reason: reason),
      );
      _applyEvent(event);
      _recordSessionEnd();
      await stopIosKeepalive();
    });
  }

  Future<void> setMuted(bool muted) async {
    await _runGuarded(() async {
      final ScoutBridgeEvent event = await _bridgeApi.dispatch(
        ScoutBridgeCommand.setMute(muted: muted),
      );
      _applyEvent(event);
    });
  }

  Future<void> setGain(double gain) async {
    await _runGuarded(() async {
      final ScoutBridgeEvent event = await _bridgeApi.dispatch(
        ScoutBridgeCommand.setGain(gain: gain),
      );
      _applyEvent(event);
    });
  }

  Future<void> sendChatText({
    required String conversationId,
    required String text,
  }) async {
    await _runGuarded(() async {
      final String normalizedThread = conversationId.trim();
      if (normalizedThread.isNotEmpty) {
        _activeThreadId = normalizedThread;
      }
      final ScoutBridgeEvent event = await _bridgeApi.dispatch(
        ScoutBridgeCommand.sendChatText(
          conversationId: conversationId,
          text: text,
        ),
      );
      _applyEvent(event);
      await _loadThreadUnsafe(_activeThreadId);
    });
  }

  Future<void> syncCitadelState({
    required ScoutLineHealthState lineHealthState,
    required bool tunnelHealthy,
  }) async {
    await _runGuarded(() async {
      final ScoutBridgeEvent event = await _bridgeApi.dispatch(
        ScoutBridgeCommand.syncCitadelState(
          lineHealth: _lineHealthToWire(lineHealthState),
          tunnelHealthy: tunnelHealthy,
        ),
      );
      _applyEvent(event);
      if (event.isOk) {
        _lastSyncedLineHealthState = lineHealthState;
        _lastSyncedTunnelHealthy = tunnelHealthy;
        _recordLineHealth(lineHealthState, source: 'manual_sync');
      }
    });
  }

  Future<void> refreshLineHealth() async {
    await _runGuarded(() async {
      final ScoutBridgeEvent event = await _bridgeApi.dispatch(
        ScoutBridgeCommand.lineHealthSnapshot(),
      );
      _applyEvent(event);
    });
  }

  Future<void> consumePairTicket(PairTicket ticket) async {
    await _runGuarded(() async {
      if (ticket.isExpired()) {
        throw StateError('ticket expired');
      }
      final String deviceId =
          _volatileCache.getText('device_id')?.trim() ?? 'scout-device';
      if (deviceId.isEmpty) {
        throw StateError('device id unavailable for pairing ticket consume');
      }
      final ScoutBridgeEvent event = await _bridgeApi.dispatch(
        ScoutBridgeCommand.consumePairTicket(
          ticketId: ticket.ticketId,
          ticketCode: ticket.ticketCode,
          deviceId: deviceId,
          pakeContext: ticket.pakeContext,
          fingerprint: ticket.fingerprint,
          expiresAtUnixSeconds: ticket.expiresAtUnixSeconds,
          relayHint: ticket.relayHint,
        ),
      );
      _applyEvent(event);
      if (event.isOk) {
        _volatileCache.putText(
          key: 'pair_ticket_id',
          value: ticket.ticketId,
          ttl: const Duration(minutes: 10),
        );
        _volatileCache.putText(
          key: 'pair_fingerprint',
          value: ticket.fingerprint,
          ttl: const Duration(minutes: 10),
        );
        await _refreshCollectionsUnsafe(includeActiveThread: false);
      }
    });
  }

  void setDeviceLabel(String label) {
    final String normalized = label.trim();
    if (normalized.isEmpty || normalized == _deviceLabel) {
      return;
    }
    _deviceLabel = normalized;
    _notifyIfActive();
  }

  void setThemePreset(String themeName) {
    final String normalized = themeName.trim();
    if (normalized.isEmpty || normalized == _themePreset) {
      return;
    }
    _themePreset = normalized;
    _notifyIfActive();
  }

  void setDiagnosticsVisible(bool visible) {
    if (_showDiagnostics == visible) {
      return;
    }
    _showDiagnostics = visible;
    _notifyIfActive();
  }

  void cacheSensitiveSeed(Uint8List seedBytes,
      {Duration ttl = const Duration(minutes: 5)}) {
    _volatileCache.putBytes(
      key: 'sensitive_seed',
      value: seedBytes,
      ttl: ttl,
      sensitive: true,
    );
    notifyListeners();
  }

  void setMemoryPressureActive(bool active) {
    _volatileCache.setMemoryPressureActive(active);
    if (active && _sessionActive) {
      _sessionActive = false;
    }
    notifyListeners();
  }

  void purgeExpiredVolatileState() {
    _volatileCache.purgeExpired();
    notifyListeners();
  }

  Future<void> startForegroundService() async {
    final AndroidForegroundServiceClient? bridge = _androidForegroundBridge;
    if (bridge != null) {
      await bridge.startForegroundService();
    }
    _foregroundService.start();
    _ensureServiceMonitorTimer();
    _scheduleAutoLineHealthSync();
    _notifyIfActive();
  }

  Future<void> stopForegroundService() async {
    final AndroidForegroundServiceClient? bridge = _androidForegroundBridge;
    if (bridge != null) {
      await bridge.stopForegroundService();
    }
    _foregroundService.stop();
    _serviceMonitorTimer?.cancel();
    _serviceMonitorTimer = null;
    _lastReconnectRestartAttempt = 0;
    _scheduleAutoLineHealthSync();
    _notifyIfActive();
  }

  Future<void> startIosKeepalive() async {
    await _runGuarded(_startIosKeepaliveIfConfigured);
  }

  Future<void> stopIosKeepalive() async {
    final IosKeepaliveClient? bridge = _iosKeepaliveBridge;
    if (bridge != null) {
      await bridge.stopSilentKeepalive();
    }
    _iosKeepaliveManager?.stop();
  }

  void serviceHeartbeat() {
    _foregroundService.recordHeartbeat();
    _notifyIfActive();
  }

  void serviceTick() {
    _foregroundService.tick();
    _notifyIfActive();
  }

  void markServiceTransportFailure(String reason) {
    _foregroundService.markTransportFailure(reason);
    _notifyIfActive();
  }

  Future<void> runResyncNow({String? threadId}) async {
    final String resolvedThreadId =
        (threadId ?? _activeThreadId).trim().isEmpty ? 'conversation-main' : (threadId ?? _activeThreadId).trim();
    final Future<void>? inFlight = _resyncRunFuture;
    if (inFlight != null) {
      await inFlight;
      return;
    }
    await _runResyncFlow(threadId: resolvedThreadId);
  }

  Future<void> _runGuarded(Future<void> Function() callback) async {
    if (_busy) {
      return;
    }
    _busy = true;
    _lastError = null;
    _notifyIfActive();

    try {
      await callback();
    } catch (error) {
      _lastError = error.toString();
    } finally {
      _busy = false;
      _onLineHealthEvaluated();
      _scheduleAutoLineHealthSync();
      _scheduleAutoResync();
      _notifyIfActive();
    }
  }

  void _applyEvent(ScoutBridgeEvent event) {
    if (!event.isOk) {
      _lastError = 'bridge rejected command: ${event.data}';
      return;
    }
    final Object? sessionActive = event.data['session_active'];
    if (sessionActive is bool) {
      _sessionActive = sessionActive;
    }

    final Object? muted = event.data['muted'];
    if (muted is bool) {
      _muted = muted;
    }

    final Object? gain = event.data['gain'];
    if (gain is num) {
      _gain = gain.toDouble();
    }

    final Object? lineHealthUx = event.data['line_health_ux'];
    final Object? lineHealth = lineHealthUx is String
        ? lineHealthUx
        : event.data['line_health'];
    if (lineHealth is String) {
      ScoutLineHealthState nextState = _lineHealthFromWire(lineHealth);
      if (event.data['suspended_by_os'] == true) {
        nextState = ScoutLineHealthState.suspendedByOs;
      } else if (event.data['resync_pending'] == true) {
        nextState = ScoutLineHealthState.resyncPending;
      }
      if (nextState != _bridgeLineHealthState) {
        _bridgeLineHealthState = nextState;
        _recordLineHealth(nextState, source: 'bridge_event');
      } else {
        _bridgeLineHealthState = nextState;
      }
      _onLineHealthEvaluated();
      _scheduleAutoLineHealthSync();
      _scheduleAutoResync();
    }

    final Object? messageId = event.data['message_id'];
    if (messageId is String) {
      _lastChatMessageId = messageId;
    }

    final Object? chatPreview = event.data['chat_preview'];
    if (chatPreview is String) {
      _lastChatPreview = chatPreview;
    }

    final Object? pairingStatus = event.data['pairing_status'];
    if (pairingStatus is String) {
      _lastPairingStatus = pairingStatus;
    }
    final Object? pairingStatusUx = event.data['pairing_status_ux'];
    if (pairingStatusUx is String && pairingStatusUx.trim().isNotEmpty) {
      _lastPairingStatusUx = pairingStatusUx.trim();
    }

    final Object? sessionStatusUx = event.data['session_status_ux'];
    if (sessionStatusUx is String && sessionStatusUx.trim().isNotEmpty) {
      _sessionStatusUx = sessionStatusUx.trim();
    } else {
      _sessionStatusUx = _sessionStatusFromState(_sessionActive);
    }

    final Object? activeContactId = event.data['active_contact_id'];
    if (activeContactId is String && activeContactId.trim().isNotEmpty) {
      _activeContactId = activeContactId.trim();
    }

    final Object? threadId = event.data['thread_id'];
    if (threadId is String && threadId.trim().isNotEmpty) {
      _activeThreadId = threadId.trim();
    }

    _replaceContacts(event.data['contacts']);
    _replaceThreads(event.data['threads']);
    _replacePairedDevices(event.data['paired_devices']);
    _replaceMessagesForThread(
      event.data['thread_id'] as String? ?? _activeThreadId,
      event.data['messages'],
    );

    if (_sessionActive) {
      _recordSessionStart(
        conversationId: _activeThreadId,
        contactId: _activeContactId ?? _contactIdFromConversation(_activeThreadId),
      );
    } else {
      _recordSessionEnd();
    }
  }

  Future<void> _refreshCollectionsUnsafe({required bool includeActiveThread}) async {
    final ScoutBridgeEvent contactsEvent = await _bridgeApi.dispatch(
      ScoutBridgeCommand.listContacts(),
    );
    _applyEvent(contactsEvent);

    final ScoutBridgeEvent threadsEvent = await _bridgeApi.dispatch(
      ScoutBridgeCommand.listThreads(),
    );
    _applyEvent(threadsEvent);

    final ScoutBridgeEvent pairedEvent = await _bridgeApi.dispatch(
      ScoutBridgeCommand.listPairedDevices(),
    );
    _applyEvent(pairedEvent);

    if (includeActiveThread) {
      await _loadThreadUnsafe(_activeThreadId);
    }
  }

  Future<void> _loadThreadUnsafe(String conversationId) async {
    final String normalizedThread = conversationId.trim();
    if (normalizedThread.isEmpty) {
      return;
    }
    final ScoutBridgeEvent threadEvent = await _bridgeApi.dispatch(
      ScoutBridgeCommand.loadThread(conversationId: normalizedThread),
    );
    _applyEvent(threadEvent);
  }

  void _replaceContacts(Object? rawContacts) {
    if (rawContacts is! List<Object?>) {
      return;
    }
    final List<ScoutContact> next = <ScoutContact>[];
    for (final Object? item in rawContacts) {
      if (item is! Map<Object?, Object?>) {
        continue;
      }
      final ScoutContact parsed = ScoutContact.fromMap(_stringKeyedMap(item));
      if (parsed.contactId.isEmpty || parsed.displayName.isEmpty) {
        continue;
      }
      next.add(parsed);
    }
    _contacts
      ..clear()
      ..addAll(next);
  }

  void _replaceThreads(Object? rawThreads) {
    if (rawThreads is! List<Object?>) {
      return;
    }
    final List<ScoutThreadSummary> next = <ScoutThreadSummary>[];
    for (final Object? item in rawThreads) {
      if (item is! Map<Object?, Object?>) {
        continue;
      }
      final ScoutThreadSummary parsed =
          ScoutThreadSummary.fromMap(_stringKeyedMap(item));
      if (parsed.conversationId.isEmpty) {
        continue;
      }
      next.add(parsed);
    }
    _threads
      ..clear()
      ..addAll(next);
  }

  void _replaceMessagesForThread(String conversationId, Object? rawMessages) {
    if (rawMessages is! List<Object?>) {
      return;
    }
    final String normalizedThread = conversationId.trim();
    if (normalizedThread.isEmpty) {
      return;
    }
    final List<ScoutMessage> next = <ScoutMessage>[];
    for (final Object? item in rawMessages) {
      if (item is! Map<Object?, Object?>) {
        continue;
      }
      final ScoutMessage parsed = ScoutMessage.fromMap(_stringKeyedMap(item));
      if (parsed.messageId.isEmpty) {
        continue;
      }
      next.add(parsed);
    }
    _messagesByThread[normalizedThread] = next;
  }

  void _replacePairedDevices(Object? rawDevices) {
    if (rawDevices is! List<Object?>) {
      return;
    }
    final List<ScoutPairedDevice> next = <ScoutPairedDevice>[];
    for (final Object? item in rawDevices) {
      if (item is! Map<Object?, Object?>) {
        continue;
      }
      final ScoutPairedDevice parsed =
          ScoutPairedDevice.fromMap(_stringKeyedMap(item));
      if (parsed.deviceId.isEmpty) {
        continue;
      }
      next.add(parsed);
    }
    _pairedDevices
      ..clear()
      ..addAll(next);
  }

  ScoutContact? _findContactById(String? contactId) {
    if (contactId == null || contactId.trim().isEmpty) {
      return null;
    }
    for (final ScoutContact contact in _contacts) {
      if (contact.contactId == contactId.trim()) {
        return contact;
      }
    }
    return null;
  }

  String _contactIdFromConversation(String conversationId) {
    final String normalized = conversationId.trim();
    if (normalized.isEmpty) {
      return 'contact-primary';
    }
    for (final ScoutThreadSummary thread in _threads) {
      if (thread.conversationId == normalized && thread.contactId.isNotEmpty) {
        return thread.contactId;
      }
    }
    if (normalized.startsWith('conversation-')) {
      final String suffix = normalized.substring('conversation-'.length);
      if (suffix.isNotEmpty) {
        return suffix;
      }
    }
    return 'contact-primary';
  }

  void _recordSessionStart({
    required String conversationId,
    required String contactId,
  }) {
    final String normalizedThread = conversationId.trim();
    final String normalizedContact = contactId.trim().isEmpty
        ? _contactIdFromConversation(normalizedThread)
        : contactId.trim();
    if (normalizedThread.isEmpty || normalizedContact.isEmpty) {
      return;
    }
    if (_activeSessionRecordIndex case final int activeIdx?) {
      if (activeIdx >= 0 && activeIdx < _sessionHistory.length) {
        final ScoutSessionRecord active = _sessionHistory[activeIdx];
        if (active.endedAtUnix == null &&
            active.conversationId == normalizedThread &&
            active.contactId == normalizedContact) {
          return;
        }
      }
      _recordSessionEnd();
    }
    final ScoutSessionRecord next = ScoutSessionRecord(
      conversationId: normalizedThread,
      contactId: normalizedContact,
      startedAtUnix: DateTime.now().millisecondsSinceEpoch ~/ 1000,
    );
    _sessionHistory.add(next);
    _activeSessionRecordIndex = _sessionHistory.length - 1;
  }

  void _recordSessionEnd() {
    if (_activeSessionRecordIndex case final int activeIdx?) {
      if (activeIdx >= 0 && activeIdx < _sessionHistory.length) {
        final ScoutSessionRecord active = _sessionHistory[activeIdx];
        if (active.endedAtUnix == null) {
          _sessionHistory[activeIdx] = ScoutSessionRecord(
            conversationId: active.conversationId,
            contactId: active.contactId,
            startedAtUnix: active.startedAtUnix,
            endedAtUnix: DateTime.now().millisecondsSinceEpoch ~/ 1000,
          );
        }
      }
    }
    _activeSessionRecordIndex = null;
  }

  Map<String, Object?> _stringKeyedMap(Map<Object?, Object?> raw) {
    final Map<String, Object?> normalized = <String, Object?>{};
    for (final MapEntry<Object?, Object?> entry in raw.entries) {
      if (entry.key is String) {
        normalized[entry.key as String] = entry.value;
      }
    }
    return normalized;
  }

  void _onForegroundServiceUpdate() {
    _maybeManageServiceMonitorLoop();
    final ForegroundServiceSnapshot snapshot = _foregroundService.snapshot();
    _recordLineHealth(
      _lineHealthFromService(snapshot.lineHealth),
      source: 'foreground_service',
    );
    _onLineHealthEvaluated();
    _scheduleAutoLineHealthSync();
    _scheduleAutoResync();
    unawaited(_maybeRequestAndroidReconnect(snapshot));
    _notifyIfActive();
  }

  void _handleAndroidForegroundEvent(AndroidForegroundServiceEvent event) {
    switch (event.event) {
      case 'heartbeat':
        _foregroundService.recordHeartbeat(
          at: DateTime.fromMillisecondsSinceEpoch(event.timestampUnixMs),
        );
        break;
      case 'service_started':
        _foregroundService.start();
        break;
      case 'service_stopped':
        _foregroundService.stop();
        break;
      case 'transport_failure':
        _foregroundService.markTransportFailure(
          'android_transport_failure',
          at: DateTime.fromMillisecondsSinceEpoch(event.timestampUnixMs),
        );
        break;
      default:
        _lastError = 'unknown android foreground event `${event.event}`';
        break;
    }
    _onLineHealthEvaluated();
    _scheduleAutoLineHealthSync();
    _scheduleAutoResync();
    _notifyIfActive();
  }

  void _handleIosKeepaliveEvent(IosKeepaliveEvent event) {
    final IosKeepaliveManager? manager = _iosKeepaliveManager;
    if (manager == null) {
      return;
    }
    manager.reportBatteryDrainPercentPerHour(event.batteryDrainPercentPerHour);
    switch (event.event) {
      case 'heartbeat':
        manager.recordHeartbeat(
          at: DateTime.fromMillisecondsSinceEpoch(event.timestampUnixMs),
        );
        break;
      case 'app_backgrounded':
        manager.markBackgrounded();
        break;
      case 'app_foregrounded':
        manager.markForegrounded();
        break;
      case 'os_suspended':
        manager.markSuspendedByOs();
        break;
      case 'keepalive_terminated':
        manager.markKeepaliveTerminatedByOs();
        break;
      case 'transport_recovered':
        manager.markTransportRecovered();
        break;
      default:
        _lastError = 'unknown ios keepalive event `${event.event}`';
        break;
    }
    _onLineHealthEvaluated();
    _scheduleAutoLineHealthSync();
    _scheduleAutoResync();
    _notifyIfActive();
  }

  void _onIosKeepaliveUpdate() {
    final IosKeepaliveSnapshot? snapshot = _iosKeepaliveManager?.snapshot();
    if (snapshot != null) {
      if (snapshot.batteryBudgetExceeded) {
        _lastError = 'ios keepalive battery budget exceeded';
      }
      if (snapshot.state == IosKeepaliveState.reconnectRequired) {
        _resyncManager.markTransportOnline(threadIds: <String>[_activeThreadId]);
      }
    }
    _onLineHealthEvaluated();
    _scheduleAutoLineHealthSync();
    _scheduleAutoResync();
    _notifyIfActive();
  }

  void _onResyncUpdate() {
    _onLineHealthEvaluated();
    _scheduleAutoLineHealthSync();
    _scheduleAutoResync();
    _notifyIfActive();
  }

  Future<void> _startIosKeepaliveIfConfigured() async {
    final IosKeepaliveManager? manager = _iosKeepaliveManager;
    if (manager == null) {
      return;
    }
    final IosKeepaliveClient? bridge = _iosKeepaliveBridge;
    if (bridge != null) {
      await bridge.startSilentKeepalive();
    }
    manager.start();
  }

  List<Map<String, Object?>> exportLineHealthTelemetry() {
    return _lineHealthTelemetry.toJsonList();
  }

  String exportLineHealthTelemetryJson({bool pretty = false}) {
    return _lineHealthTelemetry.toJsonString(pretty: pretty);
  }

  void _recordLineHealth(ScoutLineHealthState state, {required String source}) {
    if (_lastRecordedLineHealthState == state) {
      return;
    }
    _lastRecordedLineHealthState = state;
    _lineHealthTelemetry.record(
      state: _lineHealthToWire(state),
      source: source,
    );
  }

  void _onLineHealthEvaluated() {
    final ScoutLineHealthState currentState = lineHealthState;
    final ScoutLineHealthState? previousState = _lastEvaluatedLineHealthState;
    _lastEvaluatedLineHealthState = currentState;
    if (previousState == currentState) {
      return;
    }
    _recordLineHealth(currentState, source: 'line_health_transition');

    if (currentState == ScoutLineHealthState.offline ||
        currentState == ScoutLineHealthState.suspendedByOs) {
      _resyncManager.markTransportOffline();
      return;
    }
    if (currentState == ScoutLineHealthState.resyncPending ||
        previousState == ScoutLineHealthState.offline ||
        previousState == ScoutLineHealthState.suspendedByOs) {
      _resyncManager.markTransportOnline(threadIds: <String>[_activeThreadId]);
    }
  }

  void _maybeManageServiceMonitorLoop() {
    if (_foregroundService.state == ForegroundServiceState.stopped) {
      _serviceMonitorTimer?.cancel();
      _serviceMonitorTimer = null;
      return;
    }
    _ensureServiceMonitorTimer();
  }

  void _ensureServiceMonitorTimer() {
    if (_serviceMonitorInterval <= Duration.zero) {
      return;
    }
    if (_serviceMonitorTimer != null) {
      return;
    }
    _serviceMonitorTimer =
        Timer.periodic(_serviceMonitorInterval, (Timer timer) {
      if (_disposed) {
        timer.cancel();
        return;
      }
      if (_foregroundService.state == ForegroundServiceState.stopped) {
        timer.cancel();
        _serviceMonitorTimer = null;
        return;
      }
      _foregroundService.tick();
    });
  }

  Future<void> _maybeRequestAndroidReconnect(
      ForegroundServiceSnapshot snapshot) async {
    final AndroidForegroundServiceClient? bridge = _androidForegroundBridge;
    if (bridge == null) {
      return;
    }
    if (snapshot.state != ForegroundServiceState.reconnecting) {
      return;
    }
    if (snapshot.reconnectAttempts <= _lastReconnectRestartAttempt) {
      return;
    }
    _lastReconnectRestartAttempt = snapshot.reconnectAttempts;
    try {
      await bridge.startForegroundService();
    } catch (error) {
      _lastError = 'android reconnect restart failed: $error';
      _notifyIfActive();
    }
  }

  void _scheduleAutoLineHealthSync() {
    if (!_autoSyncLineHealthToCitadel || _disposed) {
      return;
    }
    _lineHealthSyncPending = true;
    if (_lineHealthSyncInFlight || _busy) {
      return;
    }
    unawaited(_flushAutoLineHealthSync());
  }

  Future<void> _flushAutoLineHealthSync() async {
    if (_lineHealthSyncInFlight || _disposed) {
      return;
    }
    _lineHealthSyncInFlight = true;
    try {
      while (_lineHealthSyncPending && !_busy && !_disposed) {
        _lineHealthSyncPending = false;
        final ScoutLineHealthState desiredState = _lineHealthForCitadelSync();
        final bool tunnelHealthy = desiredState == ScoutLineHealthState.online ||
            desiredState == ScoutLineHealthState.degraded;
        if (_lastSyncedLineHealthState == desiredState &&
            _lastSyncedTunnelHealthy == tunnelHealthy) {
          continue;
        }
        final ScoutBridgeEvent event = await _bridgeApi.dispatch(
          ScoutBridgeCommand.syncCitadelState(
            lineHealth: _lineHealthToWire(desiredState),
            tunnelHealthy: tunnelHealthy,
          ),
        );
        _applyEvent(event);
        if (event.isOk) {
          _lastSyncedLineHealthState = desiredState;
          _lastSyncedTunnelHealthy = tunnelHealthy;
          _recordLineHealth(desiredState, source: 'auto_sync');
        } else {
          _lastError = 'bridge rejected line-health sync: ${event.data}';
          break;
        }
      }
    } catch (error) {
      _lastError = 'line-health sync failed: $error';
    } finally {
      _lineHealthSyncInFlight = false;
      _notifyIfActive();
      if (_lineHealthSyncPending && !_busy && !_disposed) {
        unawaited(_flushAutoLineHealthSync());
      }
    }
  }

  void _scheduleAutoResync() {
    if (!_autoResync || _disposed || _busy) {
      return;
    }
    if (_resyncInFlight) {
      return;
    }
    if (_resyncManager.state == ResyncState.pending &&
        _resyncManager.shouldRetryNow()) {
      unawaited(_runResyncFlow(threadId: _activeThreadId));
      return;
    }
    _scheduleResyncRetryTimer();
  }

  void _scheduleResyncRetryTimer() {
    _resyncRetryTimer?.cancel();
    _resyncRetryTimer = null;
    final ResyncSnapshot snapshot = _resyncManager.snapshot();
    final DateTime? retryAt = snapshot.nextRetryAt;
    if (retryAt == null) {
      return;
    }
    final Duration delay = retryAt.difference(DateTime.now());
    final Duration bounded = delay.isNegative ? Duration.zero : delay;
    _resyncRetryTimer = Timer(bounded, () {
      if (_disposed) {
        return;
      }
      _scheduleAutoResync();
    });
  }

  Future<void> _runResyncFlow({required String threadId}) async {
    if (_disposed) {
      return;
    }
    if (_resyncInFlight) {
      final Future<void>? inFlight = _resyncRunFuture;
      if (inFlight != null) {
        await inFlight;
      }
      return;
    }
    final String normalizedThreadId = threadId.trim();
    if (normalizedThreadId.isEmpty) {
      return;
    }
    final Completer<void> completion = Completer<void>();
    _resyncRunFuture = completion.future;
    _resyncInFlight = true;
    _resyncManager.beginSync();
    try {
      final int checkpoint = _resyncManager.checkpointForThread(normalizedThreadId);
      final ScoutBridgeEvent pullEvent = await _bridgeApi.dispatch(
        ScoutBridgeCommand.syncPullEvents(
          threadId: normalizedThreadId,
          fromSequenceId: checkpoint + 1,
          maxEvents: 128,
        ),
      );
      if (!pullEvent.isOk) {
        throw StateError('sync.pull_events rejected: ${pullEvent.data}');
      }
      final List<ResyncEventRecord> records = _parseResyncEvents(
        threadId: normalizedThreadId,
        raw: pullEvent.data['sync_events'],
      );
      _resyncManager.applyEvents(threadId: normalizedThreadId, events: records);
      final int nextCheckpoint = _resyncManager.checkpointForThread(normalizedThreadId);
      final String resolvedDeviceId =
          _volatileCache.getText('device_id')?.trim() ?? 'scout-device';
      final ScoutBridgeEvent ackEvent = await _bridgeApi.dispatch(
        ScoutBridgeCommand.syncAckCheckpoint(
          deviceId: resolvedDeviceId,
          threadId: normalizedThreadId,
          sequenceId: nextCheckpoint,
        ),
      );
      if (!ackEvent.isOk) {
        throw StateError('sync.ack_checkpoint rejected: ${ackEvent.data}');
      }
      final bool hasMore = pullEvent.data['has_more'] == true;
      if (hasMore) {
        _resyncManager.markTransportOnline(threadIds: <String>[normalizedThreadId]);
      } else {
        _resyncManager.markConverged();
      }
    } catch (error) {
      _resyncManager.markSyncFailed(error.toString());
      _lastError = 'resync failed: $error';
      _scheduleResyncRetryTimer();
    } finally {
      _resyncInFlight = false;
      if (!completion.isCompleted) {
        completion.complete();
      }
      _resyncRunFuture = null;
      _notifyIfActive();
      if (_autoResync &&
          !_disposed &&
          _resyncManager.state == ResyncState.pending &&
          _resyncManager.shouldRetryNow()) {
        unawaited(_runResyncFlow(threadId: normalizedThreadId));
      }
    }
  }

  List<ResyncEventRecord> _parseResyncEvents({
    required String threadId,
    required Object? raw,
  }) {
    if (raw is! List<Object?>) {
      return <ResyncEventRecord>[];
    }
    final List<ResyncEventRecord> records = <ResyncEventRecord>[];
    for (final Object? item in raw) {
      if (item is! Map<Object?, Object?>) {
        continue;
      }
      final String eventThreadId =
          (item['thread_id'] as String? ?? threadId).trim();
      final int sequenceId = (item['sequence_id'] as int?) ?? 0;
      final String eventId = (item['event_id'] as String? ?? '').trim();
      final Object? payloadRaw = item['payload'];
      if (eventThreadId.isEmpty || sequenceId <= 0 || eventId.isEmpty) {
        continue;
      }
      final Map<String, Object?> payload = <String, Object?>{};
      if (payloadRaw is Map<Object?, Object?>) {
        for (final MapEntry<Object?, Object?> entry in payloadRaw.entries) {
          if (entry.key is String) {
            payload[entry.key as String] = entry.value;
          }
        }
      }
      records.add(
        ResyncEventRecord(
          threadId: eventThreadId,
          sequenceId: sequenceId,
          eventId: eventId,
          payload: payload,
        ),
      );
    }
    return records;
  }

  void _seedFallbackData() {
    if (_contacts.isNotEmpty || _threads.isNotEmpty || _pairedDevices.isNotEmpty) {
      return;
    }
    final int nowUnix = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    _contacts.addAll(const <ScoutContact>[
      ScoutContact(
        contactId: 'contact-alex',
        displayName: 'Alex Carter',
        notePreview: 'Prefers voice after 6:00 PM',
        avatarAsset: '',
        online: true,
      ),
      ScoutContact(
        contactId: 'contact-riley',
        displayName: 'Riley Kim',
        notePreview: 'Emergency coordination',
        avatarAsset: '',
        online: false,
      ),
    ]);
    _threads.addAll(<ScoutThreadSummary>[
      ScoutThreadSummary(
        conversationId: 'conversation-contact-alex',
        contactId: 'contact-alex',
        lastPreview: 'Ping me when you are online.',
        unreadCount: 0,
        lastMessageAtUnix: nowUnix - 90,
      ),
      ScoutThreadSummary(
        conversationId: 'conversation-contact-riley',
        contactId: 'contact-riley',
        lastPreview: 'Status check complete.',
        unreadCount: 0,
        lastMessageAtUnix: nowUnix - 240,
      ),
    ]);
    _messagesByThread['conversation-contact-alex'] = <ScoutMessage>[
      ScoutMessage(
        messageId: 'msg-fallback-1',
        conversationId: 'conversation-contact-alex',
        senderId: 'contact-alex',
        previewText: 'Ping me when you are online.',
        createdAtUnix: nowUnix - 90,
        outgoing: false,
      ),
    ];
    _pairedDevices.add(
      ScoutPairedDevice(
        deviceId: 'scout-device',
        deviceAlias: 'VoiceSource Desktop',
        platform: 'Windows',
        trustState: 'approved',
        pairedAtUnix: nowUnix - 320,
      ),
    );
    _activeContactId = _contacts.first.contactId;
    _activeThreadId = _threads.first.conversationId;
  }

  String _pairingStatusToUx(String? status) {
    return switch (status?.trim().toLowerCase()) {
      'accepted' => 'Paired with trusted desktop',
      'rejected' => 'Pairing failed. Try a new ticket.',
      'pending' => 'Awaiting pairing confirmation',
      _ => 'Not paired',
    };
  }

  String _sessionStatusFromState(bool active) {
    return active ? 'Voice session active' : 'No active session';
  }

  void _notifyIfActive() {
    if (_disposed) {
      return;
    }
    notifyListeners();
  }

  ScoutLineHealthState _lineHealthForCitadelSync() {
    return lineHealthState;
  }

  static ScoutLineHealthState _lineHealthFromWire(String value) {
    return switch (value.trim()) {
      'online' => ScoutLineHealthState.online,
      'degraded' => ScoutLineHealthState.degraded,
      'suspended_by_os' => ScoutLineHealthState.suspendedByOs,
      'resync_pending' => ScoutLineHealthState.resyncPending,
      _ => ScoutLineHealthState.offline,
    };
  }

  static String _lineHealthToWire(ScoutLineHealthState value) {
    return switch (value) {
      ScoutLineHealthState.online => 'online',
      ScoutLineHealthState.degraded => 'degraded',
      ScoutLineHealthState.offline => 'offline',
      ScoutLineHealthState.suspendedByOs => 'suspended_by_os',
      ScoutLineHealthState.resyncPending => 'resync_pending',
    };
  }

  static ScoutLineHealthState _lineHealthFromService(ServiceLineHealth value) {
    return switch (value) {
      ServiceLineHealth.online => ScoutLineHealthState.online,
      ServiceLineHealth.degraded => ScoutLineHealthState.degraded,
      ServiceLineHealth.offline => ScoutLineHealthState.offline,
    };
  }

  static ScoutLineHealthState _combineLineHealth(
    ScoutLineHealthState bridgeState,
    ScoutLineHealthState serviceState,
  ) {
    if (bridgeState == ScoutLineHealthState.offline ||
        serviceState == ScoutLineHealthState.offline) {
      return ScoutLineHealthState.offline;
    }
    if (bridgeState == ScoutLineHealthState.suspendedByOs ||
        serviceState == ScoutLineHealthState.suspendedByOs) {
      return ScoutLineHealthState.suspendedByOs;
    }
    if (bridgeState == ScoutLineHealthState.resyncPending ||
        serviceState == ScoutLineHealthState.resyncPending) {
      return ScoutLineHealthState.resyncPending;
    }
    if (bridgeState == ScoutLineHealthState.degraded ||
        serviceState == ScoutLineHealthState.degraded) {
      return ScoutLineHealthState.degraded;
    }
    return ScoutLineHealthState.online;
  }
}

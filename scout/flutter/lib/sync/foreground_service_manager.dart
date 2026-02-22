import 'package:flutter/foundation.dart';

enum ForegroundServiceState {
  stopped,
  starting,
  running,
  degraded,
  reconnecting,
}

enum ServiceLineHealth { online, degraded, offline }

class ForegroundServicePolicy {
  const ForegroundServicePolicy({
    this.expectedHeartbeatInterval = const Duration(seconds: 12),
    this.heartbeatGracePeriod = const Duration(seconds: 6),
    this.reconnectBackoffBase = const Duration(seconds: 4),
    this.reconnectBackoffMax = const Duration(seconds: 60),
    this.maxConsecutiveMisses = 3,
  });

  final Duration expectedHeartbeatInterval;
  final Duration heartbeatGracePeriod;
  final Duration reconnectBackoffBase;
  final Duration reconnectBackoffMax;
  final int maxConsecutiveMisses;
}

class ForegroundServiceSnapshot {
  const ForegroundServiceSnapshot({
    required this.state,
    required this.lineHealth,
    required this.lastHeartbeatAt,
    required this.missedHeartbeats,
    required this.reconnectAttempts,
    required this.nextReconnectAt,
    required this.lastError,
  });

  final ForegroundServiceState state;
  final ServiceLineHealth lineHealth;
  final DateTime? lastHeartbeatAt;
  final int missedHeartbeats;
  final int reconnectAttempts;
  final DateTime? nextReconnectAt;
  final String? lastError;
}

class ForegroundServiceManager extends ChangeNotifier {
  ForegroundServiceManager({
    ForegroundServicePolicy policy = const ForegroundServicePolicy(),
    DateTime Function()? nowProvider,
  })  : _policy = policy,
        _nowProvider = nowProvider ?? DateTime.now;

  final ForegroundServicePolicy _policy;
  final DateTime Function() _nowProvider;

  ForegroundServiceState _state = ForegroundServiceState.stopped;
  ServiceLineHealth _lineHealth = ServiceLineHealth.offline;
  DateTime? _lastHeartbeatAt;
  int _missedHeartbeats = 0;
  int _reconnectAttempts = 0;
  DateTime? _nextReconnectAt;
  String? _lastError;

  ForegroundServiceState get state => _state;
  ServiceLineHealth get lineHealth => _lineHealth;
  DateTime? get lastHeartbeatAt => _lastHeartbeatAt;
  int get missedHeartbeats => _missedHeartbeats;
  int get reconnectAttempts => _reconnectAttempts;
  DateTime? get nextReconnectAt => _nextReconnectAt;
  String? get lastError => _lastError;

  ForegroundServiceSnapshot snapshot() {
    return ForegroundServiceSnapshot(
      state: _state,
      lineHealth: _lineHealth,
      lastHeartbeatAt: _lastHeartbeatAt,
      missedHeartbeats: _missedHeartbeats,
      reconnectAttempts: _reconnectAttempts,
      nextReconnectAt: _nextReconnectAt,
      lastError: _lastError,
    );
  }

  void start() {
    if (_state == ForegroundServiceState.running ||
        _state == ForegroundServiceState.starting) {
      return;
    }
    _state = ForegroundServiceState.starting;
    _lastError = null;
    notifyListeners();

    _state = ForegroundServiceState.running;
    _lineHealth = ServiceLineHealth.degraded;
    _missedHeartbeats = 0;
    _lastHeartbeatAt = _nowProvider();
    _nextReconnectAt = null;
    notifyListeners();
  }

  void stop() {
    _state = ForegroundServiceState.stopped;
    _lineHealth = ServiceLineHealth.offline;
    _lastHeartbeatAt = null;
    _missedHeartbeats = 0;
    _nextReconnectAt = null;
    notifyListeners();
  }

  void recordHeartbeat({DateTime? at}) {
    if (_state == ForegroundServiceState.stopped) {
      return;
    }
    _lastHeartbeatAt = at ?? _nowProvider();
    _missedHeartbeats = 0;
    _state = ForegroundServiceState.running;
    _lineHealth = ServiceLineHealth.online;
    _nextReconnectAt = null;
    _lastError = null;
    notifyListeners();
  }

  void markTransportFailure(String reason, {DateTime? at}) {
    if (_state == ForegroundServiceState.stopped) {
      return;
    }
    _lastError = reason.trim().isEmpty ? 'transport_failure' : reason.trim();
    _state = ForegroundServiceState.reconnecting;
    _lineHealth = ServiceLineHealth.offline;
    _missedHeartbeats = _policy.maxConsecutiveMisses;
    _scheduleReconnect(now: at ?? _nowProvider());
    notifyListeners();
  }

  void tick({DateTime? at}) {
    if (_state == ForegroundServiceState.stopped) {
      return;
    }
    final DateTime now = at ?? _nowProvider();
    if (_state == ForegroundServiceState.reconnecting) {
      if (_nextReconnectAt != null &&
          (now.isAfter(_nextReconnectAt!) ||
              now.isAtSameMomentAs(_nextReconnectAt!))) {
        _state = ForegroundServiceState.starting;
        notifyListeners();
        _state = ForegroundServiceState.running;
        _lineHealth = ServiceLineHealth.degraded;
        _lastHeartbeatAt = now;
        _missedHeartbeats = 0;
        _nextReconnectAt = null;
        notifyListeners();
      }
      return;
    }

    final DateTime? heartbeatAt = _lastHeartbeatAt;
    if (heartbeatAt == null) {
      _state = ForegroundServiceState.degraded;
      _lineHealth = ServiceLineHealth.degraded;
      _missedHeartbeats = 1;
      notifyListeners();
      return;
    }
    final Duration threshold =
        _policy.expectedHeartbeatInterval + _policy.heartbeatGracePeriod;
    final Duration silence = now.difference(heartbeatAt);
    if (silence <= threshold) {
      return;
    }
    _missedHeartbeats += 1;
    _state = ForegroundServiceState.degraded;
    _lineHealth = ServiceLineHealth.degraded;
    if (_missedHeartbeats >= _policy.maxConsecutiveMisses) {
      _state = ForegroundServiceState.reconnecting;
      _lineHealth = ServiceLineHealth.offline;
      _lastError = 'heartbeat_timeout';
      _scheduleReconnect(now: now);
    }
    notifyListeners();
  }

  void _scheduleReconnect({required DateTime now}) {
    _reconnectAttempts += 1;
    final Duration candidate =
        _policy.reconnectBackoffBase * _reconnectAttempts;
    final Duration backoff = candidate > _policy.reconnectBackoffMax
        ? _policy.reconnectBackoffMax
        : candidate;
    _nextReconnectAt = now.add(backoff);
  }
}

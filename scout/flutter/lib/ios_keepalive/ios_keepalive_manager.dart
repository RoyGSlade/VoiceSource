import 'package:flutter/foundation.dart';

enum IosKeepaliveState {
  stopped,
  starting,
  active,
  degraded,
  suspendedByOs,
  reconnectRequired,
}

@immutable
class IosKeepalivePolicy {
  const IosKeepalivePolicy({
    this.expectedHeartbeatInterval = const Duration(seconds: 12),
    this.heartbeatGracePeriod = const Duration(seconds: 8),
    this.maxConsecutiveMisses = 2,
    this.targetReachabilityPercent = 85,
    this.maxBatteryDrainPercentPerHour = 6.0,
  });

  final Duration expectedHeartbeatInterval;
  final Duration heartbeatGracePeriod;
  final int maxConsecutiveMisses;
  final int targetReachabilityPercent;
  final double maxBatteryDrainPercentPerHour;
}

@immutable
class IosKeepaliveSnapshot {
  const IosKeepaliveSnapshot({
    required this.state,
    required this.backgroundActive,
    required this.lastHeartbeatAt,
    required this.missedHeartbeats,
    required this.lastLifecycleEvent,
    required this.lastError,
    required this.batteryDrainPercentPerHour,
    required this.batteryBudgetExceeded,
  });

  final IosKeepaliveState state;
  final bool backgroundActive;
  final DateTime? lastHeartbeatAt;
  final int missedHeartbeats;
  final String? lastLifecycleEvent;
  final String? lastError;
  final double batteryDrainPercentPerHour;
  final bool batteryBudgetExceeded;
}

class IosKeepaliveManager extends ChangeNotifier {
  IosKeepaliveManager({
    IosKeepalivePolicy policy = const IosKeepalivePolicy(),
    DateTime Function()? nowProvider,
  })  : _policy = policy,
        _nowProvider = nowProvider ?? DateTime.now;

  final IosKeepalivePolicy _policy;
  final DateTime Function() _nowProvider;

  IosKeepaliveState _state = IosKeepaliveState.stopped;
  bool _backgroundActive = false;
  DateTime? _lastHeartbeatAt;
  int _missedHeartbeats = 0;
  String? _lastLifecycleEvent;
  String? _lastError;
  double _batteryDrainPercentPerHour = 0.0;
  bool _batteryBudgetExceeded = false;

  IosKeepaliveState get state => _state;
  bool get backgroundActive => _backgroundActive;
  DateTime? get lastHeartbeatAt => _lastHeartbeatAt;
  int get missedHeartbeats => _missedHeartbeats;
  String? get lastLifecycleEvent => _lastLifecycleEvent;
  String? get lastError => _lastError;
  double get batteryDrainPercentPerHour => _batteryDrainPercentPerHour;
  bool get batteryBudgetExceeded => _batteryBudgetExceeded;

  IosKeepaliveSnapshot snapshot() {
    return IosKeepaliveSnapshot(
      state: _state,
      backgroundActive: _backgroundActive,
      lastHeartbeatAt: _lastHeartbeatAt,
      missedHeartbeats: _missedHeartbeats,
      lastLifecycleEvent: _lastLifecycleEvent,
      lastError: _lastError,
      batteryDrainPercentPerHour: _batteryDrainPercentPerHour,
      batteryBudgetExceeded: _batteryBudgetExceeded,
    );
  }

  void start({DateTime? at}) {
    final DateTime now = at ?? _nowProvider();
    if (_state == IosKeepaliveState.active || _state == IosKeepaliveState.starting) {
      return;
    }
    _state = IosKeepaliveState.starting;
    _lastError = null;
    notifyListeners();

    _state = IosKeepaliveState.active;
    _lastHeartbeatAt = now;
    _missedHeartbeats = 0;
    _lastLifecycleEvent = 'keepalive_started';
    notifyListeners();
  }

  void stop() {
    _state = IosKeepaliveState.stopped;
    _backgroundActive = false;
    _lastHeartbeatAt = null;
    _missedHeartbeats = 0;
    _lastLifecycleEvent = 'keepalive_stopped';
    notifyListeners();
  }

  void recordHeartbeat({DateTime? at}) {
    if (_state == IosKeepaliveState.stopped) {
      return;
    }
    _state = IosKeepaliveState.active;
    _lastHeartbeatAt = at ?? _nowProvider();
    _missedHeartbeats = 0;
    _lastError = null;
    notifyListeners();
  }

  void reportBatteryDrainPercentPerHour(double value) {
    _batteryDrainPercentPerHour = value;
    _batteryBudgetExceeded = value > _policy.maxBatteryDrainPercentPerHour;
    if (_batteryBudgetExceeded && _state != IosKeepaliveState.stopped) {
      _state = IosKeepaliveState.degraded;
      _lastError = 'battery_budget_exceeded';
    }
    notifyListeners();
  }

  void markBackgrounded() {
    _backgroundActive = true;
    _lastLifecycleEvent = 'app_backgrounded';
    notifyListeners();
  }

  void markForegrounded() {
    _backgroundActive = false;
    _lastLifecycleEvent = 'app_foregrounded';
    if (_state == IosKeepaliveState.suspendedByOs) {
      _state = IosKeepaliveState.reconnectRequired;
      _lastError = 'resume_required_after_os_suspend';
    }
    notifyListeners();
  }

  void markSuspendedByOs() {
    if (_state == IosKeepaliveState.stopped) {
      return;
    }
    _state = IosKeepaliveState.suspendedByOs;
    _lastLifecycleEvent = 'os_suspended';
    _lastError = 'ios_suspended';
    notifyListeners();
  }

  void markKeepaliveTerminatedByOs() {
    if (_state == IosKeepaliveState.stopped) {
      return;
    }
    _state = IosKeepaliveState.reconnectRequired;
    _lastLifecycleEvent = 'keepalive_terminated';
    _lastError = 'ios_keepalive_terminated';
    notifyListeners();
  }

  void markTransportRecovered() {
    if (_state == IosKeepaliveState.reconnectRequired ||
        _state == IosKeepaliveState.degraded) {
      _state = IosKeepaliveState.active;
      _missedHeartbeats = 0;
      _lastError = null;
      _lastLifecycleEvent = 'transport_recovered';
      _lastHeartbeatAt = _nowProvider();
      notifyListeners();
    }
  }

  void tick({DateTime? at}) {
    if (_state == IosKeepaliveState.stopped ||
        _state == IosKeepaliveState.suspendedByOs ||
        _state == IosKeepaliveState.reconnectRequired) {
      return;
    }
    final DateTime now = at ?? _nowProvider();
    final DateTime? heartbeatAt = _lastHeartbeatAt;
    if (heartbeatAt == null) {
      _state = IosKeepaliveState.degraded;
      _missedHeartbeats = 1;
      _lastError = 'heartbeat_missing';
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
    _state = IosKeepaliveState.degraded;
    _lastError = 'heartbeat_timeout';
    if (_missedHeartbeats >= _policy.maxConsecutiveMisses) {
      _state = IosKeepaliveState.reconnectRequired;
      _lastError = 'reconnect_required_after_timeout';
    }
    notifyListeners();
  }
}

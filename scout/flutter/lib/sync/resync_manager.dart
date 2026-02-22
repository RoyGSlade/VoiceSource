import 'dart:math';

import 'package:flutter/foundation.dart';

enum ResyncState {
  idle,
  offline,
  pending,
  syncing,
  converged,
  failed,
}

@immutable
class ResyncPolicy {
  const ResyncPolicy({
    this.baseBackoff = const Duration(seconds: 2),
    this.maxBackoff = const Duration(seconds: 30),
    this.maxBatchSize = 128,
    this.maxRetryAttempts = 5,
  });

  final Duration baseBackoff;
  final Duration maxBackoff;
  final int maxBatchSize;
  final int maxRetryAttempts;
}

@immutable
class ResyncEventRecord {
  const ResyncEventRecord({
    required this.threadId,
    required this.sequenceId,
    required this.eventId,
    required this.payload,
  });

  final String threadId;
  final int sequenceId;
  final String eventId;
  final Map<String, Object?> payload;
}

@immutable
class ResyncSnapshot {
  const ResyncSnapshot({
    required this.state,
    required this.checkpointsByThread,
    required this.appliedEventsByThread,
    required this.retryAttempts,
    required this.nextRetryAt,
    required this.lastError,
  });

  final ResyncState state;
  final Map<String, int> checkpointsByThread;
  final Map<String, int> appliedEventsByThread;
  final int retryAttempts;
  final DateTime? nextRetryAt;
  final String? lastError;
}

class ResyncManager extends ChangeNotifier {
  ResyncManager({
    ResyncPolicy policy = const ResyncPolicy(),
    DateTime Function()? nowProvider,
    Random? random,
  })  : _policy = policy,
        _nowProvider = nowProvider ?? DateTime.now,
        _random = random ?? Random();

  final ResyncPolicy _policy;
  final DateTime Function() _nowProvider;
  final Random _random;

  ResyncState _state = ResyncState.idle;
  final Map<String, int> _checkpointsByThread = <String, int>{};
  final Map<String, Set<String>> _appliedEventIdsByThread =
      <String, Set<String>>{};
  int _retryAttempts = 0;
  DateTime? _nextRetryAt;
  String? _lastError;

  ResyncState get state => _state;

  ResyncSnapshot snapshot() {
    return ResyncSnapshot(
      state: _state,
      checkpointsByThread: Map<String, int>.from(_checkpointsByThread),
      appliedEventsByThread: _appliedEventIdsByThread.map(
        (String key, Set<String> value) => MapEntry<String, int>(key, value.length),
      ),
      retryAttempts: _retryAttempts,
      nextRetryAt: _nextRetryAt,
      lastError: _lastError,
    );
  }

  int checkpointForThread(String threadId) {
    return _checkpointsByThread[threadId.trim()] ?? 0;
  }

  void markTransportOffline() {
    if (_state == ResyncState.offline) {
      return;
    }
    _state = ResyncState.offline;
    notifyListeners();
  }

  void markTransportOnline({required Iterable<String> threadIds}) {
    final List<String> normalizedThreads = threadIds
        .map((String value) => value.trim())
        .where((String value) => value.isNotEmpty)
        .toList(growable: false);
    if (normalizedThreads.isEmpty) {
      return;
    }
    if (_state == ResyncState.offline || _state == ResyncState.failed) {
      _state = ResyncState.pending;
      _lastError = null;
      _retryAttempts = 0;
      _nextRetryAt = null;
      notifyListeners();
    }
  }

  void beginSync() {
    _state = ResyncState.syncing;
    _lastError = null;
    notifyListeners();
  }

  void applyEvents({
    required String threadId,
    required List<ResyncEventRecord> events,
  }) {
    final String normalizedThreadId = threadId.trim();
    if (normalizedThreadId.isEmpty) {
      throw ArgumentError('threadId must be non-empty');
    }
    final Set<String> applied = _appliedEventIdsByThread.putIfAbsent(
      normalizedThreadId,
      () => <String>{},
    );
    int checkpoint = _checkpointsByThread[normalizedThreadId] ?? 0;
    for (final ResyncEventRecord event in events) {
      if (event.threadId != normalizedThreadId) {
        continue;
      }
      if (applied.contains(event.eventId)) {
        continue;
      }
      applied.add(event.eventId);
      if (event.sequenceId > checkpoint) {
        checkpoint = event.sequenceId;
      }
    }
    _checkpointsByThread[normalizedThreadId] = checkpoint;
    notifyListeners();
  }

  void markConverged() {
    _state = ResyncState.converged;
    _retryAttempts = 0;
    _nextRetryAt = null;
    _lastError = null;
    notifyListeners();
  }

  void markSyncFailed(String reason) {
    _retryAttempts += 1;
    final Duration candidateBackoff = _policy.baseBackoff * _retryAttempts;
    final Duration boundedBackoff =
        candidateBackoff > _policy.maxBackoff ? _policy.maxBackoff : candidateBackoff;
    final int jitterMs = _random.nextInt(600);
    _nextRetryAt = _nowProvider().add(boundedBackoff + Duration(milliseconds: jitterMs));
    _lastError = reason.trim().isEmpty ? 'resync_failed' : reason.trim();
    _state = _retryAttempts >= _policy.maxRetryAttempts
        ? ResyncState.failed
        : ResyncState.pending;
    notifyListeners();
  }

  bool shouldRetryNow({DateTime? now}) {
    final DateTime? retryAt = _nextRetryAt;
    if (retryAt == null) {
      return _state == ResyncState.pending;
    }
    final DateTime resolvedNow = now ?? _nowProvider();
    return resolvedNow.isAtSameMomentAs(retryAt) || resolvedNow.isAfter(retryAt);
  }
}

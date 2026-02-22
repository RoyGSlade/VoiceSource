import 'dart:convert';

class LineHealthTelemetryEvent {
  const LineHealthTelemetryEvent({
    required this.state,
    required this.source,
    required this.timestampUnixMs,
  });

  final String state;
  final String source;
  final int timestampUnixMs;

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'state': state,
      'source': source,
      'timestamp_unix_ms': timestampUnixMs,
    };
  }
}

class LineHealthTelemetryBuffer {
  LineHealthTelemetryBuffer({
    this.maxEvents = 512,
    DateTime Function()? nowProvider,
  })  : assert(maxEvents > 0),
        _nowProvider = nowProvider ?? DateTime.now;

  final int maxEvents;
  final DateTime Function() _nowProvider;
  final List<LineHealthTelemetryEvent> _events = <LineHealthTelemetryEvent>[];
  static const Set<String> _allowedStates = <String>{
    'online',
    'degraded',
    'offline',
    'suspended_by_os',
    'resync_pending',
  };

  void record({
    required String state,
    required String source,
    int? timestampUnixMs,
  }) {
    final String normalizedState = state.trim().toLowerCase();
    if (!_allowedStates.contains(normalizedState)) {
      throw ArgumentError.value(
        state,
        'state',
        'state must be one of ${_allowedStates.join('/')}',
      );
    }
    final String normalizedSource = source.trim().toLowerCase();
    if (normalizedSource.isEmpty) {
      throw ArgumentError.value(source, 'source', 'source must be non-empty');
    }

    final int unixMs = timestampUnixMs ?? _nowProvider().millisecondsSinceEpoch;
    _events.add(
      LineHealthTelemetryEvent(
        state: normalizedState,
        source: normalizedSource,
        timestampUnixMs: unixMs,
      ),
    );
    if (_events.length > maxEvents) {
      _events.removeRange(0, _events.length - maxEvents);
    }
  }

  List<LineHealthTelemetryEvent> snapshot() {
    return List<LineHealthTelemetryEvent>.unmodifiable(_events);
  }

  List<Map<String, Object?>> toJsonList() {
    return _events
        .map((LineHealthTelemetryEvent event) => event.toJson())
        .toList(growable: false);
  }

  String toJsonString({bool pretty = false}) {
    if (pretty) {
      return const JsonEncoder.withIndent('  ').convert(toJsonList());
    }
    return jsonEncode(toJsonList());
  }

  void clear() {
    _events.clear();
  }
}

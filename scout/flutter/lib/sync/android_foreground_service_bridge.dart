import 'dart:async';

import 'package:flutter/services.dart';

class AndroidForegroundServiceEvent {
  const AndroidForegroundServiceEvent({
    required this.event,
    required this.timestampUnixMs,
  });

  final String event;
  final int timestampUnixMs;

  factory AndroidForegroundServiceEvent.fromMap(Map<Object?, Object?> payload) {
    final String event = (payload['event'] as String? ?? '').trim();
    final Object? timestampRaw = payload['timestamp_unix_ms'];
    final int timestampUnixMs = switch (timestampRaw) {
      int value => value,
      num value => value.toInt(),
      _ => 0,
    };
    if (event.isEmpty) {
      throw const FormatException(
          'foreground service event must include non-empty event');
    }
    return AndroidForegroundServiceEvent(
      event: event,
      timestampUnixMs: timestampUnixMs,
    );
  }
}

abstract interface class AndroidForegroundServiceClient {
  Future<void> startForegroundService();

  Future<void> stopForegroundService();

  Stream<AndroidForegroundServiceEvent> events();
}

class AndroidForegroundServiceBridge implements AndroidForegroundServiceClient {
  const AndroidForegroundServiceBridge();

  static const MethodChannel _methodChannel =
      MethodChannel('voicesource/scout_foreground_service');
  static const EventChannel _eventChannel =
      EventChannel('voicesource/scout_foreground_events');

  @override
  Future<void> startForegroundService() async {
    try {
      await _methodChannel.invokeMethod<bool>('startForegroundService');
    } on MissingPluginException {
      // Non-Android platforms and tests can ignore platform channel absence.
    }
  }

  @override
  Future<void> stopForegroundService() async {
    try {
      await _methodChannel.invokeMethod<bool>('stopForegroundService');
    } on MissingPluginException {
      // Non-Android platforms and tests can ignore platform channel absence.
    }
  }

  @override
  Stream<AndroidForegroundServiceEvent> events() {
    return _eventChannel.receiveBroadcastStream().map((Object? raw) {
      if (raw is! Map<Object?, Object?>) {
        throw const FormatException(
            'foreground service event payload must be object');
      }
      return AndroidForegroundServiceEvent.fromMap(raw);
    });
  }
}

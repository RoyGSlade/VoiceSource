import 'dart:async';

import 'package:flutter/services.dart';

class IosKeepaliveEvent {
  const IosKeepaliveEvent({
    required this.event,
    required this.timestampUnixMs,
    required this.batteryDrainPercentPerHour,
  });

  final String event;
  final int timestampUnixMs;
  final double batteryDrainPercentPerHour;

  factory IosKeepaliveEvent.fromMap(Map<Object?, Object?> payload) {
    final String event = (payload['event'] as String? ?? '').trim();
    if (event.isEmpty) {
      throw const FormatException('ios keepalive event must include `event`');
    }
    final Object? timestampRaw = payload['timestamp_unix_ms'];
    final int timestampUnixMs = switch (timestampRaw) {
      int value => value,
      num value => value.toInt(),
      _ => 0,
    };
    final Object? drainRaw = payload['battery_drain_percent_per_hour'];
    final double batteryDrainPercentPerHour = switch (drainRaw) {
      double value => value,
      num value => value.toDouble(),
      _ => 0.0,
    };
    return IosKeepaliveEvent(
      event: event,
      timestampUnixMs: timestampUnixMs,
      batteryDrainPercentPerHour: batteryDrainPercentPerHour,
    );
  }
}

abstract interface class IosKeepaliveClient {
  Future<void> startSilentKeepalive();

  Future<void> stopSilentKeepalive();

  Stream<IosKeepaliveEvent> events();
}

class IosKeepaliveBridge implements IosKeepaliveClient {
  const IosKeepaliveBridge();

  static const MethodChannel _methodChannel =
      MethodChannel('voicesource/scout_ios_keepalive');
  static const EventChannel _eventChannel =
      EventChannel('voicesource/scout_ios_keepalive_events');

  @override
  Future<void> startSilentKeepalive() async {
    try {
      await _methodChannel.invokeMethod<bool>('startSilentKeepalive');
    } on MissingPluginException {
      // Non-iOS platforms and tests may not register this channel.
    }
  }

  @override
  Future<void> stopSilentKeepalive() async {
    try {
      await _methodChannel.invokeMethod<bool>('stopSilentKeepalive');
    } on MissingPluginException {
      // Non-iOS platforms and tests may not register this channel.
    }
  }

  @override
  Stream<IosKeepaliveEvent> events() {
    return _eventChannel.receiveBroadcastStream().map((Object? raw) {
      if (raw is! Map<Object?, Object?>) {
        throw const FormatException(
          'ios keepalive event payload must be object',
        );
      }
      return IosKeepaliveEvent.fromMap(raw);
    });
  }
}

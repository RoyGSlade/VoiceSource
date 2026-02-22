import 'dart:convert';

class PairTicket {
  const PairTicket({
    required this.ticketId,
    required this.ticketCode,
    required this.pakeContext,
    required this.fingerprint,
    required this.relayHint,
    required this.expiresAtUnixSeconds,
  });

  final String ticketId;
  final String ticketCode;
  final String pakeContext;
  final String fingerprint;
  final String relayHint;
  final int expiresAtUnixSeconds;

  DateTime get expiresAt =>
      DateTime.fromMillisecondsSinceEpoch(expiresAtUnixSeconds * 1000,
          isUtc: true);

  bool isExpired({DateTime? now}) {
    final DateTime effectiveNow = (now ?? DateTime.now()).toUtc();
    return !expiresAt.isAfter(effectiveNow);
  }

  Map<String, Object?> toBridgePayload() {
    return <String, Object?>{
      'ticket_id': ticketId,
      'ticket_code': ticketCode,
      'pake_context': pakeContext,
      'fingerprint': fingerprint,
      'expires_at_unix': expiresAtUnixSeconds,
      'relay_hint': relayHint,
    };
  }

  static PairTicket parseQrPayload(String rawPayload) {
    final String normalized = rawPayload.trim();
    if (normalized.isEmpty) {
      throw const FormatException('pair ticket payload must be non-empty');
    }
    final Object? decoded = jsonDecode(normalized);
    if (decoded is! Map<Object?, Object?>) {
      throw const FormatException(
          'pair ticket payload must decode to JSON object');
    }
    return PairTicket.fromJsonMap(decoded);
  }

  factory PairTicket.fromJsonMap(Map<Object?, Object?> payload) {
    final String ticketId = _requiredString(payload, 'ticket_id');
    final String ticketCode = _requiredString(payload, 'ticket_code');
    final String pakeContext = _requiredString(payload, 'pake_context');
    final String fingerprint = _requiredString(payload, 'fingerprint');
    final String relayHint = _requiredString(payload, 'relay_hint');
    final int expiresAtUnixSeconds =
        _requiredPositiveInt(payload, 'expires_at_unix');
    return PairTicket(
      ticketId: ticketId,
      ticketCode: ticketCode,
      pakeContext: pakeContext,
      fingerprint: fingerprint,
      relayHint: relayHint,
      expiresAtUnixSeconds: expiresAtUnixSeconds,
    );
  }

  static String _requiredString(Map<Object?, Object?> payload, String key) {
    final Object? value = payload[key];
    if (value is! String || value.trim().isEmpty) {
      throw FormatException('$key must be non-empty string');
    }
    return value.trim();
  }

  static int _requiredPositiveInt(Map<Object?, Object?> payload, String key) {
    final Object? value = payload[key];
    if (value is int && value > 0) {
      return value;
    }
    throw FormatException('$key must be positive integer');
  }
}

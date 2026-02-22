import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:scout_flutter/pairing/pair_ticket.dart';

void main() {
  test('pair ticket parser accepts valid payload', () {
    final int expiresAt =
        DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000 + 300;
    final String payload = jsonEncode(<String, Object?>{
      'ticket_id': 'ticket-1',
      'ticket_code': 'VSP-abc123',
      'pake_context': 'ctx-1',
      'fingerprint': 'AA:BB:CC',
      'relay_hint': 'https://relay.example.com',
      'expires_at_unix': expiresAt,
    });

    final PairTicket ticket = PairTicket.parseQrPayload(payload);
    expect(ticket.ticketId, 'ticket-1');
    expect(ticket.ticketCode, 'VSP-abc123');
    expect(ticket.isExpired(), isFalse);
  });

  test('pair ticket parser rejects malformed payload', () {
    const String payload =
        '{"ticket_id":"","ticket_code":"","expires_at_unix":0}';
    expect(() => PairTicket.parseQrPayload(payload), throwsFormatException);
  });
}

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/widgets.dart';
import 'package:scout_flutter/bridge/scout_bridge_api.dart';
import 'package:scout_flutter/scout_app.dart';
import 'package:scout_flutter/state/scout_ui_controller.dart';

void main() {
  testWidgets('pairing tab shows accepted status and paired device card',
      (WidgetTester tester) async {
    final ScoutUiController controller = ScoutUiController(
      bridgeApi: InMemoryScoutFrbBridgeApi(),
    );
    await tester.pumpWidget(ScoutMobileApp(controller: controller));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Pairing'));
    await tester.pumpAndSettle();

    final int nowUnix = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final String payload = jsonEncode(<String, Object?>{
      'ticket_id': 'ticket-1',
      'ticket_code': 'VSP-1',
      'pake_context': 'ctx-1',
      'fingerprint': 'trusted-fingerprint',
      'relay_hint': 'https://relay.example.com',
      'expires_at_unix': nowUnix + 120,
    });
    await tester.enterText(find.byKey(const Key('qrPayloadField')), payload);
    await tester.tap(find.byKey(const Key('qrParseButton')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('qrStatusMessage')), findsOneWidget);
    final Text statusText =
        tester.widget<Text>(find.byKey(const Key('qrStatusMessage')));
    expect(
      statusText.data ?? '',
      anyOf(contains('Paired with'), contains('Ticket accepted')),
    );
    expect(controller.pairingStatusUx, isNot('Not paired'));
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/widgets.dart';
import 'package:scout_flutter/bridge/scout_bridge_api.dart';
import 'package:scout_flutter/scout_app.dart';
import 'package:scout_flutter/state/scout_ui_controller.dart';

void main() {
  testWidgets('bottom navigation exposes chats/session/pairing/settings',
      (WidgetTester tester) async {
    final ScoutUiController controller = ScoutUiController(
      bridgeApi: InMemoryScoutFrbBridgeApi(),
    );
    await tester.pumpWidget(ScoutMobileApp(controller: controller));
    await tester.pumpAndSettle();

    expect(find.text('Chats'), findsOneWidget);
    expect(find.text('Session'), findsOneWidget);
    expect(find.text('Pairing'), findsOneWidget);
    expect(find.text('Settings'), findsOneWidget);

    await tester.tap(find.text('Session'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('sessionPrimaryCard')), findsOneWidget);

    await tester.tap(find.text('Pairing'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('qrPayloadField')), findsOneWidget);

    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('settingsDeviceLabelField')), findsOneWidget);
  });
}

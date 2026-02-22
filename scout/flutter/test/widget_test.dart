import 'package:flutter_test/flutter_test.dart';
import 'package:scout_flutter/bridge/scout_bridge_api.dart';
import 'package:scout_flutter/scout_app.dart';
import 'package:scout_flutter/state/scout_ui_controller.dart';

void main() {
  testWidgets('root app renders chats/session/pairing/settings navigation',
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
  });
}

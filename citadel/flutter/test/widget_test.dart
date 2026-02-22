import 'package:citadel_flutter/citadel_app.dart';
import 'package:citadel_flutter/daemon/citadel_daemon_api.dart';
import 'package:citadel_flutter/state/citadel_ui_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/widgets.dart';

void main() {
  testWidgets('settings shell renders with merged tabs', (WidgetTester tester) async {
    final CitadelUiController controller = CitadelUiController(
      daemonApi: InMemoryCitadelDaemonApi(),
    );
    await tester.pumpWidget(CitadelDesktopApp(controller: controller));
    await tester.pumpAndSettle();

    expect(find.text('VoiceSource'), findsOneWidget);
    expect(find.byKey(const Key('settingsTabDevices')), findsOneWidget);
    expect(find.byKey(const Key('settingsTabAppearance')), findsOneWidget);
    expect(find.byKey(const Key('settingsTabAudio')), findsOneWidget);
    expect(find.byKey(const Key('settingsTabNotes')), findsOneWidget);
    expect(find.byKey(const Key('settingsTabAdvanced')), findsOneWidget);
  });
}

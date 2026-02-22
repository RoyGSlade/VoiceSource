import 'dart:typed_data';

import 'package:citadel_flutter/citadel_app.dart';
import 'package:citadel_flutter/daemon/citadel_daemon_api.dart';
import 'package:citadel_flutter/state/citadel_ui_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('devices tab handles pairing and trust actions',
      (WidgetTester tester) async {
    final InMemoryCitadelDaemonApi daemonApi = InMemoryCitadelDaemonApi();
    final CitadelUiController controller =
        CitadelUiController(daemonApi: daemonApi);

    await tester.pumpWidget(CitadelDesktopApp(controller: controller));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const Key('pairingLabelField')),
      'Scout Pixel',
    );
    await tester.tap(find.byKey(const Key('pairingIssueTicketButton')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('pairingStartButton')));
    await tester.pumpAndSettle();

    expect(controller.devices, isNotEmpty);
    final String deviceId = controller.devices.first.deviceId;
    await controller.applyTrustAction(
      deviceId: deviceId,
      action: TrustAction.approve,
    );
    expect(controller.devices.first.trustState, DeviceTrustState.approved);

    await controller.applyTrustAction(
      deviceId: deviceId,
      action: TrustAction.revoke,
    );
    expect(controller.devices.first.trustState, DeviceTrustState.revoked);
  });

  testWidgets('text-scale updates remain stable across rapid changes',
      (WidgetTester tester) async {
    final CitadelUiController controller = CitadelUiController(
      daemonApi: InMemoryCitadelDaemonApi(),
    );
    await tester.pumpWidget(CitadelDesktopApp(controller: controller));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('settingsTabAppearance')));
    await tester.pumpAndSettle();

    final Finder slider = find.byKey(const Key('settingsFontScaleSlider'));
    expect(slider, findsOneWidget);
    for (int i = 0; i < 200; i++) {
      await controller.setFontScale(i.isEven ? 0.86 : 1.28);
    }
    await tester.pumpAndSettle();

    expect(controller.lastError, isNull);
    expect(controller.personalization.fontScale, inInclusiveRange(0.85, 1.3));
  });

  testWidgets('appearance switches toggle via switch control only',
      (WidgetTester tester) async {
    final CitadelUiController controller = CitadelUiController(
      daemonApi: InMemoryCitadelDaemonApi(),
    );
    await tester.pumpWidget(CitadelDesktopApp(controller: controller));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('settingsTabAppearance')));
    await tester.pumpAndSettle();
    final bool before = controller.personalization.compactMode;
    await tester.tap(find.byType(Switch).first);
    await tester.pumpAndSettle();
    expect(controller.personalization.compactMode, isNot(before));
  });

  test('audio path boundary rejects binary payloads in UI command layer', () {
    expect(
      () => DaemonCommand(
        command: 'media.push',
        args: <String, Object?>{
          'audio_bytes': Uint8List.fromList(<int>[0, 1, 2, 3]),
        },
      ),
      throwsArgumentError,
    );
  });
}

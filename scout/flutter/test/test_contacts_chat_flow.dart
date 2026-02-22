import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/widgets.dart';
import 'package:scout_flutter/bridge/scout_bridge_api.dart';
import 'package:scout_flutter/scout_app.dart';
import 'package:scout_flutter/state/scout_ui_controller.dart';

void main() {
  testWidgets('contact card opens conversation and sends a message',
      (WidgetTester tester) async {
    final ScoutUiController controller = ScoutUiController(
      bridgeApi: InMemoryScoutFrbBridgeApi(),
    );

    await tester.pumpWidget(ScoutMobileApp(controller: controller));
    await tester.pumpAndSettle();

    final Finder contactCard =
        find.byKey(const Key('chatContactCard-contact-alex'));
    expect(contactCard, findsOneWidget);
    await tester.tap(contactCard);
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('conversationComposerField')), findsOneWidget);
    await tester.enterText(
      find.byKey(const Key('conversationComposerField')),
      'hello from test',
    );
    await tester.tap(find.byKey(const Key('conversationSendButton')));
    await tester.pumpAndSettle();

    expect(controller.lastChatPreview, 'hello from test');
    expect(controller.messagesForConversation(controller.activeConversationId),
        isNotEmpty);
  });
}

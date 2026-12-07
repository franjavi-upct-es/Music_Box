// The Box terminal screen against a fake TEDS box: the command list fills the
// line, the first send asks for the box, replies land in the log, and help /
// clear stay on the phone.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_box/core/router/app_router.dart';
import 'package:music_box/data/backend/backend.dart';
import 'package:music_box/data/provisioning.dart';
import 'package:music_box/data/stores.dart';
import 'package:music_box/features/library/lan_music_box.dart';
import 'package:music_box/main.dart';

import 'support/fake_teds_box.dart';

Future<ProviderContainer> openTerminal(WidgetTester tester) async {
  tester.view.physicalSize = const Size(390 * 3, 844 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  final c = ProviderContainer(
    overrides: [
      useSampleDataProvider.overrideWithValue(true),
      initialOnboardedProvider.overrideWithValue(true),
      provisioningServiceProvider.overrideWithValue(FakeProvisioningService(step: const Duration(milliseconds: 50))),
    ],
  );
  addTearDown(c.dispose);
  await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MusicBoxApp()));
  c.read(routerProvider).go(AppRoutes.device);
  await tester.pumpAndSettle();
  // The row is the last one of a lazily built list: scroll to the end, clear of the tab bar.
  await tester.scrollUntilVisible(find.text('Box terminal'), 200, scrollable: find.byType(Scrollable).last);
  await tester.drag(find.byType(Scrollable).last, const Offset(0, -400));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Box terminal'));
  await tester.pumpAndSettle();
  return c;
}

String typed(WidgetTester tester) => tester.widget<TextField>(find.byType(TextField)).controller!.text;

Future<void> send(WidgetTester tester, String line) async {
  await tester.enterText(find.byType(TextField), line);
  await tester.tap(find.byTooltip('Send'));
  await tester.pumpAndSettle();
}

void main() {
  setUp(LanMusicBox.forgetTarget);

  testWidgets('Device → Box terminal: a listed command is sent after connecting once, and the reply is shown', (
    tester,
  ) async {
    final box = FakeTedsBox();
    await http.runWithClient(() async {
      await openTerminal(tester);
      expect(find.text('Not connected · needs the Wi-Fi firmware'), findsOneWidget);
      expect(find.text('Commands'), findsOneWidget);

      // The list shows the format; a tap puts the command in the line without sending it.
      await tester.ensureVisible(find.text('led 1 2'));
      await tester.tap(find.text('led 1 2'));
      await tester.pump();
      expect(typed(tester), 'led 1 2');
      expect(box.commands, isEmpty);

      // First send: the app asks for the box address and key.
      await tester.tap(find.byTooltip('Send'));
      await tester.pumpAndSettle();
      expect(find.text('Connect to Music Box'), findsOneWidget);
      await tester.enterText(find.widgetWithText(TextFormField, 'ESP32 IP address'), '192.168.1.105');
      await tester.enterText(find.widgetWithText(TextFormField, 'Box API key'), key);
      await tester.tap(find.widgetWithText(TextButton, 'Connect').last);
      await tester.pumpAndSettle();

      expect(box.commands, ['led 1 2']);
      expect(find.text('> led 1 2'), findsOneWidget);
      expect(find.text('LED1 + LED2 on, LED3 off (the mood knob waits until: led auto)'), findsOneWidget);
      expect(find.text('Box at 192.168.1.105'), findsOneWidget);
      expect(typed(tester), isEmpty);

      // Next commands go straight to the same box; multi-line replies are split.
      await send(tester, 'status');
      expect(find.text('Connect to Music Box'), findsNothing);
      expect(box.commands, ['led 1 2', 'status']);
      expect(find.text('Motor: stopped | NFC cards: on'), findsOneWidget);

      // A refused command shows the box explanation.
      await send(tester, 'dance');
      expect(find.text('Unknown command: type help for the list'), findsOneWidget);
    }, () => MockClient(box.handle));
  });

  testWidgets('help and clear are answered on the phone, without the box', (tester) async {
    final box = FakeTedsBox();
    await http.runWithClient(() async {
      await openTerminal(tester);
      await send(tester, 'help');
      expect(find.text('Connect to Music Box'), findsNothing);
      // The log follows the newest line: the end of the list is in view.
      expect(find.text('clear  ·  Clear the terminal'), findsOneWidget);
      await send(tester, 'clear');
      expect(find.textContaining('  ·  '), findsNothing);
      expect(find.text('> help'), findsNothing);
      expect(box.requests, isEmpty);
    }, () => MockClient(box.handle));
  });

  testWidgets('cancelling the connect dialog sends nothing', (tester) async {
    final box = FakeTedsBox();
    await http.runWithClient(() async {
      await openTerminal(tester);
      await tester.enterText(find.byType(TextField), 'play song 2');
      await tester.tap(find.byTooltip('Send'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('Not sent: connect to the box first.'), findsOneWidget);
      expect(box.requests, isEmpty);
    }, () => MockClient(box.handle));
  });
}

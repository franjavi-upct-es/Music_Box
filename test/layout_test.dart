// Layout audit: opens every screen with the real fonts on small and large
// phones, with the system safe areas (notch, home indicator) and with larger
// text sizes, and fails on any overflow (the yellow-and-black stripes).
//
// Run alone with: flutter test test/layout_test.dart

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_box/data/backend/backend.dart';
import 'package:music_box/core/router/app_router.dart';
import 'package:music_box/data/provisioning.dart';
import 'package:music_box/data/stores.dart';
import 'package:music_box/features/device/connection_screen.dart';
import 'package:music_box/domain/library.dart';
import 'package:music_box/domain/message.dart';
import 'package:music_box/features/onboarding/pairing_controller.dart';
import 'package:music_box/main.dart';

/// A phone as Flutter sees it: logical size, pixel ratio and safe areas.
class Phone {
  const Phone(this.name, this.size, this.ratio, this.platform, {this.top = 0, this.bottom = 0});
  final String name;
  final TargetPlatform platform;
  final Size size;
  final double ratio;
  final double top;
  final double bottom;
}

const phones = [
  // 6.1": the phone the text didn't fit on.
  Phone('iPhone 13', Size(390, 844), 3, TargetPlatform.iOS, top: 47, bottom: 34),
  // The smallest iPhone still supported (4.7").
  Phone('iPhone SE', Size(375, 667), 2, TargetPlatform.iOS, top: 20),
  // Compact Android with 3-button navigation.
  Phone('Android 360', Size(360, 720), 3, TargetPlatform.android, top: 24, bottom: 48),
  // 6.8": where the app was designed and tried.
  Phone('Pixel 10 Pro XL', Size(412, 915), 3.5, TargetPlatform.android, top: 32, bottom: 24),
];

/// iOS Dynamic Type "Large" (default), "Extra Large" and "XXX Large"; Android
/// "Default", "Large" and "Largest" font sizes land in the same range.
const textScales = [1.0, 1.18, 1.35, 1.5, 2.0];

Future<void> _loadFont(String family, List<String> paths) async {
  final loader = FontLoader(family);
  for (final p in paths) {
    loader.addFont(File(p).readAsBytes().then((b) => ByteData.view(b.buffer)));
  }
  await loader.load();
}

String get _flutterRoot {
  final exe = Platform.resolvedExecutable;
  return exe.substring(0, exe.indexOf('/bin/cache/'));
}

/// Where in lib/ an error points to (the widget that overflowed).
String _origin(FlutterErrorDetails d) {
  final text = d.toString();
  final match = RegExp(r'lib/[\w/]+\.dart:\d+').firstMatch(text);
  final what = text
      .split('\n')
      .map((l) => l.trim())
      .firstWhere((l) => l.contains('overflowed'), orElse: () => d.exceptionAsString().split('\n').first);
  return '${match?.group(0) ?? '?'}  $what';
}

void main() {
  setUpAll(() async {
    await _loadFont(
      'DMSans',
      ['Regular', 'Medium', 'SemiBold', 'Bold'].map((w) => 'assets/fonts/DMSans-$w.ttf').toList(),
    );
    await _loadFont('Fraunces', ['Medium', 'SemiBold'].map((w) => 'assets/fonts/Fraunces-$w.ttf').toList());
    await _loadFont('MaterialIcons', ['$_flutterRoot/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf']);
  });

  for (final phone in phones) {
    for (final scale in textScales) {
      testWidgets('${phone.name} · text ${(scale * 100).round()} %', (tester) async {
        tester.view
          ..physicalSize = phone.size * phone.ratio
          ..devicePixelRatio = phone.ratio
          ..padding = FakeViewPadding(top: phone.top * phone.ratio, bottom: phone.bottom * phone.ratio)
          ..viewPadding = FakeViewPadding(top: phone.top * phone.ratio, bottom: phone.bottom * phone.ratio);
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

        debugDefaultTargetPlatformOverride = phone.platform;

        final problems = <String>{};
        final cutOff = <String>{};
        var screen = 'start';
        final previous = FlutterError.onError;
        FlutterError.onError = (d) => problems.add('$screen: ${_origin(d)}');

        try {
          await _visitEveryScreen(tester, (name) async {
            // Optional screenshots for review:
            // SHOTS_DIR=/some/dir flutter test test/layout_test.dart --update-goldens
            final shots = Platform.environment['SHOTS_DIR'];
            if (shots != null && screen != 'start') {
              final file =
                  '$shots/${phone.name}-${(scale * 100).round()}/${screen.replaceAll(RegExp(r'[^\w]+'), '_')}.png';
              await expectLater(find.byType(MusicBoxApp), matchesGoldenFile(Uri.file(file)));
            }
            // Before leaving a screen: note any text that ends in "…".
            for (final r in tester.allRenderObjects.whereType<RenderParagraph>()) {
              if (!r.attached || r.debugNeedsLayout) continue;
              final text = r.text.toPlainText();
              if (r.didExceedMaxLines) cutOff.add('$screen: “$text”');
              // A single word (tab label, email…) broken over two lines.
              // (At 200 % some long words can't fit anywhere; those are only reported.)
              if (text.length > 1 && !text.trim().contains(RegExp(r'\s')) && _lineCount(r, text) > 1) {
                (scale <= 1.5 ? problems : cutOff).add('$screen: word split over lines: “$text”');
              }
            }
            screen = name;
          });
        } finally {
          FlutterError.onError = previous;
          debugDefaultTargetPlatformOverride = null;
        }
        final report = Platform.environment['LAYOUT_REPORT'];
        if (report != null) {
          File(report).writeAsStringSync(
            '## ${phone.name} · ${(scale * 100).round()} %\n${[...problems, ...cutOff.map((t) => 'cut: $t')].join('\n')}\n\n',
            mode: FileMode.append,
          );
        }
        expect(problems, isEmpty, reason: problems.join('\n'));
      });
    }
  }
}

int _lineCount(RenderParagraph r, String text) => r
    .getBoxesForSelection(TextSelection(baseOffset: 0, extentOffset: text.length))
    .map((b) => b.top.round())
    .toSet()
    .length;

Future<void> _settle(WidgetTester tester, [int ms = 600]) async {
  for (var t = 0; t < ms; t += 50) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _visitEveryScreen(WidgetTester tester, Future<void> Function(String) at) async {
  // ---- First run
  var c = ProviderContainer(
    overrides: [
      useSampleDataProvider.overrideWithValue(true),
      clockProvider.overrideWithValue(() => DateTime(2026, 11, 17, 10, 30)),

      initialOnboardedProvider.overrideWithValue(false),
      provisioningServiceProvider.overrideWithValue(FakeProvisioningService(step: const Duration(milliseconds: 50))),
    ],
  );
  await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MusicBoxApp()));
  var router = c.read(routerProvider);

  Future<void> visit(String name, void Function() open, {int ms = 600}) async {
    await at(name);
    open();
    await _settle(tester, ms);
  }

  await at('welcome');
  await _settle(tester);
  await visit('create account', () => router.push(AppRoutes.onboardingAccount));
  await visit('sign in', () => router.go(AppRoutes.signIn));
  await visit('join', () => router.go('${AppRoutes.join}?token=abc'));
  await visit('sign-in error', () => router.go('${AppRoutes.authCallback}?error_description=Access%20denied'));
  await visit('create profile', () => router.go(AppRoutes.onboardingProfile));
  await visit('connect: permission', () => router.go(AppRoutes.onboardingConnect));
  final pairing = c.read(pairingProvider.notifier);
  await visit('connect: scanning', pairing.allowBluetoothAndScan);
  await visit('connect: confirm', () => pairing.select(FakeProvisioningService.boxes.first));
  await visit('connect: wifi', pairing.confirmPressed);
  await visit('connect: provisioning', () => pairing.connectWifi(ssid: 'Casa_Maria', password: 'long-enough'), ms: 120);
  await visit('setup done', () {}, ms: 1500);

  await tester.pumpWidget(const SizedBox());
  c.dispose();

  // ---- Onboarded
  c = ProviderContainer(
    overrides: [
      useSampleDataProvider.overrideWithValue(true),
      clockProvider.overrideWithValue(() => DateTime(2026, 11, 17, 10, 30)),

      initialOnboardedProvider.overrideWithValue(true),
    ],
  );
  await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MusicBoxApp()));
  router = c.read(routerProvider);

  await at('home');
  await _settle(tester);
  await visit('home offline', () {
    c.read(devicesProvider.notifier).toggleOnline('box-maria');
    c
        .read(messagesProvider.notifier)
        .submit(
          const MessageDraft(
            recipientDeviceId: 'box-maria',
            title: 'Thinking of you today',
            duration: Duration(seconds: 32),
          ),
          senderName: 'Anna',
        );
  }, ms: 1000);
  c.read(devicesProvider.notifier).toggleOnline('box-maria');
  await _settle(tester, 1000);

  await visit('library', () => router.go(AppRoutes.library));
  await visit('category', () => router.go('/library/music'));
  await visit('audio detail', () => router.go('/library/music/a1'));
  await visit('upload', () => router.push(AppRoutes.uploadAudio()));
  await visit('memories', () => router.go(AppRoutes.category(LibraryCategory.memories)));
  await visit('record memory', () => router.push(AppRoutes.recordMemory), ms: 3200);
  await visit(
    'save memory',
    () => router.pushReplacement(AppRoutes.saveMemory, extra: (duration: const Duration(minutes: 4), path: null)),
  );
  await visit('messages', () => router.go(AppRoutes.messages));
  await visit('record', () {
    c.read(messageDraftProvider.notifier).startNew();
    router.push(AppRoutes.record);
  }, ms: 3200);
  await visit('messages again', () => router.go(AppRoutes.messages));
  await visit('preview', () {
    c.read(messageDraftProvider.notifier)
      ..startNew()
      ..setRecording(const Duration(seconds: 32))
      ..setTitle('Thinking of you today');
    router.push(AppRoutes.preview);
  });
  await visit('delivery', () => router.push(AppRoutes.delivery));
  await visit('delivery: schedule', () => c.read(messageDraftProvider.notifier).setOption(DeliveryOption.schedule));

  await visit('routines', () => router.go(AppRoutes.routines));
  await visit('routine detail', () => router.go(AppRoutes.routine('r1')));
  await visit('routine editor', () => router.push(AppRoutes.routineEditor()));
  await visit('routine editor: edit', () => router.go(AppRoutes.routineEditor('r1')));

  await visit('more', () => router.go(AppRoutes.more));
  await visit('family', () => router.go(AppRoutes.family));
  await visit('invite', () => router.push(AppRoutes.invite));
  await visit('permissions', () => router.go(AppRoutes.permissions));
  await visit('device', () => router.go(AppRoutes.device));
  await visit('nfc cards', () => router.go(AppRoutes.nfcCards));
  await visit('dial', () => router.go(AppRoutes.dial));
  await visit('device settings', () => router.go(AppRoutes.deviceSettings));
  await visit('connection', () => router.go(AppRoutes.connection));
  await visit('connection test', () {
    c.read(devicesProvider.notifier).toggleOnline('box-maria');
    c.read(connectionTestProvider.notifier).run();
  }, ms: 3000);
  c.read(devicesProvider.notifier).toggleOnline('box-maria');
  await _settle(tester, 2000);
  await visit('box terminal', () => router.go(AppRoutes.boxTerminal));

  await at('teardown');
  await tester.pumpWidget(const SizedBox());
  c.dispose();
}

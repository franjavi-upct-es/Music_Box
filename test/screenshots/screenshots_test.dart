// Renders every built screen with the real fonts into test/screenshots/goldens.
// These PNGs are the visual reference for the handoff (compare with the canvas).
@Tags(['screenshots'])
library;

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_box/data/backend/backend.dart';
import 'package:music_box/core/router/app_router.dart';
import 'package:music_box/data/provisioning.dart';
import 'package:music_box/data/stores.dart';
import 'package:music_box/features/device/connection_screen.dart';
import 'package:music_box/features/onboarding/pairing_controller.dart';
import 'package:music_box/domain/message.dart';
import 'package:music_box/main.dart';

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

void main() {
  setUpAll(() async {
    await _loadFont(
      'DMSans',
      ['Regular', 'Medium', 'SemiBold', 'Bold'].map((w) => 'assets/fonts/DMSans-$w.ttf').toList(),
    );
    await _loadFont('Fraunces', ['Medium', 'SemiBold'].map((w) => 'assets/fonts/Fraunces-$w.ttf').toList());
    await _loadFont('MaterialIcons', ['$_flutterRoot/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf']);
  });

  testWidgets('screens', (tester) async {
    tester.view.physicalSize = const Size(390 * 2, 844 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);

    final c = ProviderContainer(
      overrides: [
        useSampleDataProvider.overrideWithValue(true),
        clockProvider.overrideWithValue(() => DateTime(2026, 11, 17, 10, 30)),

        initialOnboardedProvider.overrideWithValue(true),
      ],
    );
    addTearDown(c.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MusicBoxApp()));
    await tester.pumpAndSettle();
    final router = c.read(routerProvider);

    Future<void> shot(String name, {Duration settle = Duration.zero}) async {
      if (settle == Duration.zero) {
        await tester.pumpAndSettle();
      } else {
        for (var t = Duration.zero; t < settle; t += const Duration(milliseconds: 100)) {
          await tester.pump(const Duration(milliseconds: 100));
        }
      }
      await expectLater(find.byType(MusicBoxApp), matchesGoldenFile('goldens/$name.png'));
    }

    await shot('01_home_online');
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
    await tester.pump(const Duration(seconds: 1));
    await shot('02_home_offline');
    c.read(devicesProvider.notifier).toggleOnline('box-maria');
    await tester.pump(const Duration(seconds: 1));

    router.go(AppRoutes.library);
    await shot('03_library');
    router.go('/library/music');
    await shot('04_category_music');
    router.go('/library/music/a1');
    await shot('05_audio_detail');
    router.go(AppRoutes.messages);
    await shot('06_messages');

    c.read(messageDraftProvider.notifier).startNew();
    router.push(AppRoutes.record);
    await shot('07_record', settle: const Duration(milliseconds: 3200));

    router.go(AppRoutes.messages);
    await tester.pumpAndSettle();
    c.read(messageDraftProvider.notifier)
      ..startNew()
      ..setRecording(const Duration(seconds: 32))
      ..setTitle('Thinking of you today');
    router.push(AppRoutes.preview);
    await shot('08_preview');
    router.push(AppRoutes.delivery);
    await shot('09_delivery');
    c.read(messageDraftProvider.notifier).setOption(DeliveryOption.schedule);
    await shot('10_delivery_schedule');

    // ---- Phase 2: Routines
    router.go(AppRoutes.routines);
    await shot('11_routines');
    router.go(AppRoutes.routine('r1'));
    await shot('12_routine_detail');
    router.push(AppRoutes.routineEditor());
    await shot('13_routine_editor');

    // ---- Phase 3: More · Family · Device
    router.go(AppRoutes.more);
    await shot('30_more');
    router.go(AppRoutes.family);
    await shot('31_family');
    router.push(AppRoutes.invite);
    await shot('32_invite');
    router.go(AppRoutes.permissions);
    await shot('33_permissions');
    router.go(AppRoutes.device);
    await shot('34_device');
    router.go(AppRoutes.nfcCards);
    await shot('35_nfc_cards');
    router.go(AppRoutes.dial);
    await shot('36_dial');
    router.go(AppRoutes.deviceSettings);
    await shot('37_device_settings');
    router.go(AppRoutes.connection);
    await tester.pumpAndSettle();
    c.read(devicesProvider.notifier).toggleOnline('box-maria');
    c.read(connectionTestProvider.notifier).run();
    await shot('38_connection_offline_test', settle: const Duration(seconds: 3));
    c.read(devicesProvider.notifier).toggleOnline('box-maria');
    await tester.pump(const Duration(seconds: 2));
    router.go(AppRoutes.home);
    await tester.pumpAndSettle();
  });

  testWidgets('onboarding', (tester) async {
    tester.view.physicalSize = const Size(390 * 2, 844 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);

    final c = ProviderContainer(
      overrides: [
        useSampleDataProvider.overrideWithValue(true),
        clockProvider.overrideWithValue(() => DateTime(2026, 11, 17, 10, 30)),

        initialOnboardedProvider.overrideWithValue(false),
        provisioningServiceProvider.overrideWithValue(FakeProvisioningService(step: const Duration(milliseconds: 50))),
      ],
    );
    addTearDown(c.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MusicBoxApp()));
    await tester.pumpAndSettle();
    final router = c.read(routerProvider);

    Future<void> shot(String name) async {
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      await expectLater(find.byType(MusicBoxApp), matchesGoldenFile('goldens/$name.png'));
    }

    await shot('20_welcome');
    router.push(AppRoutes.onboardingAccount);
    await shot('21_create_account');
    router.push(AppRoutes.onboardingProfile);
    await shot('22_create_profile');
    router.push(AppRoutes.onboardingConnect);
    await shot('23_connect_permission');
    final pairing = c.read(pairingProvider.notifier)..allowBluetoothAndScan();
    await shot('24_connect_scanning');
    pairing.select(FakeProvisioningService.boxes.first);
    await shot('25_connect_confirm');
    pairing.confirmPressed();
    await shot('26_connect_wifi');
    pairing.connectWifi(ssid: 'Casa_Maria', password: 'long-enough');
    await tester.pump(const Duration(milliseconds: 120));
    await expectLater(find.byType(MusicBoxApp), matchesGoldenFile('goldens/27_connect_provisioning.png'));
    await shot('28_setup_done');
  });
}

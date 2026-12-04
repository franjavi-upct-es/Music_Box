// Phase 5: sign-in links, NFC cards read by the phone, and uploading
// the family's own audio files.

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_box/core/router/app_router.dart';
import 'package:music_box/core/utils/format.dart';
import 'package:music_box/data/audio/audio_file_picker.dart';
import 'package:music_box/data/audio/picked_audio.dart';
import 'package:music_box/data/backend/backend.dart';
import 'package:music_box/data/backend/mappers.dart';
import 'package:music_box/data/box_store.dart';
import 'package:music_box/data/nfc/phone_nfc.dart';
import 'package:music_box/data/provisioning.dart';
import 'package:music_box/data/remote_sync.dart';
import 'package:music_box/data/stores.dart';
import 'package:music_box/domain/library.dart';
import 'package:music_box/main.dart';

import 'support/fake_remote_backend.dart';

final now = DateTime(2026, 11, 23, 10, 30);

PickedAudio fakeFile(String name, {int size = 2 * 1024 * 1024}) => PickedAudio(
  name: name,
  sizeBytes: size,
  readBytes: () async => Uint8List(8),
);

void usePhoneSize(WidgetTester tester) {
  tester.view.physicalSize = const Size(390 * 3, 844 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
}

/// Pumps frames for [ms] (spinners never settle).
Future<void> wait(WidgetTester tester, [int ms = 400]) async {
  for (var t = 0; t < ms + 300; t += 50) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> tapVisible(WidgetTester tester, String text) async {
  final f = find.text(text);
  await tester.ensureVisible(f);
  await tester.pumpAndSettle();
  await tester.tap(f);
}

Widget app({bool onboarded = true, List<Object> overrides = const []}) =>
    ProviderScope(
      overrides: [
        useSampleDataProvider.overrideWithValue(true),
        initialOnboardedProvider.overrideWithValue(onboarded),
        provisioningServiceProvider.overrideWithValue(
          FakeProvisioningService(step: const Duration(milliseconds: 50)),
        ),
        latencyProvider.overrideWithValue(const Duration(milliseconds: 100)),
        ...overrides.cast(),
      ],
      child: const MusicBoxApp(),
    );

ProviderContainer container({List<Object> overrides = const []}) {
  final c = ProviderContainer(
    overrides: [
      useSampleDataProvider.overrideWithValue(true),
      clockProvider.overrideWithValue(() => now),
      latencyProvider.overrideWithValue(Duration.zero),
      ...overrides.cast(),
    ],
  );
  addTearDown(c.dispose);
  return c;
}

void main() {
  group('NFC card UIDs (same format as the box and normalize_uid in SQL)', () {
    test('bytes are formatted as upper-case pairs', () {
      expect(formatUid([0x04, 0xa3, 0x5b, 0x1c]), '04:A3:5B:1C');
      expect(
        formatUid([0x04, 0x05, 0x0a, 0xff, 0x10, 0x20, 0x30]),
        '04:05:0A:FF:10:20:30',
      );
    });

    test('any written form normalises to the canonical one', () {
      expect(normalizeUid('04a35b1c'), '04:A3:5B:1C');
      expect(normalizeUid('04-a3-5b-1c'), '04:A3:5B:1C');
      expect(normalizeUid(' 04:A3:5B:1C '), '04:A3:5B:1C');
      expect(normalizeUid('04a35'), isNull, reason: 'odd length');
      expect(normalizeUid('04a3'), isNull, reason: 'too short');
      expect(normalizeUid('hello'), isNull);
    });
  });

  group('Box storage', () {
    test('sizes keep their unit, so the ESP32\'s 2 MB isn\'t shown as 0.0 GB', () {
      expect(Fmt.storage(8), '8 GB');
      expect(Fmt.storage(2.1), '2.1 GB');
      expect(Fmt.storage(1966080 / 1e9), '2.0 MB'); // the ESP32's audio partition
      expect(Fmt.storage(1800000 / 1e9), '1.8 MB');
      expect(Fmt.storage(0.25), '250 MB');
      expect(Fmt.storage(0), '0 MB');
    });
  });

  group('Audio files', () {
    test('supported formats, size limit and readable problems', () {
      expect(fakeFile('song.MP3').contentType, 'audio/mpeg');
      expect(fakeFile('voice.m4a').contentType, 'audio/mp4');
      expect(fakeFile('song.mp3').problem, isNull);
      expect(
        fakeFile('notes.pdf').problem,
        contains('can’t be played on the box'),
      );
      expect(
        fakeFile('huge.wav', size: 60 * 1024 * 1024).problem,
        contains('The limit is 50 MB'),
      );
      expect(fakeFile('empty.mp3', size: 0).problem, 'This file is empty.');
      expect(
        fakeFile('a.mp3', size: 3 * 1024 * 1024 + 300 * 1024).sizeLabel,
        '3.3 MB',
      );
      expect(fakeFile('a.mp3', size: 500 * 1024).sizeLabel, '500 KB');
    });

    test('title, artist and year are guessed from the file name', () {
      var t = fakeFile('Andy Williams - Moon River (1962).mp3').guessTags();
      expect(
        (t.title, t.artist, t.year),
        ('Moon River', 'Andy Williams', 1962),
      );
      t = fakeFile('03 - Los Panchos - Bésame mucho.m4a').guessTags();
      expect(
        (t.title, t.artist, t.year),
        ('Bésame mucho', 'Los Panchos', null),
      );
      t = fakeFile('grandad_singing_at_the_wedding.wav').guessTags();
      expect((t.title, t.artist), ('grandad singing at the wedding', ''));
    });

    test('an uploaded item becomes an audio_items row', () {
      const item = AudioItem(
        id: '7d9f5a2e-1c3b-4d5e-8f90-1234567890ab',
        title: ' Moon River ',
        artist: 'Andy Williams',
        year: 1962,
        duration: Duration(minutes: 2, seconds: 43),
        category: LibraryCategory.music,
        availability: Availability.notOnDevice,
      );
      final row = Mappers.audioRow('fam-1', item, 'fam-1/library/x.mp3');
      expect(row['id'], item.id);
      expect(row['title'], 'Moon River');
      expect(row['category'], 'music');
      expect(row['duration_ms'], 163000);
      expect(row['audio_path'], 'fam-1/library/x.mp3');
    });
  });

  group('Stores', () {
    test('a card read by the phone is added at once; the same card twice is refused', () async {
      final c = container();
      final cards = c.read(nfcCardsProvider.notifier);
      final before = c.read(nfcCardsProvider).length;
      final card = await cards.registerFromPhone('04 5b c3 17 80');
      expect(card.uid, '04:5B:C3:17:80');
      expect(card.isLinked, isFalse);
      expect(c.read(nfcCardsProvider), hasLength(before + 1));
      // 04:A3:5B:1C is the demo "Family voices" card, written differently.
      await expectLater(
        cards.registerFromPhone('04a35b1c'),
        throwsA(
          isA<BackendException>().having(
            (e) => e.message,
            'message',
            contains('Family voices'),
          ),
        ),
      );
    });

    test('backend: the phone card is sent to the server, and removed if the server refuses', () async {
      final ok = FakeRemoteBackend(snapshot: sampleSnapshot(now));
      var c = container(overrides: [backendProvider.overrideWithValue(ok)]);
      await c.read(remoteSyncProvider.notifier).load();
      await c
          .read(nfcCardsProvider.notifier)
          .registerFromPhone('04:5B:C3:17:80');
      expect(ok.addedCards.single.familyId, 'fam-1');
      expect(ok.addedCards.single.deviceId, 'dev-1');
      expect(c.read(nfcCardsProvider), hasLength(1));

      final refusing = FakeRemoteBackend(
        snapshot: sampleSnapshot(now),
        failAddCard: true,
      );
      c = container(overrides: [backendProvider.overrideWithValue(refusing)]);
      await c.read(remoteSyncProvider.notifier).load();
      await expectLater(
        c.read(nfcCardsProvider.notifier).registerFromPhone('04:5B:C3:17:80'),
        throwsA(isA<BackendException>()),
      );
      expect(c.read(nfcCardsProvider), isEmpty);
    });

    test('backend: an upload stores the file, adds the item and asks the box for it', () async {
      final backend = FakeRemoteBackend(snapshot: sampleSnapshot(now));
      final c = container(
        overrides: [backendProvider.overrideWithValue(backend)],
      );
      await c.read(remoteSyncProvider.notifier).load();
      final item = await c
          .read(libraryProvider.notifier)
          .upload(
            file: fakeFile('Moon River.mp3'),
            duration: const Duration(minutes: 2, seconds: 43),
            title: 'Moon River',
            artist: 'Andy Williams',
            category: LibraryCategory.music,
            sendToBox: true,
          );
      expect(backend.uploads.single.familyId, 'fam-1');
      expect(
        backend.calls,
        containsAllInOrder(['uploadAudio:audio/mpeg', 'requestOnDevice:dev-1']),
      );
      expect(item.audioPath, 'fam-1/library/${item.id}.mp3');
      expect(c.read(libraryProvider).first.title, 'Moon River');
    });
  });

  group('Screens', () {
    testWidgets(
      'Library → Upload an audio file → the file lands in its category',
      (tester) async {
        usePhoneSize(tester);
        await tester.pumpWidget(app());
        await tester.pumpAndSettle();
        await tester.tap(find.text('Library'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Add content'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Upload an audio file'));
        await tester.pumpAndSettle();
        expect(find.textContaining('Spotify, Apple Music'), findsOneWidget);

        await tester.tap(find.text('Choose an audio file'));
        await wait(tester, 300);
        // Guessed from "Grandad Luis - Accordion at the fiesta (1978).m4a".
        expect(
          find.widgetWithText(TextFormField, 'Accordion at the fiesta'),
          findsOneWidget,
        );
        expect(
          find.widgetWithText(TextFormField, 'Grandad Luis'),
          findsOneWidget,
        );
        expect(find.widgetWithText(TextFormField, '1978'), findsOneWidget);
        expect(find.textContaining('3.4 MB · 3:12'), findsOneWidget);

        await tester.ensureVisible(find.text('Memories'));
        await tester.tap(find.text('Memories'));
        await tester.pump();
        await tester.tap(find.text('Upload'));
        await wait(tester, 500);
        await tester.pumpAndSettle();
        expect(find.text('Accordion at the fiesta'), findsWidgets);
        expect(find.textContaining('was added to Memories'), findsOneWidget);
      },
    );

    testWidgets('a file the box can’t play is refused before uploading', (
      tester,
    ) async {
      usePhoneSize(tester);
      await tester.pumpWidget(
        app(
          overrides: [
            audioFilePickerProvider.overrideWithValue(
              FakeAudioFilePicker(next: fakeFile('scan.pdf')),
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      ProviderScope.containerOf(tester.element(find.byType(Scaffold).first))
          .read(routerProvider)
          .push(AppRoutes.uploadAudio(LibraryCategory.radio));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Choose an audio file'));
      await wait(tester, 300);
      expect(find.textContaining('can’t be played on the box'), findsOneWidget);
      expect(find.text('Upload'), findsNothing);
    });

    testWidgets('NFC: tap a card on the phone, then choose what it plays', (
      tester,
    ) async {
      usePhoneSize(tester);
      await tester.pumpWidget(app());
      await tester.pumpAndSettle();
      await tester.tap(find.text('NFC cards'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Register a new card'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Tap it on this phone'));
      await tester.pump();
      expect(
        find.text('Hold the card against the back of your phone'),
        findsOneWidget,
      );
      await wait(tester, 800);
      await tester.pumpAndSettle();
      expect(find.textContaining('What should'), findsOneWidget);
      expect(
        find.textContaining(RegExp(r'Card 04:[0-9A-F:]+ read')),
        findsOneWidget,
      );
    });

    testWidgets('NFC: a card that is already registered is not added twice', (
      tester,
    ) async {
      usePhoneSize(tester);
      await tester.pumpWidget(
        app(
          overrides: [
            phoneNfcReaderProvider.overrideWithValue(
              FakePhoneNfcReader(uid: '04:a3:5b:1c'),
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('NFC cards'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Register a new card'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Tap it on this phone'));
      await wait(tester, 800);
      await tester.pumpAndSettle();
      expect(
        find.textContaining('already registered as “Family voices”'),
        findsOneWidget,
      );
    });

    testWidgets('NFC: phones without NFC go straight to the box', (
      tester,
    ) async {
      usePhoneSize(tester);
      await tester.pumpWidget(
        app(
          overrides: [
            phoneNfcReaderProvider.overrideWithValue(
              FakePhoneNfcReader(available: PhoneNfcState.unsupported),
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('NFC cards'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Register a new card'));
      await tester.pump();
      expect(find.text('How do you want to read it?'), findsNothing);
      expect(find.text('Place the card on top of the box'), findsOneWidget);
      await wait(tester, 1500);
      await tester.pumpAndSettle();
    });

    testWidgets(
      'the email confirmation link opens the app and continues to the profile step',
      (tester) async {
        usePhoneSize(tester);
        final backend = FakeRemoteBackend(signedIn: false); // no family yet
        await tester.pumpWidget(
          app(
            onboarded: false,
            overrides: [backendProvider.overrideWithValue(backend)],
          ),
        );
        await tester.pumpAndSettle();
        // musicbox://app/login-callback?code=… from the confirmation email
        backend.signedIn = true;
        ProviderScope.containerOf(tester.element(find.byType(Scaffold).first))
            .read(routerProvider)
            .go('${AppRoutes.authCallback}?code=abc');
        await wait(tester, 200);
        await tester.pumpAndSettle();
        expect(find.text('Who is it for?'), findsOneWidget);
      },
    );

    testWidgets(
      'a confirmation link that can’t sign in here says the email is confirmed and offers Sign in',
      (tester) async {
        usePhoneSize(tester);
        final backend = FakeRemoteBackend(signedIn: false);
        await tester.pumpWidget(
          app(
            onboarded: false,
            overrides: [backendProvider.overrideWithValue(backend)],
          ),
        );
        await tester.pumpAndSettle();
        ProviderScope.containerOf(tester.element(find.byType(Scaffold).first))
            .read(routerProvider)
            .go('${AppRoutes.authCallback}?code=abc');
        await wait(tester, 200);
        await tester.pumpAndSettle();
        expect(find.textContaining('it’s confirmed'), findsOneWidget);
        await tester.tap(find.text('Sign in'));
        await tester.pumpAndSettle();
        expect(find.text('Email'), findsOneWidget); // the sign-in form
      },
    );

    testWidgets('a refused browser sign-in explains itself', (tester) async {
      usePhoneSize(tester);
      await tester.pumpWidget(app(onboarded: false));
      await tester.pumpAndSettle();
      ProviderScope.containerOf(tester.element(find.byType(Scaffold).first))
          .read(routerProvider)
          .go('${AppRoutes.authCallback}?error_description=Access%20denied');
      await tester.pumpAndSettle();
      expect(find.text('Access denied'), findsOneWidget);
      expect(find.text('Back'), findsOneWidget);
    });
  });
}

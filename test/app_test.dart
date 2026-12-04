import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_box/data/backend/backend.dart';
import 'package:music_box/data/box_store.dart';
import 'package:music_box/data/family_store.dart';
import 'package:music_box/data/provisioning.dart';
import 'package:music_box/data/stores.dart';
import 'package:music_box/domain/box.dart';
import 'package:music_box/domain/family.dart';
import 'package:music_box/domain/library.dart';
import 'package:music_box/domain/message.dart';
import 'package:music_box/domain/routine.dart';
import 'package:music_box/core/router/app_router.dart';
import 'package:music_box/main.dart';
import 'package:music_box/data/nfc/phone_nfc.dart';

void usePhoneSize(WidgetTester tester) {
  tester.view.physicalSize = const Size(390 * 3, 844 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
}

/// The app, already onboarded unless told otherwise; fast fake Bluetooth.
Widget app({bool onboarded = true}) => ProviderScope(
  overrides: [
    useSampleDataProvider.overrideWithValue(true),
    initialOnboardedProvider.overrideWithValue(onboarded),
    provisioningServiceProvider.overrideWithValue(
      FakeProvisioningService(step: const Duration(milliseconds: 50)),
    ),
  ],
  child: const MusicBoxApp(),
);

/// Lets simulated delays (Bluetooth, network) elapse, then settles.
/// (Spinners animate forever, so this pumps frames instead of settling.)
Future<void> wait(WidgetTester tester, [int ms = 400]) async {
  for (var t = 0; t < ms + 400; t += 50) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> tapVisible(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.pumpAndSettle();
  await tester.tap(f);
}

void main() {
  testWidgets('Fresh launch opens Home and connects a box without an account', (
    tester,
  ) async {
    usePhoneSize(tester);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          provisioningServiceProvider.overrideWithValue(
            FakeProvisioningService(step: const Duration(milliseconds: 50)),
          ),
        ],
        child: const MusicBoxApp(),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Get started'), findsNothing);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(MusicBoxApp)),
    );
    expect(container.read(devicesProvider), isEmpty);
    expect(container.read(nfcCardsProvider), isEmpty);
    expect(container.read(phoneNfcReaderProvider), isA<NfcManagerReader>());

    await tester.tap(find.text('Connect a box'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Allow Bluetooth and search'));
    await wait(tester);
    await tester.tap(find.text('Connect'));
    await wait(tester);
    await tester.tap(find.text('Start confirmation'));
    await wait(tester);
    await tester.enterText(
      find.byType(TextFormField).first,
      'long-enough-password',
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Connect the box'));
    await wait(tester, 600);
    expect(container.read(devicesProvider).single.serial, 'MB-4F21');
    expect(find.text('Wi-Fi set to “Casa_Maria”'), findsOneWidget);
  });

  testWidgets('NFC registers the phone’s UID with no paired box or account', (
    tester,
  ) async {
    usePhoneSize(tester);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          phoneNfcReaderProvider.overrideWithValue(
            FakePhoneNfcReader(uid: '04:12:34:56'),
          ),
        ],
        child: const MusicBoxApp(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('NFC cards'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Register a new card'));
    await wait(tester, 900);
    expect(find.text('Card 04:12:34:56 read'), findsOneWidget);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(MusicBoxApp)),
    );
    expect(container.read(nfcCardsProvider).single.uid, '04:12:34:56');
  });

  testWidgets('NFC explains when the iPhone build needs NFC signing', (
    tester,
  ) async {
    usePhoneSize(tester);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          phoneNfcReaderProvider.overrideWithValue(
            FakePhoneNfcReader(available: PhoneNfcState.signingRequired),
          ),
        ],
        child: const MusicBoxApp(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('NFC cards'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Register a new card'));
    await tester.pumpAndSettle();

    expect(
      find.textContaining('signed with Apple’s NFC Tag Reading'),
      findsOneWidget,
    );
    expect(find.textContaining('Hold the card'), findsNothing);
  });

  testWidgets('A local voice draft can be saved before a box is paired', (
    tester,
  ) async {
    usePhoneSize(tester);
    await tester.pumpWidget(const ProviderScope(child: MusicBoxApp()));
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(MusicBoxApp)),
    );
    container.read(messageDraftProvider.notifier)
      ..setTitle('A voice draft')
      ..setRecording(const Duration(seconds: 3));
    container.read(routerProvider).push(AppRoutes.delivery);
    await tester.pumpAndSettle();

    expect(find.text('Save message'), findsOneWidget);
    await tester.tap(
      find.widgetWithText(FilledButton, DeliveryOption.draft.cta),
    );
    await tester.pumpAndSettle();
    expect(
      container.read(currentMessagesProvider).single.status,
      DeliveryStatus.draft,
    );
    expect(find.text('A voice draft'), findsOneWidget);
  });

  group('Sync rules (spec §6)', () {
    DeliveryStatus statusOf(ProviderContainer c, String id) =>
        c.read(messagesProvider).firstWhere((m) => m.id == id).status;

    test('a message for an offline box waits as Pending, then is Delivered when it reconnects', () async {
      final c = ProviderContainer(
        overrides: [
          useSampleDataProvider.overrideWithValue(true),
          latencyProvider.overrideWithValue(Duration.zero),
        ],
      );
      addTearDown(c.dispose);

      final m = c
          .read(messagesProvider.notifier)
          .submit(
            const MessageDraft(
              recipientDeviceId: 'box-jose',
              title: 'Hi Dad',
              duration: Duration(seconds: 3),
            ),
            senderName: 'Anna',
          );
      expect(statusOf(c, m.id), DeliveryStatus.uploaded);

      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(statusOf(c, m.id), DeliveryStatus.pending);

      c
          .read(devicesProvider.notifier)
          .toggleOnline('box-jose'); // box comes back online
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(statusOf(c, m.id), DeliveryStatus.delivered);
    });

    test('a draft is stored but never sent', () async {
      final c = ProviderContainer(
        overrides: [
          useSampleDataProvider.overrideWithValue(true),
          latencyProvider.overrideWithValue(Duration.zero),
        ],
      );
      addTearDown(c.dispose);
      final m = c
          .read(messagesProvider.notifier)
          .submit(
            const MessageDraft(
              recipientDeviceId: 'box-maria',
              option: DeliveryOption.draft,
              duration: Duration(seconds: 2),
            ),
            senderName: 'Anna',
          );
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(statusOf(c, m.id), DeliveryStatus.draft);
    });
  });

  group('Voice messages expire 24 h after they are played', () {
    final played = DateTime(2026, 11, 17, 10);
    FamilyMessage msg(String id, {DateTime? playedAt, String? card}) =>
        FamilyMessage(
          id: id,
          title: id,
          senderName: 'Anna',
          recipientDeviceId: 'box-maria',
          createdAt: played.subtract(const Duration(hours: 1)),
          duration: const Duration(seconds: 3),
          status: playedAt == null
              ? DeliveryStatus.delivered
              : DeliveryStatus.played,
          playedAt: playedAt,
          nfcCardId: card,
        );

    test('only played messages without a card expire, after 24 h', () {
      final day = played.add(FamilyMessage.lifetimeAfterPlay);
      expect(
        msg('a', playedAt: played).isExpired(
          day.subtract(const Duration(minutes: 1)),
        ),
        isFalse,
      );
      expect(msg('a', playedAt: played).isExpired(day), isTrue);
      expect(
        msg('b').isExpired(played.add(const Duration(days: 30))),
        isFalse,
      );
      expect(
        msg('c', playedAt: played, card: 'card-1').isExpired(
          played.add(const Duration(days: 30)),
        ),
        isFalse,
      );
    });

    test('expired messages leave the Messages list', () {
      final c = ProviderContainer(
        overrides: [
          useSampleDataProvider.overrideWithValue(true),
          clockProvider.overrideWithValue(
            () => played.add(const Duration(hours: 25)),
          ),
        ],
      );
      addTearDown(c.dispose);
      c.read(messagesProvider.notifier).hydrate([
        msg('old', playedAt: played),
        msg('recent', playedAt: played.add(const Duration(hours: 20))),
        msg('unplayed'),
        msg('on a card', playedAt: played, card: 'card-1'),
      ]);
      expect(
        c.read(currentMessagesProvider).map((m) => m.id).toSet(),
        {'recent', 'unplayed', 'on a card'},
      );
    });
  });

  group('Routine', () {
    const r = Routine(
      id: 'x',
      name: 'Morning',
      hour: 9,
      minute: 0,
      weekdays: {1, 2, 3, 4, 5},
      contentLabel: 'Playlist',
      duration: Duration(minutes: 30),
      isActive: true,
    );

    test('labels its days', () {
      expect(r.daysLabel, 'Weekdays');
      expect(r.timeLabel, '09:00');
    });

    test('a paused routine resumes after its pause', () {
      final monday = DateTime(2026, 11, 16, 8);
      final paused = r.copyWith(pausedUntil: DateTime(2026, 11, 23, 0));
      expect(paused.isPausedAt(monday), isTrue);
      expect(paused.nextRun(monday), DateTime(2026, 11, 23, 9));
    });

    test('skips the weekend when computing the next run', () {
      final friday = DateTime(2026, 11, 20, 10); // after 09:00 on a Friday
      expect(r.nextRun(friday), DateTime(2026, 11, 23, 9)); // Monday
      expect(r.copyWith(isActive: false).nextRun(friday), isNull);
    });
  });

  testWidgets('Home shows the box, its status and recent messages', (
    tester,
  ) async {
    usePhoneSize(tester);
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();

    expect(find.text("Maria's Music Box"), findsOneWidget);
    expect(find.text('Online'), findsOneWidget);
    expect(find.text('Recent messages'), findsOneWidget);
    expect(find.text('Good morning, Mum'), findsOneWidget);
  });

  testWidgets('Library → Music → Moon River', (tester) async {
    usePhoneSize(tester);
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();

    await tester.tap(find.text('Library').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Music'));
    await tester.pumpAndSettle();
    expect(find.text('Bésame mucho'), findsOneWidget);

    await tester.tap(find.text('Moon River'));
    await tester.pumpAndSettle();
    expect(find.text('Andy Williams · 1962'), findsOneWidget);
    expect(find.text('Already on the box'), findsOneWidget);
  });

  testWidgets('Record → Preview → Send now delivers to an online box', (
    tester,
  ) async {
    usePhoneSize(tester);
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();

    await tester.tap(find.text('New message'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    for (var i = 0; i < 25; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('Recording'), findsOneWidget);

    await tester.tap(find.byTooltip('Finish recording'));
    await tester.pumpAndSettle();
    expect(find.text('Review message'), findsOneWidget);

    await tester.enterText(
      find.byType(TextFormField).first,
      'Hello from the test',
    );
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(find.text('How should it arrive?'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, 'Send now'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Hello from the test'), findsOneWidget);
    expect(find.text('Uploaded'), findsOneWidget);

    await tester.pump(const Duration(seconds: 1));
    final tile = find
        .ancestor(
          of: find.text('Hello from the test'),
          matching: find.byType(Row),
        )
        .first;
    expect(
      find.descendant(of: tile, matching: find.text('Delivered')),
      findsOneWidget,
    );
    await tester.pump(const Duration(seconds: 5)); // let the snackbar finish
  });

  testWidgets('Record a memory → Save adds it to Memories and sends it to the box', (
    tester,
  ) async {
    usePhoneSize(tester);
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    final c = ProviderScope.containerOf(
      tester.element(find.byType(MusicBoxApp)),
    );
    final before = c
        .read(libraryProvider)
        .where((i) => i.category == LibraryCategory.memories)
        .length;

    await tester.tap(find.text('New memory'));
    await tester.pump();
    for (var i = 0; i < 25; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('Recording'), findsOneWidget);
    expect(find.text('Up to 30:00'), findsOneWidget);

    await tester.tap(find.byTooltip('Finish recording'));
    await tester.pumpAndSettle();
    expect(find.text('Save memory'), findsWidgets);

    // A title is required.
    await tester.tap(find.widgetWithText(FilledButton, 'Save memory'));
    await tester.pumpAndSettle();
    expect(find.text('Give the memory a title.'), findsOneWidget);

    await tester.enterText(find.byType(TextFormField).first, 'The day we met');
    await tester.enterText(find.byType(TextFormField).at(2), '1962');
    await tester.tap(find.widgetWithText(FilledButton, 'Save memory'));
    await wait(tester, 2000);

    final memories = c
        .read(libraryProvider)
        .where((i) => i.category == LibraryCategory.memories)
        .toList();
    expect(memories.length, before + 1);
    final saved = memories.firstWhere((i) => i.title == 'The day we met');
    expect(saved.year, 1962);
    expect(saved.duration, greaterThan(Duration.zero));
    expect(saved.availability, isNot(Availability.notOnDevice));
    expect(find.text('The day we met'), findsOneWidget); // on the Memories page
    await tester.pump(const Duration(seconds: 5)); // let the snackbar finish
  });

  testWidgets('Leaving an unsaved memory asks before discarding it', (
    tester,
  ) async {
    usePhoneSize(tester);
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    ProviderScope.containerOf(tester.element(find.byType(MusicBoxApp)))
        .read(routerProvider)
        .push(
          AppRoutes.saveMemory,
          extra: (duration: const Duration(seconds: 20), path: null),
        );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Discard'));
    await tester.pumpAndSettle();
    expect(find.text('Discard this memory?'), findsOneWidget);
    await tester.tap(find.text('Keep it'));
    await tester.pumpAndSettle();
    expect(find.text('Save memory'), findsWidgets);

    // System back is intercepted too.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Discard this memory?'), findsOneWidget);
    await tester.tap(find.text('Discard'));
    await tester.pumpAndSettle();
    expect(find.text('Save memory'), findsNothing);
  });

  testWidgets('Main tabs lay out without overflow at 160% text size', (
    tester,
  ) async {
    usePhoneSize(tester);
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    for (final tab in ['Library', 'Messages', 'Routines', 'More', 'Home']) {
      await tester.tap(find.text(tab).last);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: '$tab overflowed');
    }
    await tester.tap(find.text('Library').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Music'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Moon River'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  test('the onboarding profile renames the box', () {
    final c = ProviderContainer(
      overrides: [useSampleDataProvider.overrideWithValue(true)],
    );
    addTearDown(c.dispose);
    c
        .read(profilesProvider.notifier)
        .updatePrimary(
          name: 'Carmen',
          language: 'English',
          genres: const ['Copla'],
        );
    expect(c.read(currentProfileProvider).name, 'Carmen');
    expect(c.read(currentDeviceProvider).name, "Carmen's Music Box");
  });

  testWidgets(
    'First run: Welcome → account → profile → Bluetooth setup → Home',
    (tester) async {
      usePhoneSize(tester);
      await tester.pumpWidget(app(onboarded: false));
      await tester.pumpAndSettle();
      expect(find.text('Get started'), findsOneWidget);

      await tapVisible(tester, find.text('Get started'));
      await tester.pumpAndSettle();
      // Google/Apple come first, so the email fields may be below the fold.
      for (final (hint, value) in const [
        ('Your name', 'Anna García'),
        ('you@example.com', 'anna@example.com'),
        ('At least 8 characters', 'secret-123'),
        ('Type it again', 'secret-123'),
      ]) {
        final field = find.widgetWithText(TextFormField, hint);
        await tester.scrollUntilVisible(
          field,
          120,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.enterText(field, value);
      }
      await tester.scrollUntilVisible(
        find.byType(Checkbox),
        120,
        scrollable: find.byType(Scrollable).first,
      );
      await tapVisible(tester, find.byType(Checkbox));
      await tester.pump();
      await tester.tap(find.text('Create account').last);
      await tester.pumpAndSettle();

      expect(find.text('Who is it for?'), findsOneWidget);
      await tester.enterText(find.byType(TextFormField).first, 'Carmen');
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Allow Bluetooth and search'));
      await wait(tester);
      expect(find.text('Music Box MB-4F21'), findsOneWidget);
      expect(find.text('Already linked to another family'), findsOneWidget);
      await tester.tap(find.text('Connect'));
      await wait(tester);
      expect(find.text('Press a button on the box'), findsOneWidget);
      await tester.tap(find.text('I pressed it'));
      await wait(tester);

      // Wrong password: the box can't join and the error is explained.
      await tester.enterText(find.byType(TextFormField).first, 'short');
      await tester.tap(find.widgetWithText(FilledButton, 'Connect the box'));
      await wait(tester, 600);
      expect(find.textContaining('couldn’t join'), findsOneWidget);

      await tester.enterText(
        find.byType(TextFormField).first,
        'long-enough-password',
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Connect the box'));
      await wait(tester, 600);
      expect(find.text("Carmen's Music Box is ready"), findsOneWidget);

      await tester.tap(find.text('Go to the dashboard'));
      await tester.pumpAndSettle();
      expect(find.text("Carmen's Music Box"), findsOneWidget);
      expect(find.textContaining(', Anna'), findsOneWidget);
    },
  );

  testWidgets('Routines: toggle, create, pause and delete', (tester) async {
    usePhoneSize(tester);
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Routines').last);
    await tester.pumpAndSettle();
    expect(find.text('Morning music'), findsOneWidget);

    await tester.tap(find.byType(Switch).first);
    await tester.pumpAndSettle();
    expect(find.textContaining('Off · Every day'), findsOneWidget);

    await tester.tap(find.byTooltip('New routine'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save routine'));
    await tester.pump();
    expect(find.text('Give the routine a name.'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField).first, 'Tea time');
    await tester.tap(find.text('Save routine'));
    await tester.pumpAndSettle();
    expect(find.text('Tea time'), findsOneWidget);
    expect(find.textContaining('Next:'), findsOneWidget);
    await tester.pump(
      const Duration(seconds: 5),
    ); // let the "saved" snackbar go

    await tapVisible(tester, find.text('Pause a week'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Paused until'), findsOneWidget);
    expect(find.text('Resume now'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));

    await tapVisible(tester, find.text('Delete'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Delete'));
    await tester.pumpAndSettle();
    expect(find.text('All routines'), findsOneWidget);
    expect(find.text('Tea time'), findsNothing);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('Onboarding screens lay out without overflow at 160% text size', (
    tester,
  ) async {
    usePhoneSize(tester);
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(app(onboarded: false));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: 'Welcome overflowed');
    await tapVisible(tester, find.text('Get started'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: 'Create account overflowed');
  });

  group('Family & permissions (spec §2.5)', () {
    test('critical actions stay with administrators', () {
      final c = ProviderContainer(
        overrides: [useSampleDataProvider.overrideWithValue(true)],
      );
      addTearDown(c.dispose);
      final p = c.read(permissionsProvider.notifier);
      expect(
        p.isAllowed(MemberRole.family, PermissionAction.addPeople),
        isFalse,
      );
      expect(
        p.isAllowed(MemberRole.family, PermissionAction.changeSettings),
        isFalse,
      );
      expect(
        p.isAllowed(MemberRole.caregiver, PermissionAction.addPeople),
        isFalse,
      );
      expect(
        p.isAllowed(MemberRole.caregiver, PermissionAction.changeSettings),
        isFalse,
      );
      p.set(MemberRole.caregiver, PermissionAction.changeSettings, true);
      expect(
        p.isAllowed(MemberRole.caregiver, PermissionAction.changeSettings),
        isTrue,
      );
      expect(
        PermissionPolicy.ruleFor(
          MemberRole.family,
          PermissionAction.deleteMessages,
        ),
        isA<OwnOnly>(),
      );
    });

    test('the last administrator cannot be demoted', () {
      final c = ProviderContainer(
        overrides: [useSampleDataProvider.overrideWithValue(true)],
      );
      addTearDown(c.dispose);
      expect(
        c.read(familyProvider.notifier).setRole('u-anna', MemberRole.family),
        isNotNull,
      );
      expect(
        c
            .read(familyProvider.notifier)
            .setRole('u-javier', MemberRole.administrator),
        isNull,
      );
      expect(
        c.read(familyProvider.notifier).setRole('u-anna', MemberRole.family),
        isNull,
      );
    });

    test('duplicate invitations are refused', () {
      final c = ProviderContainer(
        overrides: [useSampleDataProvider.overrideWithValue(true)],
      );
      addTearDown(c.dispose);
      final inv = c.read(invitationsProvider.notifier);
      expect(
        inv.invite(
          email: 'javier@example.com',
          role: MemberRole.family,
          deviceIds: {'box-maria'},
        ),
        isNotNull,
      );
      expect(
        inv.invite(
          email: 'Carlos@example.com',
          role: MemberRole.family,
          deviceIds: {'box-maria'},
        ),
        isNotNull,
      );
      expect(
        inv.invite(
          email: 'new@example.com',
          role: MemberRole.caregiver,
          deviceIds: {'box-maria'},
        ),
        isNull,
      );
    });
  });

  test(
    'a registered card starts without content and can open a category',
    () async {
      final c = ProviderContainer(
        overrides: [
          useSampleDataProvider.overrideWithValue(true),
          latencyProvider.overrideWithValue(Duration.zero),
        ],
      );
      addTearDown(c.dispose);
      final store = c.read(nfcCardsProvider.notifier);
      final card = await store.registerNext();
      expect(card.isLinked, isFalse);
      store.linkCategory(card.id, LibraryCategory.memories);
      final linked = store.byId(card.id);
      expect(linked.mode, CardMode.category);
      expect(linked.contentSummary, 'Memories · browse with the dial');
    },
  );

  testWidgets('More → Family: change a role and invite someone', (
    tester,
  ) async {
    usePhoneSize(tester);
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    await tester.tap(find.text('More').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Family members'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Javier'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Caregiver').last);
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(195, 40)); // close the sheet
    await tester.pumpAndSettle();
    final javierRow = find
        .ancestor(of: find.text('Javier'), matching: find.byType(Row))
        .first;
    expect(
      find.descendant(of: javierRow, matching: find.text('Caregiver')),
      findsOneWidget,
    );

    await tester.tap(find.byTooltip('Invite someone'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), 'not-an-email');
    await tester.tap(find.text('Send invitation'));
    await tester.pump();
    expect(find.text('Enter a valid email address.'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField), 'pilar@example.com');
    await tester.tap(find.text('Send invitation'));
    await tester.pumpAndSettle();
    expect(find.text('pilar@example.com'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets(
    'Device: register an NFC card, assign a category, test the connection offline',
    (tester) async {
      usePhoneSize(tester);
      await tester.pumpWidget(app());
      await tester.pumpAndSettle();
      await tester.tap(find.text('NFC cards')); // quick action on Home
      await tester.pumpAndSettle();
      expect(find.text('Register a new card'), findsOneWidget);

      await tester.tap(find.text('Register a new card'));
      await tester.pumpAndSettle();
      expect(find.text('How do you want to read it?'), findsOneWidget);
      await tester.tap(find.text('Place it on the box'));
      await wait(tester, 1500);
      expect(find.textContaining('What should'), findsOneWidget);
      await tester.drag(
        find.byType(ListView).last,
        const Offset(0, -800),
      ); // scroll the sheet to its end
      await tester.pumpAndSettle();
      await tester.tap(find.text('Well-being'));
      await tester.pumpAndSettle();
      expect(find.text('Well-being · browse with the dial'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));

      // Box goes offline, then the diagnosis explains it.
      final container = ProviderScope.containerOf(
        tester.element(find.byType(Scaffold).first),
      );
      container.read(devicesProvider.notifier).toggleOnline('box-maria');
      container.read(routerProvider).go(AppRoutes.connection);
      await tester.pumpAndSettle();
      await tapVisible(tester, find.text('Run connection test'));
      await wait(tester, 2500);
      expect(find.text('Box heartbeat'), findsOneWidget);
    },
  );

  testWidgets(
    'More and Device screens lay out without overflow at 160% text size',
    (tester) async {
      usePhoneSize(tester);
      tester.platformDispatcher.textScaleFactorTestValue = 1.6;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(app());
      await tester.pumpAndSettle();
      final router = ProviderScope.containerOf(
        tester.element(find.byType(Scaffold).first),
      ).read(routerProvider);
      for (final path in [
        AppRoutes.family,
        AppRoutes.permissions,
        AppRoutes.device,
        AppRoutes.nfcCards,
        AppRoutes.dial,
        AppRoutes.deviceSettings,
        AppRoutes.connection,
        AppRoutes.invite,
      ]) {
        router.go(path);
        await tester.pumpAndSettle();
        final e = tester.takeException();
        expect(e, isNull, reason: '$path overflowed');
      }
    },
  );
}

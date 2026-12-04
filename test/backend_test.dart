import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_box/data/audio/audio_capture.dart';
import 'package:music_box/data/backend/backend.dart';
import 'package:music_box/data/backend/mappers.dart';
import 'package:music_box/data/box_store.dart';
import 'package:music_box/data/family_store.dart';
import 'package:music_box/data/provisioning.dart';
import 'package:music_box/data/remote_sync.dart';
import 'package:music_box/data/stores.dart';
import 'package:music_box/domain/box.dart';
import 'package:music_box/domain/family.dart';
import 'package:music_box/domain/library.dart';
import 'package:music_box/domain/message.dart';
import 'package:music_box/domain/routine.dart';
import 'package:music_box/features/recording/recorder_controller.dart';
import 'package:music_box/features/onboarding/pairing_controller.dart';

import 'support/fake_remote_backend.dart';

final now = DateTime(2026, 11, 17, 10, 30);

ProviderContainer remote(
  FakeRemoteBackend backend, {
  List<Object> extra = const [],
}) {
  final c = ProviderContainer(
    overrides: [
      backendProvider.overrideWithValue(backend),
      clockProvider.overrideWithValue(() => now),
      ...extra.cast(),
    ],
  );
  addTearDown(c.dispose);
  return c;
}

Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 10));

void main() {
  group('Row mappers (match supabase/migrations)', () {
    test('a message row becomes a FamilyMessage and back', () {
      final m = Mappers.message({
        'id': '7d9f5a2e-1c3b-4d5e-8f90-1234567890ab',
        'device_id': 'dev-1',
        'sender_name': 'Javier',
        'title': 'Hello',
        'description': '',
        'duration_ms': 32000,
        'status': 'pending',
        'created_at': '2026-11-17T09:00:00Z',
        'scheduled_for': null,
        'audio_path': 'fam/messages/a.m4a',
      });
      expect(m.status, DeliveryStatus.pending);
      expect(m.duration, const Duration(seconds: 32));
      expect(m.audioPath, 'fam/messages/a.m4a');
      final row = Mappers.messageRow(
        'fam-1',
        m,
        audioPath: 'fam/messages/a.m4a',
      );
      expect(row['id'], m.id);
      expect(row['status'], 'uploaded'); // the server decides pending/uploaded
      expect(row['duration_ms'], 32000);
    });

    test(
      'a routine keeps its minute of day, weekdays and snake_case enums',
      () {
        const r = Routine(
          id: '7d9f5a2e-1c3b-4d5e-8f90-1234567890ab',
          name: 'Tea',
          hour: 17,
          minute: 5,
          weekdays: {5, 1, 3},
          contentLabel: 'Calm',
          contentKind: RoutineContentKind.category,
          duration: Duration(minutes: 30),
          isActive: true,
          missedPolicy: MissedPolicy.playLate,
        );
        final row = Mappers.routineRow('fam', 'dev', r);
        expect(row['minute_of_day'], 17 * 60 + 5);
        expect(row['weekdays'], [1, 3, 5]);
        expect(row['missed_policy'], 'play_late');
        final back = Mappers.routine({...row, 'id': r.id, 'last_run_at': null});
        expect(back.timeLabel, '17:05');
        expect(back.missedPolicy, MissedPolicy.playLate);
        expect(back.contentKind, RoutineContentKind.category);
      },
    );

    test('box settings round-trip', () {
      const s = BoxSettings(
        maxVolume: 55,
        quietHours: false,
        playbackOrder: PlaybackOrder.inOrder,
        missedRoutines: MissedPolicy.playLate,
      );
      final row = Mappers.settingsRow(s);
      expect(row['playback_order'], 'in_order');
      final back = Mappers.settings(row);
      expect(back.maxVolume, 55);
      expect(back.quietHours, isFalse);
      expect(back.missedRoutines, MissedPolicy.playLate);
    });

    test('a device is online only if it reported in the last 2 minutes', () {
      Map<String, dynamic> row(DateTime? seen) => {
        'id': 'd',
        'name': 'Box',
        'serial': 'MB-1',
        'room': '',
        'storage_used_bytes': 2100000000,
        'storage_total_bytes': 8000000000,
        'last_seen_at': seen?.toUtc().toIso8601String(),
        'claimed_at': '2026-11-01T00:00:00Z',
      };
      expect(
        Mappers.device(
          row(now.subtract(const Duration(seconds: 50))),
          now: now,
        ).isOnline,
        isTrue,
      );
      expect(
        Mappers.device(
          row(now.subtract(const Duration(minutes: 3))),
          now: now,
        ).isOnline,
        isFalse,
      );
      expect(Mappers.device(row(null), now: now).isOnline, isFalse);
      expect(
        Mappers.device(row(null), now: now).storageUsedGb,
        closeTo(2.1, 0.001),
      );
    });

    test('cards: category cards never carry a direct label and vice versa', () {
      final row = Mappers.cardRow(
        const NfcCard(
          id: 'c',
          uid: 'u',
          name: 'The 60s',
          colorValue: 1,
          isActive: true,
          mode: CardMode.category,
          category: LibraryCategory.music,
          contentLabel: 'stale',
        ),
      );
      expect(row['content_label'], isNull);
      expect(row['category'], 'music');
      expect(Mappers.availability('on_device'), Availability.onDevice);
      expect(
        Mappers.dial({
          'label': 'Family messages',
          'kind': 'family_messages',
          'category': null,
        }).shortLabel,
        'Messages',
      );
    });

    test('permission overrides and invitations', () {
      final o = Mappers.permissionOverrides([
        {'role': 'caregiver', 'action': 'change_settings', 'allowed': true},
      ]);
      expect(
        o[(MemberRole.caregiver, PermissionAction.changeSettings)],
        isTrue,
      );
      final row = Mappers.invitationRow(
        'fam',
        Invitation(
          email: 'a@b.co',
          role: MemberRole.caregiver,
          sentAt: now,
          deviceIds: const {'d1'},
        ),
      );
      expect(row['role'], 'caregiver');
      expect(row['device_ids'], ['d1']);
    });
  });

  group('Supabase mode (with an in-memory server)', () {
    test(
      'stores start empty; sign-in loads the family and listens for changes',
      () async {
        final backend = FakeRemoteBackend(snapshot: sampleSnapshot(now));
        final c = remote(backend);
        expect(c.read(messagesProvider), isEmpty);
        expect(
          c.read(currentDeviceProvider).id,
          '',
        ); // placeholder until loaded

        expect(await c.read(remoteSyncProvider.notifier).load(), isTrue);
        expect(c.read(sessionProvider).familyId, 'fam-1');
        expect(c.read(sessionProvider).userName, 'Anna');
        expect(c.read(currentDeviceProvider).name, "Carmen's Music Box");
        expect(c.read(boxSettingsProvider).maxVolume, 60);
        expect(backend.calls, contains('watch:fam-1'));

        // The box reports Delivered → the app updates in real time.
        final msg = c.read(messagesProvider).single;
        backend.changes.add(
          MessageChanged(msg.copyWith(status: DeliveryStatus.delivered)),
        );
        await settle();
        expect(
          c.read(messagesProvider).single.status,
          DeliveryStatus.delivered,
        );
      },
    );

    test('removing a box asks the server, then the box and its messages are gone', () async {
      final backend = FakeRemoteBackend(snapshot: sampleSnapshot(now));
      final c = remote(backend);
      await c.read(remoteSyncProvider.notifier).load();
      expect(c.read(currentDeviceProvider).id, 'dev-1');
      expect(c.read(messagesProvider), isNotEmpty);

      await c.read(devicesProvider.notifier).remove('dev-1');
      expect(backend.removedDevices, ['dev-1']);
      expect(c.read(devicesProvider), isEmpty);

      await c.read(remoteSyncProvider.notifier).load(); // as the screen does
      expect(c.read(currentDeviceProvider).id, ''); // "Connect a box"
      expect(c.read(messagesProvider), isEmpty);
    });

    test('messages and boxes deleted on the server disappear live', () async {
      final backend = FakeRemoteBackend(snapshot: sampleSnapshot(now));
      final c = remote(backend);
      await c.read(remoteSyncProvider.notifier).load();
      final msg = c.read(messagesProvider).single;

      backend.changes.add(MessageRemoved(msg.id)); // deleted, or expired
      await settle();
      expect(c.read(messagesProvider), isEmpty);
      backend.changes.add(const MessageRemoved('not-ours')); // other families' deletes carry only an id
      await settle();

      backend.changes.add(const DeviceRemoved('dev-1')); // removed from another phone
      await settle();
      expect(c.read(devicesProvider), isEmpty);
    });

    test('a new account without a family goes on to onboarding', () async {
      final c = remote(FakeRemoteBackend());
      expect(await c.read(remoteSyncProvider.notifier).load(), isFalse);
    });

    test('sending uploads the recording and takes the server status', () async {
      final backend = FakeRemoteBackend(snapshot: sampleSnapshot(now));
      final c = remote(backend);
      await c.read(remoteSyncProvider.notifier).load();
      final draft = const MessageDraft(
        recipientDeviceId: 'dev-1',
        title: 'Te quiero',
        duration: Duration(seconds: 5),
      ).copyWith(localAudioPath: '/tmp/message.m4a');
      final local = c
          .read(messagesProvider.notifier)
          .submit(draft, senderName: 'Anna');
      expect(Mappers.isUuid(local.id), isTrue); // same id on phone and server
      expect(local.status, DeliveryStatus.uploaded);
      await settle();
      expect(backend.sentAudioPaths, ['/tmp/message.m4a']);
      expect(
        c.read(messagesProvider).firstWhere((m) => m.id == local.id).status,
        DeliveryStatus.pending,
      );
    });

    test('if the server refuses, the message stays as a draft and the reason is shown', () async {
      final backend = FakeRemoteBackend(
        snapshot: sampleSnapshot(now),
        failSends: true,
      );
      final c = remote(backend);
      await c.read(remoteSyncProvider.notifier).load();
      final local = c
          .read(messagesProvider.notifier)
          .submit(
            const MessageDraft(
              recipientDeviceId: 'dev-1',
              title: 'x',
              duration: Duration(seconds: 2),
            ),
            senderName: 'Anna',
          );
      await settle();
      expect(
        c.read(messagesProvider).firstWhere((m) => m.id == local.id).status,
        DeliveryStatus.draft,
      );
      expect(c.read(syncIssuesProvider), contains('permission'));
    });

    test('routines, permissions and settings are written through', () async {
      final backend = FakeRemoteBackend(snapshot: sampleSnapshot(now));
      final c = remote(backend);
      await c.read(remoteSyncProvider.notifier).load();
      final routines = c.read(routinesProvider.notifier);
      final id = routines.newId();
      routines.save(
        Routine(
          id: id,
          name: 'Tea',
          hour: 17,
          minute: 0,
          weekdays: const {1},
          contentLabel: 'Calm',
          duration: const Duration(minutes: 15),
          isActive: true,
        ),
      );
      routines.pauseFor(id, const Duration(days: 7));
      c
          .read(permissionsProvider.notifier)
          .set(MemberRole.family, PermissionAction.changeRoutines, true);
      c.read(boxSettingsProvider.notifier)
        ..update((s) => s.copyWith(maxVolume: 80))
        ..update(
          (s) => s.copyWith(maxVolume: 85),
        ); // slider: only the last value is sent
      await Future<void>.delayed(const Duration(milliseconds: 700));
      expect(backend.savedRoutines.length, 2);
      expect(backend.savedRoutines.last.pausedUntil, isNotNull);
      expect(Mappers.isUuid(id), isTrue);
      expect(
        backend.calls,
        contains('setPermission:family.changeRoutines=true'),
      );
      expect(backend.calls.where((x) => x.startsWith('updateSettings')), [
        'updateSettings:85',
      ]);
    });

    test('registering a card waits for the box to report it', () async {
      final backend = FakeRemoteBackend(snapshot: sampleSnapshot(now));
      final c = remote(backend);
      await c.read(remoteSyncProvider.notifier).load();
      final future = c.read(nfcCardsProvider.notifier).registerNext();
      await settle();
      expect(backend.calls, contains('startCardRegistration:dev-1'));
      backend.changes.add(
        const CardChanged(
          NfcCard(
            id: 'card-9',
            uid: '04:AA',
            name: 'New card 1',
            colorValue: 0xFFE6DCCF,
            isActive: true,
          ),
        ),
      );
      final card = await future;
      expect(card.uid, '04:AA');
      expect(c.read(nfcCardsProvider).map((x) => x.id), ['card-9']);
    });

    test(
      'pairing claims the box on the server and hands the secret to it',
      () async {
        final backend = FakeRemoteBackend(snapshot: sampleSnapshot(now));
        final ble = _RecordingProvisioning();
        final c = remote(
          backend,
          extra: [provisioningServiceProvider.overrideWithValue(ble)],
        );
        await c.read(remoteSyncProvider.notifier).load();
        final sub = c.listen(pairingProvider, (_, _) {}); // keep it alive
        addTearDown(sub.close);
        final pairing = c.read(pairingProvider.notifier);
        pairing.allowBluetoothAndScan();
        await settle();
        await pairing.select(FakeProvisioningService.boxes.first);
        await pairing.confirmPressed();
        expect(backend.claimed, (serial: 'MB-4F21', claimCode: 'CLAIM-1234'));
        pairing.connectWifi(ssid: 'Casa', password: 'long-enough');
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(ble.cloud?.deviceSecret, 'secret-64');
        expect(ble.cloud?.apiUrl, endsWith('/functions/v1/device-sync'));
        expect(c.read(pairingProvider).phase, PairingPhase.done);
      },
    );

    Future<({FakeRemoteBackend backend, _RecordingProvisioning ble})> pairAgain(
      FoundBox box,
    ) async {
      final backend = FakeRemoteBackend(snapshot: sampleSnapshot(now));
      final ble = _RecordingProvisioning();
      final c = remote(
        backend,
        extra: [provisioningServiceProvider.overrideWithValue(ble)],
      );
      await c.read(remoteSyncProvider.notifier).load();
      final sub = c.listen(pairingProvider, (_, _) {});
      addTearDown(sub.close);
      final pairing = c.read(pairingProvider.notifier);
      pairing.allowBluetoothAndScan();
      await settle();
      await pairing.select(box, reconfigure: true);
      await pairing.confirmPressed();
      pairing.connectWifi(ssid: 'Casa', password: 'long-enough');
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(c.read(pairingProvider).phase, PairingPhase.done);
      return (backend: backend, ble: ble);
    }

    test('"Pair again" on a box that still has its credentials only changes '
        'the Wi-Fi', () async {
      final r = await pairAgain(
        const FoundBox(id: 'b', serial: 'MB-4F21', signal: 1, claimed: true),
      );
      expect(r.backend.claimed, isNull);
      expect(r.ble.cloud, isNull);
    });

    test('"Pair again" on a factory-reset box links it again and hands it a '
        'new secret', () async {
      final r = await pairAgain(
        const FoundBox(id: 'b', serial: 'MB-4F21', signal: 1),
      );
      expect(r.backend.claimed, (serial: 'MB-4F21', claimCode: 'CLAIM-1234'));
      expect(r.ble.cloud?.deviceSecret, 'secret-64');
    });
  });

  group('Recorder', () {
    test('refused microphone permission is reported, not crashed', () async {
      final c = ProviderContainer(
        overrides: [
          audioCaptureFactoryProvider.overrideWithValue(_DeniedCapture.new),
        ],
      );
      addTearDown(c.dispose);
      final sub = c.listen(recorderProvider, (_, _) {});
      addTearDown(sub.close);
      await c.read(recorderProvider.notifier).start();
      expect(c.read(recorderProvider).permissionDenied, isTrue);
      expect(c.read(recorderProvider).status, RecorderStatus.idle);
    });
  });
}

class _DeniedCapture extends FakeAudioCapture {
  @override
  Future<bool> ensurePermission() async => false;
}

class _RecordingProvisioning extends FakeProvisioningService {
  _RecordingProvisioning() : super(step: Duration.zero);
  CloudCredentials? cloud;

  @override
  Stream<ProvisioningStep> provision({
    required String ssid,
    required String password,
    CloudCredentials? cloud,
  }) {
    this.cloud = cloud;
    return super.provision(ssid: ssid, password: password, cloud: cloud);
  }
}

import 'dart:async';

import 'package:music_box/data/audio/picked_audio.dart';
import 'package:music_box/data/backend/backend.dart';
import 'package:music_box/domain/box.dart';
import 'package:music_box/domain/device.dart';
import 'package:music_box/domain/family.dart';
import 'package:music_box/domain/library.dart';
import 'package:music_box/domain/message.dart';
import 'package:music_box/domain/routine.dart';

/// A "server" in memory: behaves like the Supabase backend (isRemote = true)
/// and records every call so tests can check what the app sent.
class FakeRemoteBackend extends LocalBackend {
  FakeRemoteBackend({
    this.snapshot,
    this.failSends = false,
    this.failAddCard = false,
    this.signedIn = true,
  });

  FamilySnapshot? snapshot;
  bool failSends;
  bool failAddCard;

  /// False until a sign-in call succeeds (to test the sign-in screens).
  bool signedIn;
  final uploads = <({AudioItem item, PickedAudio file, String familyId})>[];
  final addedCards = <({String familyId, String deviceId, NfcCard card})>[];
  final calls = <String>[];
  final changes = StreamController<RemoteChange>.broadcast();
  final sentAudioPaths = <String?>[];
  final savedRoutines = <Routine>[];
  ({String serial, String claimCode})? claimed;

  @override
  bool get isRemote => true;
  @override
  bool get hasSession => signedIn;
  @override
  String? get currentUserId => signedIn ? 'u-anna' : null;
  @override
  String? get currentUserName => signedIn ? 'Anna García' : null;
  @override
  String? get currentUserEmail => signedIn ? 'anna@example.com' : null;

  @override
  Future<bool> waitForSession({
    Duration timeout = const Duration(seconds: 30),
  }) async {
    calls.add('waitForSession');
    return signedIn;
  }

  @override
  Future<AudioItem> uploadAudio({
    required String familyId,
    required AudioItem item,
    required PickedAudio file,
  }) async {
    calls.add('uploadAudio:${file.contentType}');
    uploads.add((item: item, file: file, familyId: familyId));
    return AudioItem(
      id: item.id,
      title: item.title,
      artist: item.artist,
      year: item.year,
      duration: item.duration,
      category: item.category,
      availability: Availability.notOnDevice,
      description: item.description,
      audioPath: '$familyId/library/${item.id}.${file.extension}',
    );
  }

  @override
  Future<void> requestOnDevice({
    required String deviceId,
    required String audioId,
  }) async => calls.add('requestOnDevice:$deviceId');

  @override
  Future<void> addCard({
    required String familyId,
    required String deviceId,
    required NfcCard card,
  }) async {
    calls.add('addCard:${card.uid}');
    if (failAddCard)
      throw const BackendException(
        'You don’t have permission to do this. Ask an administrator.',
      );
    addedCards.add((familyId: familyId, deviceId: deviceId, card: card));
  }

  final removedDevices = <String>[];

  /// Like remove_device: the box and its messages leave the family.
  @override
  Future<void> removeDevice(String deviceId) async {
    calls.add('removeDevice');
    removedDevices.add(deviceId);
    final s = snapshot;
    if (s == null) return;
    snapshot = FamilySnapshot(
      familyId: s.familyId,
      me: s.me,
      members: s.members,
      invitations: s.invitations,
      permissionOverrides: s.permissionOverrides,
      profiles: s.profiles,
      devices: [
        for (final d in s.devices)
          if (d.id != deviceId) d,
      ],
      messages: [
        for (final m in s.messages)
          if (m.recipientDeviceId != deviceId) m,
      ],
      audio: s.audio,
      playlists: s.playlists,
      routines: const [],
      cards: const [],
      dial: const [],
      settings: null,
    );
  }

  @override
  Future<FamilySnapshot?> loadSnapshot() async {
    calls.add('loadSnapshot');
    return snapshot;
  }

  @override
  Stream<RemoteChange> watch(String familyId) {
    calls.add('watch:$familyId');
    return changes.stream;
  }

  @override
  Future<FamilyMessage> sendMessage({
    required String familyId,
    required FamilyMessage message,
    String? localAudioPath,
  }) async {
    calls.add('sendMessage');
    sentAudioPaths.add(localAudioPath);
    if (failSends)
      throw const BackendException(
        'You don’t have permission to do this. Ask an administrator.',
      );
    // The real server marks it Pending when the box is offline (SQL trigger).
    return message.copyWith(
      status: DeliveryStatus.pending,
      audioPath: 'fam/messages/x.m4a',
    );
  }

  @override
  Future<void> saveRoutine({
    required String familyId,
    required String deviceId,
    required Routine routine,
  }) async {
    calls.add('saveRoutine');
    savedRoutines.add(routine);
  }

  @override
  Future<void> startCardRegistration(String deviceId) async =>
      calls.add('startCardRegistration:$deviceId');

  @override
  Future<void> updateCard(NfcCard card) async =>
      calls.add('updateCard:${card.name}');

  @override
  Future<void> updateSettings(String deviceId, BoxSettings s) async =>
      calls.add('updateSettings:${s.maxVolume}');

  @override
  Future<void> setPermission({
    required String familyId,
    required MemberRole role,
    required PermissionAction action,
    required bool allowed,
  }) async => calls.add('setPermission:${role.name}.${action.name}=$allowed');

  @override
  Future<ClaimResult> claimDevice({
    required String familyId,
    required String profileId,
    required String serial,
    required String claimCode,
    required String name,
    String? wifiName,
  }) async {
    claimed = (serial: serial, claimCode: claimCode);
    return const ClaimResult(deviceId: 'dev-1', deviceSecret: 'secret-64');
  }
}

FamilySnapshot sampleSnapshot(DateTime now) {
  const me = FamilyMember(
    id: 'u-anna',
    name: 'Anna García',
    relation: 'Daughter',
    role: MemberRole.administrator,
    email: 'anna@example.com',
    isYou: true,
  );
  return FamilySnapshot(
    familyId: 'fam-1',
    me: me,
    members: const [me],
    invitations: const [],
    permissionOverrides: const {},
    profiles: const [
      ElderlyProfile(
        id: 'prof-1',
        name: 'Carmen',
        deviceId: 'dev-1',
        language: 'Español',
        favouriteGenres: ['Copla'],
      ),
    ],
    devices: [
      MusicBoxDevice(
        id: 'dev-1',
        name: "Carmen's Music Box",
        room: 'Kitchen',
        serial: 'MB-4F21',
        isOnline: false,
        lastSync: now.subtract(const Duration(hours: 1)),
        storageUsedGb: 1,
        storageTotalGb: 8,
        softwareVersion: '1.4.2',
        wifiName: 'Casa',
      ),
    ],
    messages: [
      FamilyMessage(
        id: 'msg-1',
        title: 'Hi Mum',
        senderName: 'Anna',
        recipientDeviceId: 'dev-1',
        createdAt: now.subtract(const Duration(minutes: 5)),
        duration: const Duration(seconds: 20),
        status: DeliveryStatus.pending,
      ),
    ],
    audio: const [],
    playlists: const [],
    routines: const [],
    cards: const [],
    dial: const [],
    settings: const BoxSettings(maxVolume: 60),
  );
}

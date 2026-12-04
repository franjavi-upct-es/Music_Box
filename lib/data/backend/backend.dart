// The app’s contract with the server. Supabase persists data and streams changes.

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/box.dart';
import '../../domain/device.dart';
import '../../domain/family.dart';
import '../../domain/library.dart';
import '../../domain/message.dart';
import '../../domain/routine.dart';
import '../audio/picked_audio.dart';

/// Everything the app needs after signing in, loaded in one go.
@immutable
class FamilySnapshot {
  const FamilySnapshot({
    required this.familyId,
    required this.me,
    required this.members,
    required this.invitations,
    required this.permissionOverrides,
    required this.profiles,
    required this.devices,
    required this.messages,
    required this.audio,
    required this.playlists,
    required this.routines,
    required this.cards,
    required this.dial,
    required this.settings,
  });

  final String familyId;
  final FamilyMember me;
  final List<FamilyMember> members;
  final List<Invitation> invitations;
  final Map<(MemberRole, PermissionAction), bool> permissionOverrides;
  final List<ElderlyProfile> profiles;
  final List<MusicBoxDevice> devices;
  final List<FamilyMessage> messages;
  final List<AudioItem> audio;
  final List<Playlist> playlists;
  final List<Routine> routines;
  final List<NfcCard> cards;
  final List<DialPosition> dial;
  final BoxSettings? settings;
}

/// A change pushed by the server (realtime).
sealed class RemoteChange {
  const RemoteChange();
}

class MessageChanged extends RemoteChange {
  const MessageChanged(this.message);
  final FamilyMessage message;
}

class DeviceChanged extends RemoteChange {
  const DeviceChanged(this.device);
  final MusicBoxDevice device;
}

/// The family (or the server's 24 h expiry) deleted a message.
class MessageRemoved extends RemoteChange {
  const MessageRemoved(this.id);
  final String id;
}

/// An administrator removed a box from the family.
class DeviceRemoved extends RemoteChange {
  const DeviceRemoved(this.id);
  final String id;
}

class CardChanged extends RemoteChange {
  const CardChanged(this.card);
  final NfcCard card;
}

class AudioAvailabilityChanged extends RemoteChange {
  const AudioAvailabilityChanged(this.audioId, this.availability, this.progress);
  final String audioId;
  final Availability availability;
  final double progress;
}

@immutable
class ClaimResult {
  const ClaimResult({required this.deviceId, required this.deviceSecret});
  final String deviceId;

  /// Returned once by the server; sent to the box over Bluetooth, never stored.
  final String deviceSecret;
}

/// A server error worded for people (shown in a snackbar).
class BackendException implements Exception {
  const BackendException(this.message);
  final String message;
  @override
  String toString() => message;
}

abstract class Backend {
  const Backend();

  bool get isRemote;
  bool get hasSession;
  String? get currentUserId;

  /// Name and email of the signed-in account, if known.
  String? get currentUserName => null;
  String? get currentUserEmail => null;

  // Auth ---------------------------------------------------------------------
  Future<void> signUp({required String email, required String password, required String name});
  Future<void> signIn({required String email, required String password});
  Future<void> signOut();

  /// Completes when a session exists (true) or [timeout] passes (false).
  Future<bool> waitForSession({Duration timeout = const Duration(seconds: 30)});

  // Onboarding ---------------------------------------------------------------
  Future<({String familyId, String profileId})> createFamily({
    required String displayName,
    required String profileName,
    required String language,
    required List<String> genres,
    DateTime? birthDate,
  });

  Future<ClaimResult> claimDevice({
    required String familyId,
    required String profileId,
    required String serial,
    required String claimCode,
    required String name,
    String? wifiName,
  });

  Future<String> acceptInvitation({required String token, required String displayName});

  // Data ---------------------------------------------------------------------
  Future<FamilySnapshot?> loadSnapshot();
  Stream<RemoteChange> watch(String familyId);

  // Messages -----------------------------------------------------------------
  /// Uploads the recording (if any) and stores the message. Returns the
  /// server's copy (with its id and initial status).
  Future<FamilyMessage> sendMessage({required String familyId, required FamilyMessage message, String? localAudioPath});
  Future<void> deleteMessage(String id);

  /// Short-lived URL to stream a stored file (preview on the phone).
  Future<String?> audioUrl(String storagePath);

  // Library ------------------------------------------------------------------
  Future<void> requestOnDevice({required String deviceId, required String audioId});
  Future<void> deleteAudio(String id);

  /// Uploads [file] to the family library and stores [item]. Returns the
  /// server's copy (with its storage path).
  Future<AudioItem> uploadAudio({required String familyId, required AudioItem item, required PickedAudio file});
  Future<void> addToPlaylist({required String playlistId, required String audioId});

  // Routines -----------------------------------------------------------------
  Future<void> saveRoutine({required String familyId, required String deviceId, required Routine routine});
  Future<void> deleteRoutine(String id);

  // Box ----------------------------------------------------------------------
  Future<void> renameDevice(String deviceId, String name);

  /// Removes the box from the family (administrators only): its settings,
  /// routines, cards and messages are deleted, and another family can set it up.
  Future<void> removeDevice(String deviceId);
  Future<void> updateCard(NfcCard card);

  /// A card read by the phone (the box gets it on its next sync).
  Future<void> addCard({required String familyId, required String deviceId, required NfcCard card});
  Future<void> deleteCard(String id);
  Future<void> startCardRegistration(String deviceId);
  Future<void> updateDial(String deviceId, int position, DialPosition p);
  Future<void> updateSettings(String deviceId, BoxSettings s);

  // Family -------------------------------------------------------------------
  Future<void> setMemberRole({required String familyId, required String userId, required MemberRole role});
  Future<void> removeMember({required String familyId, required String userId});
  Future<void> invite({required String familyId, required Invitation invitation});
  Future<void> cancelInvitation({required String familyId, required String email});
  Future<void> setPermission({
    required String familyId,
    required MemberRole role,
    required PermissionAction action,
    required bool allowed,
  });
}

/// No cloud connection. Local data is managed by the app stores.
class LocalBackend extends Backend {
  const LocalBackend();

  @override
  bool get isRemote => false;
  @override
  bool get hasSession => false;
  @override
  String? get currentUserId => null;

  @override
  Future<void> signUp({required String email, required String password, required String name}) async {}
  @override
  Future<void> signIn({required String email, required String password}) async {}
  @override
  Future<void> signOut() async {}
  @override
  Future<bool> waitForSession({Duration timeout = const Duration(seconds: 30)}) async => false;

  @override
  Future<({String familyId, String profileId})> createFamily({
    required String displayName,
    required String profileName,
    required String language,
    required List<String> genres,
    DateTime? birthDate,
  }) async => throw const BackendException('A cloud account is required to create a family.');

  @override
  Future<ClaimResult> claimDevice({
    required String familyId,
    required String profileId,
    required String serial,
    required String claimCode,
    required String name,
    String? wifiName,
  }) async => throw const BackendException('A cloud account is required to claim a box.');

  @override
  Future<String> acceptInvitation({required String token, required String displayName}) async =>
      throw const BackendException('A cloud account is required to accept an invitation.');

  @override
  Future<FamilySnapshot?> loadSnapshot() async => null;
  @override
  Stream<RemoteChange> watch(String familyId) => const Stream.empty();

  @override
  Future<FamilyMessage> sendMessage({
    required String familyId,
    required FamilyMessage message,
    String? localAudioPath,
  }) async => message;
  @override
  Future<void> deleteMessage(String id) async {}
  @override
  Future<String?> audioUrl(String storagePath) async => null;

  @override
  Future<void> requestOnDevice({required String deviceId, required String audioId}) async {}
  @override
  Future<void> deleteAudio(String id) async {}
  @override
  Future<AudioItem> uploadAudio({required String familyId, required AudioItem item, required PickedAudio file}) async =>
      item;
  @override
  Future<void> addToPlaylist({required String playlistId, required String audioId}) async {}

  @override
  Future<void> saveRoutine({required String familyId, required String deviceId, required Routine routine}) async {}
  @override
  Future<void> deleteRoutine(String id) async {}

  @override
  Future<void> renameDevice(String deviceId, String name) async {}

  @override
  Future<void> removeDevice(String deviceId) async {}
  @override
  Future<void> updateCard(NfcCard card) async {}
  @override
  Future<void> addCard({required String familyId, required String deviceId, required NfcCard card}) async {}
  @override
  Future<void> deleteCard(String id) async {}
  @override
  Future<void> startCardRegistration(String deviceId) async {}
  @override
  Future<void> updateDial(String deviceId, int position, DialPosition p) async {}
  @override
  Future<void> updateSettings(String deviceId, BoxSettings s) async {}

  @override
  Future<void> setMemberRole({required String familyId, required String userId, required MemberRole role}) async {}
  @override
  Future<void> removeMember({required String familyId, required String userId}) async {}
  @override
  Future<void> invite({required String familyId, required Invitation invitation}) async {}
  @override
  Future<void> cancelInvitation({required String familyId, required String email}) async {}
  @override
  Future<void> setPermission({
    required String familyId,
    required MemberRole role,
    required PermissionAction action,
    required bool allowed,
  }) async {}
}

/// Overridden at launch when a stored account can load its cloud data.
final backendProvider = Provider<Backend>((ref) => const LocalBackend());

/// Lets tests opt in to sample records and simulated hardware.
final useSampleDataProvider = Provider<bool>((ref) => false);

final standaloneProvider = Provider<bool>(
  (ref) => !ref.watch(backendProvider).isRemote && !ref.watch(useSampleDataProvider),
);

/// The last change the server rejected or that could not be sent.
/// The shell shows it as a snackbar; stores keep working offline.
class SyncIssues extends Notifier<String?> {
  @override
  String? build() => null;
  void report(Object error) {
    if (!ref.mounted) return;
    state = error is BackendException
        ? error.message
        : 'Couldn’t save the last change. Check the connection and try again.';
  }

  void clear() => state = null;
}

final syncIssuesProvider = NotifierProvider<SyncIssues, String?>(SyncIssues.new);

/// Runs a server write without blocking the UI; failures go to [syncIssuesProvider].
extension BackendWrite on Ref {
  void remote(Future<void> Function(Backend b) write) {
    final backend = read(backendProvider);
    if (!backend.isRemote) return;
    write(backend).catchError((Object e) {
      if (mounted) read(syncIssuesProvider.notifier).report(e);
    });
  }
}

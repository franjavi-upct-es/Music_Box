// App state as Riverpod Notifiers.
//
// Cloud stores send changes through Backend and receive realtime updates.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/utils/ids.dart';
import '../domain/device.dart';
import '../domain/family.dart';
import '../domain/library.dart';
import '../domain/message.dart';
import '../domain/routine.dart';
import 'audio/local_audio.dart';
import 'audio/picked_audio.dart';
import 'backend/backend.dart';
import 'backend/mappers.dart' show onlineWindow;
import 'mock_seed.dart';

/// Injectable clock so tests can freeze time.
final clockProvider = Provider<DateTime Function()>((ref) => DateTime.now);

/// Simulated latency used by sample-data tests.
final latencyProvider = Provider<Duration>((ref) => const Duration(milliseconds: 900));

extension on Ref {
  bool get isRemote => read(backendProvider).isRemote;
  bool get hasSamples => !isRemote && read(useSampleDataProvider);
}

// ---------------------------------------------------------------- Session --

@immutable
class Session {
  const Session({required this.onboarded, this.userName = '', this.email = '', this.familyId});

  /// False until the first-run setup (spec §2.1) is complete.
  final bool onboarded;
  final String userName;
  final String email;

  /// The family on the server, when there is a cloud account.
  final String? familyId;

  Session copyWith({bool? onboarded, String? userName, String? email, String? familyId}) => Session(
    onboarded: onboarded ?? this.onboarded,
    userName: userName ?? this.userName,
    email: email ?? this.email,
    familyId: familyId ?? this.familyId,
  );
}

/// Whether the app opens on Home (true) or on Welcome. main() sets it from
/// the stored Supabase session; tests override it.
final initialOnboardedProvider = Provider<bool>((ref) => ref.read(standaloneProvider));

class SessionStore extends Notifier<Session> {
  @override
  Session build() =>
      Session(onboarded: ref.read(initialOnboardedProvider), userName: ref.hasSamples ? MockSeed.currentUserName : '');

  void createAccount({required String name, required String email}) {
    final first = name.trim().split(RegExp(r'\s+')).first;
    state = state.copyWith(userName: first.isEmpty ? state.userName : first, email: email.trim());
  }

  void setFamily(String familyId, {FamilyMember? me}) =>
      state = state.copyWith(familyId: familyId, userName: me?.name.split(' ').first, email: me?.email);

  /// Entry point for legacy onboarding tests.
  void signIn() => state = state.copyWith(onboarded: true);

  void completeOnboarding() => state = state.copyWith(onboarded: true);

  /// Back to Welcome (the router redirect takes care of navigation).
  void signOut() {
    ref.remote((b) => b.signOut());
    state = Session(onboarded: false, userName: state.userName);
  }
}

final sessionProvider = NotifierProvider<SessionStore, Session>(SessionStore.new);

// ---------------------------------------------------------------- Devices --

class DevicesStore extends Notifier<List<MusicBoxDevice>> {
  Timer? _presence;

  @override
  List<MusicBoxDevice> build() {
    if (ref.hasSamples) return MockSeed.devices(ref.read(clockProvider)());
    if (!ref.isRemote) return const [];
    // A box that stops reporting goes offline without any event: re-check.
    _presence = Timer.periodic(const Duration(seconds: 30), (_) => _recheckPresence());
    ref.onDispose(() => _presence?.cancel());
    return const [];
  }

  MusicBoxDevice byId(String id) => state.firstWhere((d) => d.id == id);

  void hydrate(List<MusicBoxDevice> devices) => state = devices;

  void apply(MusicBoxDevice d) => state = [
    for (final x in state)
      if (x.id == d.id) d else x,
    if (!state.any((x) => x.id == d.id)) d,
  ];

  void _recheckPresence() {
    final now = ref.read(clockProvider)();
    final next = [for (final d in state) d.copyWith(isOnline: now.difference(d.lastSync) < onlineWindow)];
    if (!listEquals([for (final d in next) d.isOnline], [for (final d in state) d.isOnline])) state = next;
  }

  /// Simulates a status change in sample-data tests.
  void toggleOnline(String id) {
    final now = ref.read(clockProvider)();
    state = [
      for (final d in state)
        if (d.id == id) d.copyWith(isOnline: !d.isOnline, lastSync: d.isOnline ? d.lastSync : now) else d,
    ];
  }

  void rename(String id, String name) {
    state = [
      for (final d in state)
        if (d.id == id) d.copyWith(name: name) else d,
    ];
    ref.remote((b) => b.renameDevice(id, name));
  }

  /// Removes the box from the family. Waits for the server (unlike most
  /// changes) so the screen can show why it refused.
  Future<void> remove(String id) async {
    if (ref.isRemote) await ref.read(backendProvider).removeDevice(id);
    if (ref.mounted) removeLocal(id);
  }

  /// A box removed on the server (by this phone or another one).
  /// Forgets a box (removed on the server). Ids it doesn't hold are ignored:
  /// realtime sends every family's deletions.
  void removeLocal(String id) {
    if (state.any((d) => d.id == id)) state = [for (final d in state) if (d.id != id) d];
  }

  void markSynced(String id) {
    final now = ref.read(clockProvider)();
    state = [
      for (final d in state)
        if (d.id == id && d.isOnline) d.copyWith(lastSync: now) else d,
    ];
  }
}

final devicesProvider = NotifierProvider<DevicesStore, List<MusicBoxDevice>>(DevicesStore.new);

class ProfilesStore extends Notifier<List<ElderlyProfile>> {
  @override
  List<ElderlyProfile> build() => ref.hasSamples ? MockSeed.profiles : const [];

  void hydrate(List<ElderlyProfile> profiles) => state = profiles;

  /// Demo: saves the profile created during onboarding into the primary slot
  /// and renames its box. (With a backend, create_family() does this.)
  void updatePrimary({
    required String name,
    required String language,
    required List<String> genres,
    DateTime? birthDate,
  }) {
    final p = state.first;
    final updated = p.copyWith(name: name.trim(), language: language, favouriteGenres: genres, birthDate: birthDate);
    state = [updated, ...state.skip(1)];
    if (ref.read(devicesProvider).any((d) => d.id == p.deviceId)) {
      ref.read(devicesProvider.notifier).rename(p.deviceId, updated.boxName);
    }
  }
}

final profilesProvider = NotifierProvider<ProfilesStore, List<ElderlyProfile>>(ProfilesStore.new);

/// The profile the app is focused on (first one; a picker comes later).
/// Before the server data arrives it is an empty placeholder.
final currentProfileProvider = Provider<ElderlyProfile>((ref) {
  final profiles = ref.watch(profilesProvider);
  return profiles.isNotEmpty
      ? profiles.first
      : const ElderlyProfile(id: '', name: '', deviceId: '', language: 'Español', favouriteGenres: []);
});

/// The box of the current profile (or a placeholder until one is linked).
final currentDeviceProvider = Provider<MusicBoxDevice>((ref) {
  final profile = ref.watch(currentProfileProvider);
  final devices = ref.watch(devicesProvider);
  return devices.where((d) => d.id == profile.deviceId).firstOrNull ??
      devices.firstOrNull ??
      MusicBoxDevice(
        id: '',
        name: profile.boxName,
        room: '',
        serial: '',
        isOnline: false,
        lastSync: ref.read(clockProvider)(),
        storageUsedGb: 0,
        storageTotalGb: 8,
        softwareVersion: '—',
        wifiName: '—',
      );
});

// --------------------------------------------------------------- Messages --

class MessagesStore extends Notifier<List<FamilyMessage>> {
  @override
  List<FamilyMessage> build() {
    if (!ref.hasSamples) return const [];
    // Demo: when a box comes back online it downloads everything waiting for it.
    ref.listen<List<MusicBoxDevice>>(devicesProvider, (previous, next) {
      for (final device in next) {
        final wasOnline = previous?.where((d) => d.id == device.id).firstOrNull?.isOnline ?? false;
        if (device.isOnline && !wasOnline) _deliverWaiting(device.id);
      }
    });
    return MockSeed.messages(ref.read(clockProvider)());
  }

  void hydrate(List<FamilyMessage> messages) => state = messages;

  /// A change from the server (status updates reported by the box).
  void apply(FamilyMessage m) => _upsert(m);

  /// Forgets a message (deleted or expired on the server). Ids it doesn't
  /// hold are ignored: realtime sends every family's deletions.
  void removeLocal(String id) {
    if (state.any((m) => m.id == id)) state = [for (final m in state) if (m.id != id) m];
  }

  int waitingCountFor(String deviceId) =>
      state.where((m) => m.recipientDeviceId == deviceId && m.status.isWaiting).length;

  /// Saves or sends a composed message. Returns the local copy immediately.
  FamilyMessage submit(MessageDraft draft, {required String senderName}) {
    final now = ref.read(clockProvider)();
    final local = ref.read(standaloneProvider);
    final isDraft = local || draft.option == DeliveryOption.draft;
    final message = FamilyMessage(
      id: draft.existingId ?? newUuid(),
      title: draft.title.trim().isEmpty
          ? (senderName.isEmpty ? 'Voice message' : 'Message from $senderName')
          : draft.title.trim(),
      description: draft.description.trim(),
      senderName: senderName,
      recipientDeviceId: draft.recipientDeviceId!,
      createdAt: now,
      duration: draft.duration,
      audioPath: local && !kIsWeb ? draft.localAudioPath : null,
      status: isDraft ? DeliveryStatus.draft : DeliveryStatus.uploaded,
      scheduledFor: draft.option == DeliveryOption.schedule ? draft.scheduledFor : null,
      nfcCardId: draft.option == DeliveryOption.linkCard ? draft.nfcCardId : null,
    );
    _upsert(message);

    if (ref.isRemote) {
      final familyId = ref.read(sessionProvider).familyId;
      ref
          .read(backendProvider)
          .sendMessage(familyId: familyId!, message: message, localAudioPath: draft.localAudioPath)
          .then(
            (saved) {
              if (ref.mounted) _upsert(saved);
            },
            onError: (Object e) {
              if (!ref.mounted) return;
              // Keep it as a draft so nothing is lost and it can be sent again.
              _upsert(message.copyWith(status: DeliveryStatus.draft));
              ref.read(syncIssuesProvider.notifier).report(e);
            },
          );
    } else if (!isDraft && ref.hasSamples) {
      Future<void>.delayed(ref.read(latencyProvider), () {
        if (!ref.mounted) return;
        final online = ref.read(devicesProvider).firstWhere((d) => d.id == message.recipientDeviceId).isOnline;
        _setStatus(message.id, online ? DeliveryStatus.delivered : DeliveryStatus.pending);
        if (online) ref.read(devicesProvider.notifier).markSynced(message.recipientDeviceId);
      });
    }
    return message;
  }

  void _upsert(FamilyMessage m) => state = [m, ...state.where((x) => x.id != m.id)];

  void _deliverWaiting(String deviceId) {
    Future<void>.delayed(ref.read(latencyProvider), () {
      if (!ref.mounted) return;
      state = [
        for (final m in state)
          if (m.recipientDeviceId == deviceId && m.status.isWaiting)
            m.copyWith(status: DeliveryStatus.delivered)
          else
            m,
      ];
    });
  }

  void _setStatus(String id, DeliveryStatus status) {
    state = [
      for (final m in state)
        if (m.id == id && m.status.isWaiting) m.copyWith(status: status) else m,
    ];
  }
}

final messagesProvider = NotifierProvider<MessagesStore, List<FamilyMessage>>(MessagesStore.new);

/// Messages for the current profile's box, newest first. Voice messages
/// played more than [FamilyMessage.lifetimeAfterPlay] ago are left out: the
/// box and the server delete them (the server on the box's next sync).
final currentMessagesProvider = Provider<List<FamilyMessage>>((ref) {
  final deviceId = ref.watch(currentDeviceProvider).id;
  final local = ref.watch(standaloneProvider);
  final now = ref.watch(clockProvider)();
  final list =
      ref.watch(messagesProvider).where((m) => (local || m.recipientDeviceId == deviceId) && !m.isExpired(now)).toList()
        ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
  return list;
});

/// The message being composed (Record → Preview → Delivery).
class MessageDraftStore extends Notifier<MessageDraft> {
  @override
  MessageDraft build() => MessageDraft(recipientDeviceId: ref.read(currentDeviceProvider).id);

  void startNew() => state = MessageDraft(recipientDeviceId: ref.read(currentDeviceProvider).id);

  void resume(FamilyMessage m) => state = MessageDraft(
    existingId: m.id,
    title: m.title,
    description: m.description,
    duration: m.duration,
    recipientDeviceId: m.recipientDeviceId,
    localAudioPath: ref.read(standaloneProvider) ? m.audioPath : null,
  );

  void setRecording(Duration duration, {String? path}) =>
      state = state.copyWith(duration: duration, localAudioPath: path);
  void setTitle(String v) => state = state.copyWith(title: v);
  void setDescription(String v) => state = state.copyWith(description: v);
  void setRecipient(String deviceId) => state = state.copyWith(recipientDeviceId: deviceId);
  void setOption(DeliveryOption o) => state = state.copyWith(option: o);
  void setSchedule(DateTime when) => state = state.copyWith(scheduledFor: when);
  void setCard(String card) => state = state.copyWith(nfcCardId: card);
}

final messageDraftProvider = NotifierProvider<MessageDraftStore, MessageDraft>(MessageDraftStore.new);

// ---------------------------------------------------------------- Library --

class LibraryStore extends Notifier<List<AudioItem>> {
  Timer? _download;

  @override
  List<AudioItem> build() {
    ref.onDispose(() => _download?.cancel());
    return ref.hasSamples ? MockSeed.audio : const [];
  }

  AudioItem? byId(String id) => state.where((a) => a.id == id).firstOrNull;

  void hydrate(List<AudioItem> items) => state = items;

  /// Progress reported by the box while it copies a file.
  void applyAvailability(String audioId, Availability availability, double progress) =>
      _update(audioId, (a) => a.copyWith(availability: availability, downloadProgress: progress));

  /// Asks the box to copy an item. Returns false if the box is offline
  /// (the request is still queued; spec §5 "Audio no descargado").
  bool sendToDevice(String id) {
    final device = ref.read(currentDeviceProvider);
    if (ref.isRemote) {
      ref.remote((b) => b.requestOnDevice(deviceId: device.id, audioId: id));
      if (device.isOnline) _update(id, (a) => a.copyWith(availability: Availability.downloading, downloadProgress: 0));
      return device.isOnline;
    }
    if (!ref.hasSamples || !device.isOnline) return false;
    _update(id, (a) => a.copyWith(availability: Availability.downloading, downloadProgress: 0.05));
    _download?.cancel();
    _download = Timer.periodic(const Duration(milliseconds: 250), (t) {
      final item = byId(id);
      if (item == null || item.availability != Availability.downloading) return t.cancel();
      final next = item.downloadProgress + 0.15;
      _update(
        id,
        (a) => next >= 1
            ? a.copyWith(availability: Availability.onDevice, downloadProgress: 1)
            : a.copyWith(downloadProgress: next),
      );
    });
    return true;
  }

  /// Uploads a file from the phone to the family library. Waits for the
  /// upload (the person sees progress), then optionally sends it to the box.
  Future<AudioItem> upload({
    required PickedAudio file,
    required Duration duration,
    required String title,
    required String artist,
    required LibraryCategory category,
    int? year,
    String description = '',
    bool sendToBox = false,
  }) async {
    final draft = AudioItem(
      id: newUuid(),
      title: title.trim(),
      artist: artist.trim(),
      year: year,
      duration: duration,
      category: category,
      availability: Availability.notOnDevice,
      description: description.trim(),
    );
    final backend = ref.read(backendProvider);
    final AudioItem saved;
    if (backend.isRemote) {
      saved = await backend.uploadAudio(familyId: ref.read(sessionProvider).familyId ?? '', item: draft, file: file);
    } else if (ref.hasSamples) {
      await Future<void>.delayed(ref.read(latencyProvider) * 2);
      saved = draft;
    } else {
      saved = draft.copyWith(audioPath: await saveLocalAudio(draft.id, file));
    }
    if (!ref.mounted) return saved;
    state = [saved, ...state];
    if (sendToBox) sendToDevice(saved.id);
    return saved;
  }

  void delete(String id) {
    final path = byId(id)?.audioPath;
    state = state.where((a) => a.id != id).toList();
    if (path != null && ref.read(standaloneProvider)) unawaited(deleteLocalAudio(path));
    ref.remote((b) => b.deleteAudio(id));
  }

  void _update(String id, AudioItem Function(AudioItem) f) => state = [
    for (final a in state)
      if (a.id == id) f(a) else a,
  ];
}

final libraryProvider = NotifierProvider<LibraryStore, List<AudioItem>>(LibraryStore.new);

class PlaylistsStore extends Notifier<List<Playlist>> {
  @override
  List<Playlist> build() => ref.hasSamples ? MockSeed.playlists : const [];

  void hydrate(List<Playlist> playlists) => state = playlists;

  /// Returns false if the item was already in the playlist.
  bool addItem(String playlistId, String itemId) {
    final pl = state.firstWhere((p) => p.id == playlistId);
    if (pl.itemIds.contains(itemId)) return false;
    state = [
      for (final p in state)
        if (p.id == playlistId) p.copyWith(itemIds: [...p.itemIds, itemId]) else p,
    ];
    ref.remote((b) => b.addToPlaylist(playlistId: playlistId, audioId: itemId));
    return true;
  }
}

final playlistsProvider = NotifierProvider<PlaylistsStore, List<Playlist>>(PlaylistsStore.new);

// --------------------------------------------------------------- Routines --

class RoutinesStore extends Notifier<List<Routine>> {
  @override
  List<Routine> build() {
    if (!ref.hasSamples) return const [];
    final now = ref.read(clockProvider)();
    return [for (final r in MockSeed.routines) r.copyWith(lastRun: r.isActive ? _previousRun(r, now) : null)];
  }

  static DateTime? _previousRun(Routine r, DateTime now) {
    for (var offset = 0; offset < 8; offset++) {
      final day = DateTime(now.year, now.month, now.day - offset, r.hour, r.minute);
      if (r.weekdays.contains(day.weekday) && day.isBefore(now)) return day;
    }
    return null;
  }

  void hydrate(List<Routine> routines) => state = routines;

  Routine? byId(String id) => state.where((r) => r.id == id).firstOrNull;

  void toggle(String id) => _update(id, (r) => r.copyWith(isActive: !r.isActive, clearPause: true));

  /// Adds a new routine or replaces the one with the same id.
  void save(Routine routine) {
    final exists = state.any((r) => r.id == routine.id);
    state = exists
        ? [
            for (final r in state)
              if (r.id == routine.id) routine else r,
          ]
        : [...state, routine];
    _push(routine);
  }

  Routine duplicate(String id) {
    final r = byId(id)!;
    final copy = r.copyWith(id: newId(), name: '${r.name} (copy)', isActive: false, clearPause: true);
    state = [...state, copy];
    _push(copy);
    return copy;
  }

  void pauseFor(String id, Duration d) {
    final until = ref.read(clockProvider)().add(d);
    _update(id, (r) => r.copyWith(pausedUntil: until));
  }

  void resume(String id) => _update(id, (r) => r.copyWith(clearPause: true));

  void delete(String id) {
    state = state.where((r) => r.id != id).toList();
    ref.remote((b) => b.deleteRoutine(id));
  }

  String newId() => newUuid();

  void _push(Routine r) {
    final familyId = ref.read(sessionProvider).familyId;
    final deviceId = ref.read(currentDeviceProvider).id;
    if (familyId == null || deviceId.isEmpty) return;
    ref.remote((b) => b.saveRoutine(familyId: familyId, deviceId: deviceId, routine: r));
  }

  void _update(String id, Routine Function(Routine) f) {
    state = [
      for (final r in state)
        if (r.id == id) f(r) else r,
    ];
    final r = byId(id);
    if (r != null) _push(r);
  }
}

/// Routines sorted by time of day.
final sortedRoutinesProvider = Provider<List<Routine>>((ref) {
  return [...ref.watch(routinesProvider)]..sort((a, b) => (a.hour * 60 + a.minute).compareTo(b.hour * 60 + b.minute));
});

final routinesProvider = NotifierProvider<RoutinesStore, List<Routine>>(RoutinesStore.new);

/// The next routine the box will run, with its time.
final nextRoutineProvider = Provider<({Routine routine, DateTime at})?>((ref) {
  final now = ref.read(clockProvider)();
  ({Routine routine, DateTime at})? best;
  for (final r in ref.watch(routinesProvider)) {
    final at = r.nextRun(now);
    if (at != null && (best == null || at.isBefore(best.at))) best = (routine: r, at: at);
  }
  return best;
});

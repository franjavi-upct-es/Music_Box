// Fills every store from the server after signing in and keeps them up to
// date with realtime changes (message statuses, box presence, new cards…).

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'backend/backend.dart';
import 'box_store.dart';
import 'family_store.dart';
import 'stores.dart';

class RemoteSync extends Notifier<bool> {
  StreamSubscription<RemoteChange>? _changes;

  /// True once the stores hold the family's data.
  @override
  bool build() {
    ref.onDispose(() => _changes?.cancel());
    return false;
  }

  /// Loads the signed-in person's family. Returns false when they have no
  /// family yet (new account → continue the onboarding).
  Future<bool> load() async {
    final backend = ref.read(backendProvider);
    if (!backend.isRemote) return true;
    final snap = await backend.loadSnapshot();
    if (snap == null || !ref.mounted) return false;

    ref.read(sessionProvider.notifier).setFamily(snap.familyId, me: snap.me);
    ref.read(familyProvider.notifier).hydrate(snap.members);
    ref.read(invitationsProvider.notifier).hydrate(snap.invitations);
    ref.read(permissionsProvider.notifier).hydrate(snap.permissionOverrides);
    ref.read(devicesProvider.notifier).hydrate(snap.devices);
    ref.read(profilesProvider.notifier).hydrate(snap.profiles);
    ref.read(messagesProvider.notifier).hydrate(snap.messages);
    ref.read(libraryProvider.notifier).hydrate(snap.audio);
    ref.read(playlistsProvider.notifier).hydrate(snap.playlists);
    ref.read(routinesProvider.notifier).hydrate(snap.routines);
    ref.read(nfcCardsProvider.notifier).hydrate(snap.cards);
    ref.read(dialProvider.notifier).hydrate(snap.dial);
    if (snap.settings != null) ref.read(boxSettingsProvider.notifier).hydrate(snap.settings!);

    await _changes?.cancel();
    _changes = backend.watch(snap.familyId).listen(_apply);
    state = true;
    return true;
  }

  void _apply(RemoteChange change) => switch (change) {
    MessageChanged(:final message) => ref.read(messagesProvider.notifier).apply(message),
    MessageRemoved(:final id) => ref.read(messagesProvider.notifier).removeLocal(id),
    DeviceChanged(:final device) => ref.read(devicesProvider.notifier).apply(device),
    DeviceRemoved(:final id) => ref.read(devicesProvider.notifier).removeLocal(id),
    CardChanged(:final card) => ref.read(nfcCardsProvider.notifier).apply(card),
    AudioAvailabilityChanged(:final audioId, :final availability, :final progress) =>
      ref.read(libraryProvider.notifier).applyAvailability(audioId, availability, progress),
  };
}

final remoteSyncProvider = NotifierProvider<RemoteSync, bool>(RemoteSync.new);

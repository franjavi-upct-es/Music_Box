// Things configured on the box itself: NFC cards, dial, settings (spec §2.7).

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/box.dart';
import '../domain/library.dart';
import '../core/utils/ids.dart';
import 'backend/backend.dart';
import 'nfc/phone_nfc.dart';
import 'stores.dart';

extension on Ref {
  bool get isRemote => read(backendProvider).isRemote;
  String get deviceId => read(currentDeviceProvider).id;
}

class NfcCardsStore extends Notifier<List<NfcCard>> {
  Completer<NfcCard>? _waitingForCard;

  @override
  List<NfcCard> build() => !ref.read(useSampleDataProvider) || ref.isRemote
      ? const []
      : const [
          NfcCard(
            id: 'c1',
            uid: '04:A3:5B:1C',
            name: 'Family voices',
            colorValue: 0xFF9DBCD0,
            isActive: true,
            contentLabel: 'Family messages, newest first',
          ),
          NfcCard(
            id: 'c2',
            uid: '04:7F:20:9A',
            name: 'Sunday mornings',
            colorValue: 0xFFEBC9B4,
            isActive: true,
            contentLabel: 'Sunday mornings',
          ),
          NfcCard(
            id: 'c3',
            uid: '04:11:C4:5E',
            name: 'The 60s',
            colorValue: 0xFFE3D5B0,
            isActive: true,
            mode: CardMode.category,
            category: LibraryCategory.music,
          ),
          NfcCard(
            id: 'c4',
            uid: '04:D2:08:77',
            name: 'Radio memories',
            colorValue: 0xFFCDBEDD,
            isActive: true,
            mode: CardMode.category,
            category: LibraryCategory.radio,
          ),
          NfcCard(
            id: 'c5',
            uid: '04:3C:91:B0',
            name: 'Bedtime calm',
            colorValue: 0xFFCDDBCF,
            isActive: false,
            contentLabel: 'Bedtime calm',
          ),
          NfcCard(id: 'c6', uid: '04:E8:6A:12', name: 'New card', colorValue: 0xFFE6DCCF, isActive: true),
        ];

  NfcCard byId(String id) => state.firstWhere((c) => c.id == id);

  void hydrate(List<NfcCard> cards) => state = cards;

  /// A card created or changed on the server (e.g. read by the box).
  void apply(NfcCard card) {
    final isNew = !state.any((c) => c.id == card.id);
    state = [
      for (final c in state)
        if (c.id == card.id) card else c,
      if (isNew) card,
    ];
    if (isNew && !(_waitingForCard?.isCompleted ?? true)) _waitingForCard!.complete(card);
  }

  /// Registration mode: the next unknown card placed on the box is added.
  /// Demo: simulated. Backend: opens the 2-minute window on the server and
  /// waits for the box to report the card (arrives through [apply]).
  Future<NfcCard> registerNext() async {
    if (ref.isRemote) {
      final waiting = _waitingForCard = Completer<NfcCard>();
      try {
        await ref.read(backendProvider).startCardRegistration(ref.deviceId);
        return await waiting.future.timeout(
          const Duration(minutes: 2),
          onTimeout: () =>
              throw const BackendException('No card was read. Place it flat on top of the box and try again.'),
        );
      } finally {
        if (identical(_waitingForCard, waiting)) _waitingForCard = null;
      }
    }
    if (!ref.read(useSampleDataProvider)) {
      throw const BackendException('Use your phone to register this card.');
    }
    await Future<void>.delayed(ref.read(latencyProvider) * 1.5);
    final n = state.length + 1;
    final uid =
        '04:${(0x20 + n * 17).toRadixString(16).toUpperCase().padLeft(2, '0')}:9F:${(n * 31 % 255).toRadixString(16).toUpperCase().padLeft(2, '0')}';
    final card = NfcCard(
      id: 'c${ref.read(clockProvider)().microsecondsSinceEpoch}',
      uid: uid,
      name: 'New card $n',
      colorValue: 0xFFE6DCCF,
      isActive: true,
    );
    if (ref.mounted) state = [...state, card];
    return card;
  }

  /// A card read by the phone. Added at once, even with the box offline;
  /// the box picks it up on its next sync. Throws if it's already registered.
  Future<NfcCard> registerFromPhone(String rawUid) async {
    final uid = normalizeUid(rawUid);
    if (uid == null) throw const BackendException('This card can’t be used with the box. Try another one.');
    final existing = state.where((c) => c.uid == uid).firstOrNull;
    if (existing != null) throw BackendException('This card is already registered as “${existing.name}”.');
    final card = NfcCard(
      id: newUuid(),
      uid: uid,
      name: 'New card ${state.length + 1}',
      colorValue: 0xFFE6DCCF,
      isActive: true,
    );
    state = [...state, card];
    final backend = ref.read(backendProvider);
    if (backend.isRemote) {
      try {
        await backend.addCard(familyId: ref.read(sessionProvider).familyId ?? '', deviceId: ref.deviceId, card: card);
      } on Object {
        if (ref.mounted) state = state.where((c) => c.id != card.id).toList();
        rethrow;
      }
    }
    return card;
  }

  void toggle(String id) => _update(id, (c) => c.copyWith(isActive: !c.isActive));
  void rename(String id, String name) => _update(id, (c) => c.copyWith(name: name.trim()));
  void linkDirect(String id, String label) =>
      _update(id, (c) => c.copyWith(clearContent: true).copyWith(mode: CardMode.direct, contentLabel: label));
  void linkCategory(String id, LibraryCategory category) =>
      _update(id, (c) => c.copyWith(clearContent: true).copyWith(mode: CardMode.category, category: category));
  void unlink(String id) => _update(id, (c) => c.copyWith(clearContent: true));

  void remove(String id) {
    state = state.where((c) => c.id != id).toList();
    ref.remote((b) => b.deleteCard(id));
  }

  void _update(String id, NfcCard Function(NfcCard) f) {
    state = [
      for (final c in state)
        if (c.id == id) f(c) else c,
    ];
    final card = byId(id);
    ref.remote((b) => b.updateCard(card));
  }
}

final nfcCardsProvider = NotifierProvider<NfcCardsStore, List<NfcCard>>(NfcCardsStore.new);

/// The four positions of the dial, clockwise from the top.
class DialStore extends Notifier<List<DialPosition>> {
  static const options = [
    DialPosition(label: 'Music', shortLabel: 'Music', meta: 'All music'),
    DialPosition(label: 'Family messages', shortLabel: 'Messages', meta: 'Newest first'),
    DialPosition(label: 'Radio & Recordings', shortLabel: 'Radio', meta: 'Old shows and broadcasts'),
    DialPosition(label: 'Memories', shortLabel: 'Memories', meta: 'Family recordings'),
    DialPosition(label: 'Well-being', shortLabel: 'Well-being', meta: 'Calm and relaxation'),
  ];

  static const defaults = [
    DialPosition(label: 'Music', shortLabel: 'Music', meta: 'All music'),
    DialPosition(label: 'Family messages', shortLabel: 'Messages', meta: 'Newest first'),
    DialPosition(label: 'Radio & Recordings', shortLabel: 'Radio', meta: 'Old shows and broadcasts'),
    DialPosition(label: 'Well-being', shortLabel: 'Well-being', meta: 'Calm and relaxation'),
  ];

  @override
  List<DialPosition> build() => defaults;

  void hydrate(List<DialPosition> positions) => state = positions.length == 4 ? positions : defaults;

  void set(int index, DialPosition p) {
    state = [
      for (final (i, x) in state.indexed)
        if (i == index) p else x,
    ];
    final deviceId = ref.deviceId;
    if (deviceId.isNotEmpty) ref.remote((b) => b.updateDial(deviceId, index, p));
  }
}

final dialProvider = NotifierProvider<DialStore, List<DialPosition>>(DialStore.new);

class BoxSettingsStore extends Notifier<BoxSettings> {
  Timer? _debounce;

  @override
  BoxSettings build() {
    ref.onDispose(() => _debounce?.cancel());
    return const BoxSettings();
  }

  void hydrate(BoxSettings s) => state = s;

  /// Applies at once; the server write waits for the slider to settle.
  void update(BoxSettings Function(BoxSettings s) f) {
    state = f(state);
    if (!ref.isRemote) return;
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 600), () {
      final deviceId = ref.deviceId;
      final settings = state;
      if (deviceId.isNotEmpty) ref.remote((b) => b.updateSettings(deviceId, settings));
    });
  }
}

final boxSettingsProvider = NotifierProvider<BoxSettingsStore, BoxSettings>(BoxSettingsStore.new);

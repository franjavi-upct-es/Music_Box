import 'package:flutter/foundation.dart';

import 'library.dart';
import 'routine.dart';

/// NFC card behaviour (spec §4.2): play one thing, or open a category that
/// is browsed with the dial.
enum CardMode {
  direct('Direct'),
  category('Category');

  const CardMode(this.label);
  final String label;
}

@immutable
class NfcCard {
  const NfcCard({
    required this.id,
    required this.uid,
    required this.name,
    required this.colorValue,
    required this.isActive,
    this.mode = CardMode.direct,
    this.contentLabel,
    this.category,
  });

  final String id;

  /// Hardware UID read by the box (e.g. "04:A3:5B:1C").
  final String uid;
  final String name;

  /// Printed colour of the physical card (ARGB), for recognition.
  final int colorValue;
  final bool isActive;
  final CardMode mode;

  /// What a direct card plays (playlist, song or message title).
  final String? contentLabel;

  /// What a category card opens.
  final LibraryCategory? category;

  bool get isLinked => mode == CardMode.direct ? contentLabel != null : category != null;

  String get contentSummary => switch (mode) {
    _ when !isLinked => 'No content yet',
    CardMode.direct => contentLabel!,
    CardMode.category => '${category!.label} · browse with the dial',
  };

  NfcCard copyWith({
    String? name,
    bool? isActive,
    CardMode? mode,
    String? contentLabel,
    LibraryCategory? category,
    bool clearContent = false,
  }) => NfcCard(
    id: id,
    uid: uid,
    name: name ?? this.name,
    colorValue: colorValue,
    isActive: isActive ?? this.isActive,
    mode: mode ?? this.mode,
    contentLabel: clearContent ? null : (contentLabel ?? this.contentLabel),
    category: clearContent ? null : (category ?? this.category),
  );
}

/// What a dial position opens (spec §2.7 screen 03).
@immutable
class DialPosition {
  const DialPosition({required this.label, required this.shortLabel, required this.meta});

  final String label;
  final String shortLabel;
  final String meta;
}

enum PlaybackOrder {
  inOrder('In order'),
  shuffle('Shuffle'),
  repeat('Repeat');

  const PlaybackOrder(this.label);
  final String label;
}

/// Settings stored on the box (spec §2.7 screen 04).
@immutable
class BoxSettings {
  const BoxSettings({
    this.maxVolume = 70,
    this.spokenHints = true,
    this.quietHours = true,
    this.quietFromMinutes = 22 * 60,
    this.quietToMinutes = 8 * 60,
    this.playbackOrder = PlaybackOrder.inOrder,
    this.missedRoutines = MissedPolicy.skip,
    this.messagesFirst = true,
    this.autoUpdates = true,
  });

  /// Percentage cap the person cannot exceed with the volume wheel.
  final int maxVolume;
  final bool spokenHints;
  final bool quietHours;
  final int quietFromMinutes;
  final int quietToMinutes;
  final PlaybackOrder playbackOrder;
  final MissedPolicy missedRoutines;

  /// Routines wait until a family message has finished (spec §5).
  final bool messagesFirst;
  final bool autoUpdates;

  static String hhmm(int minutes) =>
      '${(minutes ~/ 60).toString().padLeft(2, '0')}:${(minutes % 60).toString().padLeft(2, '0')}';

  String get quietLabel => '${hhmm(quietFromMinutes)}–${hhmm(quietToMinutes)}';

  BoxSettings copyWith({
    int? maxVolume,
    bool? spokenHints,
    bool? quietHours,
    int? quietFromMinutes,
    int? quietToMinutes,
    PlaybackOrder? playbackOrder,
    MissedPolicy? missedRoutines,
    bool? messagesFirst,
    bool? autoUpdates,
  }) => BoxSettings(
    maxVolume: maxVolume ?? this.maxVolume,
    spokenHints: spokenHints ?? this.spokenHints,
    quietHours: quietHours ?? this.quietHours,
    quietFromMinutes: quietFromMinutes ?? this.quietFromMinutes,
    quietToMinutes: quietToMinutes ?? this.quietToMinutes,
    playbackOrder: playbackOrder ?? this.playbackOrder,
    missedRoutines: missedRoutines ?? this.missedRoutines,
    messagesFirst: messagesFirst ?? this.messagesFirst,
    autoUpdates: autoUpdates ?? this.autoUpdates,
  );
}

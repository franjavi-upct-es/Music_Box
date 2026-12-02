import 'package:flutter/foundation.dart';

/// What the box does if it was off at a routine's time (spec flow C).
enum MissedPolicy {
  skip('Skip it', 'Nothing plays later by surprise.'),
  playLate("Play when it's back on", 'Only within 30 minutes of the time.');

  const MissedPolicy(this.title, this.description);
  final String title;
  final String description;
}

/// Kind of content a routine plays (drives its icon).
enum RoutineContentKind { playlist, category, message }

/// A scheduled playback stored on the box; runs without Internet.
@immutable
class Routine {
  const Routine({
    required this.id,
    required this.name,
    required this.hour,
    required this.minute,
    required this.weekdays,
    required this.contentLabel,
    required this.duration,
    required this.isActive,
    this.contentKind = RoutineContentKind.playlist,
    this.missedPolicy = MissedPolicy.skip,
    this.pausedUntil,
    this.createdBy = 'Anna',
    this.lastRun,
  });

  final String id;
  final String name;
  final int hour;
  final int minute;

  /// ISO weekdays, 1 = Monday … 7 = Sunday.
  final Set<int> weekdays;
  final String contentLabel;
  final RoutineContentKind contentKind;
  final Duration duration;
  final bool isActive;
  final MissedPolicy missedPolicy;

  /// Temporarily paused ("Pause a week") while [isActive] stays true.
  final DateTime? pausedUntil;
  final String createdBy;
  final DateTime? lastRun;

  static const weekdayNames = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

  String get timeLabel => '${hour.toString().padLeft(2, '0')}:${minute.toString().padLeft(2, '0')}';

  bool isPausedAt(DateTime now) => pausedUntil != null && pausedUntil!.isAfter(now);

  String get daysLabel {
    if (weekdays.length == 7) return 'Every day';
    if (setEquals(weekdays, {1, 2, 3, 4, 5})) return 'Weekdays';
    if (setEquals(weekdays, {6, 7})) return 'Weekends';
    if (weekdays.length == 1) return '${weekdayNames[weekdays.first - 1]}s';
    return (weekdays.toList()..sort()).map((d) => weekdayNames[d - 1]).join(', ');
  }

  /// Next time this routine fires after [now]; null if off or paused past a week.
  DateTime? nextRun(DateTime now) {
    if (!isActive || weekdays.isEmpty) return null;
    final from = isPausedAt(now) ? pausedUntil! : now;
    for (var offset = 0; offset < 8; offset++) {
      final day = DateTime(from.year, from.month, from.day + offset, hour, minute);
      if (weekdays.contains(day.weekday) && day.isAfter(from)) return day;
    }
    return null;
  }

  Routine copyWith({
    String? id,
    String? name,
    int? hour,
    int? minute,
    Set<int>? weekdays,
    String? contentLabel,
    RoutineContentKind? contentKind,
    Duration? duration,
    bool? isActive,
    MissedPolicy? missedPolicy,
    DateTime? pausedUntil,
    bool clearPause = false,
    DateTime? lastRun,
  }) => Routine(
    id: id ?? this.id,
    name: name ?? this.name,
    hour: hour ?? this.hour,
    minute: minute ?? this.minute,
    weekdays: weekdays ?? this.weekdays,
    contentLabel: contentLabel ?? this.contentLabel,
    contentKind: contentKind ?? this.contentKind,
    duration: duration ?? this.duration,
    isActive: isActive ?? this.isActive,
    missedPolicy: missedPolicy ?? this.missedPolicy,
    pausedUntil: clearPause ? null : (pausedUntil ?? this.pausedUntil),
    createdBy: createdBy,
    lastRun: lastRun ?? this.lastRun,
  );
}

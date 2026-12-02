import 'package:material_ui/material_ui.dart';

import '../../core/theme/app_colors.dart';
import '../../core/utils/format.dart';
import '../../domain/routine.dart';

extension RoutineContentStyle on RoutineContentKind {
  IconData get icon => switch (this) {
    RoutineContentKind.playlist => Icons.queue_music_rounded,
    RoutineContentKind.category => Icons.library_music_outlined,
    RoutineContentKind.message => Icons.mic_rounded,
  };
  String get noun => switch (this) {
    RoutineContentKind.playlist => 'Playlist',
    RoutineContentKind.category => 'Category',
    RoutineContentKind.message => 'Family message',
  };
  Color get tint => switch (this) {
    RoutineContentKind.playlist => AppColors.music,
    RoutineContentKind.category => AppColors.wellbeing,
    RoutineContentKind.message => AppColors.memories,
  };
  Color get ink => switch (this) {
    RoutineContentKind.playlist => AppColors.musicInk,
    RoutineContentKind.category => AppColors.wellbeingInk,
    RoutineContentKind.message => AppColors.memoriesInk,
  };
}

/// Running state of a routine, as one sentence.
String routineStatusLabel(Routine r, DateTime now) {
  if (!r.isActive) return "Off. It won't run until you turn it back on.";
  if (r.isPausedAt(now)) return 'Paused until ${Fmt.shortDate(r.pausedUntil!)}';
  final next = r.nextRun(now);
  return next == null ? 'No upcoming runs' : 'Next: ${Fmt.nextRun(next, now)}';
}

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/router/app_router.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_tokens.dart';
import '../../core/theme/app_typography.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/controls.dart';
import '../../core/widgets/surfaces.dart';
import '../../data/backend/backend.dart';
import '../../data/stores.dart';
import '../../domain/routine.dart';
import '../../core/widgets/fit_text.dart';

/// Routine overview (spec §2.6 screen 01).
class RoutinesScreen extends ConsumerWidget {
  const RoutinesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final now = ref.watch(clockProvider)();
    final local = ref.watch(standaloneProvider);
    final routines = ref.watch(sortedRoutinesProvider);
    final next = ref.watch(nextRoutineProvider);

    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(AppSpacing.page, AppSpacing.xl, AppSpacing.page, AppSpacing.xxl),
          children: [
            Row(
              children: [
                Expanded(
                  child: Semantics(header: true, child: Text('Routines', style: context.text.headlineLarge)),
                ),
                CircleIconButton(
                  icon: Icons.add_rounded,
                  tooltip: 'New routine',
                  filled: true,
                  onPressed: () => context.push(AppRoutes.routineEditor()),
                ),
              ],
            ),
            const SizedBox(height: 18),
            Callout(
              icon: Icons.speaker_outlined,
              background: AppColors.pineSoft,
              foreground: AppColors.pineInk,
              iconColor: AppColors.pineInk,
              bordered: false,
              child: Text(
                local
                    ? 'Routines are saved on this phone. Running them on the box requires cloud sync.'
                    : 'Routines are saved on the box, so they run even without Internet.',
              ),
            ),
            if (next != null) ...[
              const SizedBox(height: AppSpacing.l),
              Semantics(
                container: true,
                label:
                    '${local ? 'Next scheduled' : 'Next on the box'}: ${next.routine.name} at ${next.routine.timeLabel}',
                excludeSemantics: true,
                child: Container(
                  padding: const EdgeInsets.all(AppSpacing.l),
                  decoration: const BoxDecoration(color: AppColors.night, borderRadius: AppRadius.hero),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${local ? 'Next scheduled' : 'Next on the box'} · ${Fmt.relativeFuture(next.at, now)}',
                              style: context.text.bodySmall?.copyWith(color: AppColors.nightMuted),
                            ),
                            const SizedBox(height: 4),
                            Text(next.routine.name, style: context.text.titleMedium?.copyWith(color: AppColors.ground)),
                          ],
                        ),
                      ),
                      Text(
                        next.routine.timeLabel,
                        style: context.text.displayMedium?.copyWith(fontSize: 34, color: AppColors.ground),
                      ),
                    ],
                  ),
                ),
              ),
            ],
            const SizedBox(height: AppSpacing.xl),
            const SectionHeader(title: 'All routines'),
            const SizedBox(height: AppSpacing.xs),
            if (routines.isEmpty)
              const InfoNote(text: 'No routines yet. Add one to play music at the same time every day.')
            else
              CardList(
                children: [for (final r in routines) _RoutineRow(routine: r, now: now)],
              ),
            const SizedBox(height: AppSpacing.l),
            if (!local)
              const InfoNote(
                text:
                    'If the box is off at a routine’s time, it’s skipped by default. Nothing plays later by surprise.',
              ),
          ],
        ),
      ),
    );
  }
}

class _RoutineRow extends ConsumerWidget {
  const _RoutineRow({required this.routine, required this.now});

  final Routine routine;
  final DateTime now;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final r = routine;
    final running = r.isActive && !r.isPausedAt(now);
    final prefix = !r.isActive
        ? 'Off · '
        : (r.isPausedAt(now) ? 'Paused until ${Fmt.shortDate(r.pausedUntil!)} · ' : '');
    final color = running ? AppColors.ink : AppColors.muted;
    return Padding(
      padding: const EdgeInsets.only(right: AppSpacing.s),
      child: Row(
        children: [
          Expanded(
            child: InkWell(
              onTap: () => context.go(AppRoutes.routine(r.id)),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(AppSpacing.cardInset, AppSpacing.m, AppSpacing.s, AppSpacing.m),
                child: Row(
                  children: [
                    SizedBox(
                      width: 64,
                      child: FitText(r.timeLabel, style: context.text.titleLarge?.copyWith(fontSize: 22, color: color)),
                    ),
                    const SizedBox(width: AppSpacing.s),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            r.name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: context.text.labelMedium?.copyWith(color: color),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '$prefix${r.daysLabel} · ${r.contentLabel}',
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: context.text.bodySmall,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Semantics(
            label: '${r.name} active',
            child: Switch(value: r.isActive, onChanged: (_) => ref.read(routinesProvider.notifier).toggle(r.id)),
          ),
        ],
      ),
    );
  }
}

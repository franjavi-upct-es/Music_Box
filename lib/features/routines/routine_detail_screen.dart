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
import 'routine_widgets.dart';
import '../../core/widgets/fit_text.dart';

/// Routine detail (spec §2.6 screen 03): edit, duplicate, pause, delete.
class RoutineDetailScreen extends ConsumerWidget {
  const RoutineDetailScreen({super.key, required this.routineId});

  final String routineId;

  void _toast(BuildContext context, String text) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final now = ref.watch(clockProvider)();
    final local = ref.watch(standaloneProvider);
    final r = ref.watch(routinesProvider).where((x) => x.id == routineId).firstOrNull;
    final store = ref.read(routinesProvider.notifier);

    if (r == null) {
      return Scaffold(
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.page),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                BackLink(label: 'Routines', onPressed: () => context.go(AppRoutes.routines)),
                const SizedBox(height: AppSpacing.l),
                const InfoNote(text: 'This routine no longer exists.'),
              ],
            ),
          ),
        ),
      );
    }

    final paused = r.isPausedAt(now);

    Future<void> delete() async {
      final ok = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('Delete “${r.name}”?'),
          content: Text(
            local
                ? 'The routine will be removed from this phone.'
                : 'It will be removed from the box the next time it syncs.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
            TextButton(
              style: TextButton.styleFrom(foregroundColor: AppColors.danger),
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Delete'),
            ),
          ],
        ),
      );
      if (ok != true || !context.mounted) return;
      final messenger = ScaffoldMessenger.of(context);
      context.go(AppRoutes.routines);
      store.delete(r.id);
      messenger.showSnackBar(SnackBar(content: Text('“${r.name}” was deleted.')));
    }

    Widget detail(String label, String value) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.cardInset),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 44),
        child: Row(
          children: [
            Expanded(
              child: Text(label, style: context.text.bodyMedium?.copyWith(fontSize: 14, color: AppColors.muted)),
            ),
            const SizedBox(width: AppSpacing.m),
            Flexible(
              child: Text(value, textAlign: TextAlign.right, style: context.text.labelMedium),
            ),
          ],
        ),
      ),
    );

    Widget action(IconData icon, String label, VoidCallback onTap, {Color color = AppColors.ink}) =>
        OutlinedButton.icon(
          onPressed: onTap,
          style: OutlinedButton.styleFrom(
            minimumSize: const Size.fromHeight(52),
            foregroundColor: color,
            side: const BorderSide(color: AppColors.border),
            shape: const RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(14))),
            textStyle: context.text.labelMedium,
          ),
          icon: Icon(icon, size: 20),
          label: FitText(label),
        );

    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(AppSpacing.page, AppSpacing.l, AppSpacing.page, AppSpacing.xxl),
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: BackLink(label: 'Routines', onPressed: () => context.go(AppRoutes.routines)),
            ),
            const SizedBox(height: AppSpacing.s),
            Container(
              padding: const EdgeInsets.all(AppSpacing.xl),
              decoration: const BoxDecoration(color: AppColors.night, borderRadius: AppRadius.hero),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(r.timeLabel, style: context.text.displayMedium?.copyWith(color: AppColors.ground)),
                            const SizedBox(height: 10),
                            Semantics(
                              header: true,
                              child: Text(
                                r.name,
                                style: context.text.titleMedium?.copyWith(fontSize: 18, color: AppColors.ground),
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '${r.daysLabel} · ${Fmt.longDuration(r.duration)}',
                              style: context.text.bodyMedium?.copyWith(fontSize: 14, color: AppColors.nightMuted),
                            ),
                          ],
                        ),
                      ),
                      Semantics(
                        label: 'Routine active',
                        child: Switch(
                          value: r.isActive,
                          activeTrackColor: const Color(0xFF4F9A82),
                          onChanged: (_) => store.toggle(r.id),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  const Divider(color: AppColors.nightLine),
                  const SizedBox(height: AppSpacing.m),
                  Row(
                    children: [
                      Icon(
                        paused ? Icons.pause_circle_outline_rounded : Icons.schedule_rounded,
                        size: 18,
                        color: paused ? AppColors.nightWarn : AppColors.nightOk,
                      ),
                      const SizedBox(width: AppSpacing.s),
                      Expanded(
                        child: Text(
                          routineStatusLabel(r, now),
                          style: context.text.bodyMedium?.copyWith(fontSize: 14, color: AppColors.ground),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: AppSpacing.l),
            const GroupLabel('What plays'),
            const SizedBox(height: AppSpacing.s),
            AppCard(
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.cardInset, vertical: AppSpacing.m),
              child: Row(
                children: [
                  IconTile(icon: r.contentKind.icon, background: r.contentKind.tint, foreground: r.contentKind.ink),
                  const SizedBox(width: AppSpacing.m),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(r.contentLabel, style: context.text.labelMedium),
                        const SizedBox(height: 2),
                        Text(r.contentKind.noun, style: context.text.bodySmall),
                      ],
                    ),
                  ),
                  const Icon(Icons.check_circle_outline_rounded, size: 16, color: AppColors.pine),
                  const SizedBox(width: 4),
                  Text(
                    local ? 'On this phone' : 'On box',
                    style: context.text.labelSmall?.copyWith(fontSize: 13, color: AppColors.pine),
                  ),
                ],
              ),
            ),
            const SizedBox(height: AppSpacing.l),
            const GroupLabel('Details'),
            const SizedBox(height: AppSpacing.s),
            CardList(
              children: [
                detail('Volume', 'Box default'),
                detail('If the box is off', r.missedPolicy.title),
                detail('Last run', r.lastRun == null ? 'Not yet' : '${Fmt.dayAndTime(r.lastRun!, now)} · played'),
                detail('Created by', r.createdBy),
              ],
            ),
            const SizedBox(height: AppSpacing.l),
            Row(
              children: [
                Expanded(child: action(Icons.edit_outlined, 'Edit', () => context.push(AppRoutes.routineEditor(r.id)))),
                const SizedBox(width: 10),
                Expanded(
                  child: action(Icons.copy_rounded, 'Duplicate', () {
                    final copy = store.duplicate(r.id);
                    _toast(context, 'Duplicated. The copy is off until you turn it on.');
                    context.go(AppRoutes.routine(copy.id));
                  }),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: paused
                      ? action(Icons.play_circle_outline_rounded, 'Resume now', () => store.resume(r.id))
                      : action(Icons.pause_circle_outline_rounded, 'Pause a week', () {
                          store.pauseFor(r.id, const Duration(days: 7));
                          _toast(context, 'Paused for a week. It resumes on its own.');
                        }),
                ),
                const SizedBox(width: 10),
                Expanded(child: action(Icons.delete_outline_rounded, 'Delete', delete, color: AppColors.danger)),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

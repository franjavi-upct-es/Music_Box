import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/router/app_router.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_tokens.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/controls.dart';
import '../../core/widgets/surfaces.dart';
import '../../data/backend/backend.dart';
import '../../data/stores.dart';
import '../../domain/library.dart';
import '../../domain/message.dart';
import '../../domain/routine.dart';
import '../onboarding/onboarding_widgets.dart';
import 'routine_widgets.dart';

/// Create routine (spec §2.6 screen 02). With [routineId] it edits instead.
class RoutineEditorScreen extends ConsumerStatefulWidget {
  const RoutineEditorScreen({super.key, this.routineId});

  final String? routineId;

  @override
  ConsumerState<RoutineEditorScreen> createState() => _RoutineEditorScreenState();
}

class _RoutineEditorScreenState extends ConsumerState<RoutineEditorScreen> {
  final _form = GlobalKey<FormState>();
  late final TextEditingController _name;
  late Routine _draft;
  bool _submitted = false;

  bool get _editing => widget.routineId != null;

  @override
  void initState() {
    super.initState();
    final existing = _editing ? ref.read(routinesProvider.notifier).byId(widget.routineId!) : null;
    _draft =
        existing ??
        Routine(
          id: ref.read(routinesProvider.notifier).newId(),
          name: '',
          hour: 9,
          minute: 0,
          weekdays: const {1, 2, 3, 4, 5, 6, 7},
          contentLabel: 'Sunday mornings',
          duration: const Duration(minutes: 30),
          isActive: true,
          createdBy: ref.read(sessionProvider).userName,
        );
    _name = TextEditingController(text: _draft.name);
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _set(Routine Function(Routine r) f) => setState(() => _draft = f(_draft));

  Future<void> _pickTime() async {
    final t = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: _draft.hour, minute: _draft.minute),
      builder: (context, child) =>
          MediaQuery(data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true), child: child!),
    );
    if (t != null) _set((r) => r.copyWith(hour: t.hour, minute: t.minute));
  }

  Future<void> _pickContent() async {
    final playlists = ref.read(playlistsProvider);
    final messages = ref
        .read(currentMessagesProvider)
        .where((m) => m.status == DeliveryStatus.delivered || m.status == DeliveryStatus.played)
        .take(3);
    final picked = await showModalBottomSheet<(String, RoutineContentKind)>(
      context: context,
      isScrollControlled: true,
      builder: (sheet) {
        Widget option(String label, String sub, RoutineContentKind kind) => ListTile(
          minTileHeight: 56,
          leading: IconTile(icon: kind.icon, background: kind.tint, foreground: kind.ink, size: 40),
          title: Text(label, style: sheet.text.labelMedium),
          subtitle: Text(sub, style: sheet.text.bodySmall),
          trailing: _draft.contentLabel == label ? const Icon(Icons.check_rounded, color: AppColors.pine) : null,
          onTap: () => Navigator.pop(sheet, (label, kind)),
        );
        Widget head(String t) => Padding(
          padding: const EdgeInsets.fromLTRB(AppSpacing.page, AppSpacing.m, AppSpacing.page, AppSpacing.xs),
          child: GroupLabel(t),
        );
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(sheet).height * 0.75),
            child: ListView(
              shrinkWrap: true,
              children: [
                head('Playlists'),
                for (final p in playlists) option(p.name, '${p.itemCount} songs', RoutineContentKind.playlist),
                head('Categories'),
                for (final c in LibraryCategory.values)
                  option(c.label, 'Shuffle from this category', RoutineContentKind.category),
                head('Family messages'),
                for (final m in messages) option(m.title, 'From ${m.senderName}', RoutineContentKind.message),
                const SizedBox(height: AppSpacing.l),
              ],
            ),
          ),
        );
      },
    );
    if (picked != null) _set((r) => r.copyWith(contentLabel: picked.$1, contentKind: picked.$2));
  }

  void _save() {
    setState(() => _submitted = true);
    final valid = _form.currentState!.validate();
    if (!valid || _draft.weekdays.isEmpty) return;
    final routine = _draft.copyWith(name: _name.text.trim());
    ref.read(routinesProvider.notifier).save(routine);
    final online = ref.read(currentDeviceProvider).isOnline;
    final local = ref.read(standaloneProvider);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            local
                ? 'Routine saved on this phone.'
                : online
                ? 'Routine saved on the box. It runs even without Internet.'
                : 'Routine saved. It reaches the box when it reconnects.',
          ),
        ),
      );
    if (_editing) {
      context.pop();
    } else {
      context.go(AppRoutes.routine(routine.id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = _draft;
    return Scaffold(
      body: SafeArea(
        child: Form(
          key: _form,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(AppSpacing.page, AppSpacing.xl, AppSpacing.page, 0),
                child: ScreenTopBar(
                  title: _editing ? 'Edit routine' : 'New routine',
                  backIcon: Icons.close_rounded,
                  backTooltip: 'Cancel',
                  trailing: TextButton(onPressed: _save, child: const Text('Save')),
                ),
              ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(AppSpacing.page, 18, AppSpacing.page, AppSpacing.xl),
                  children: [
                    const FieldLabel('Name'),
                    TextFormField(
                      controller: _name,
                      textCapitalization: TextCapitalization.sentences,
                      decoration: const InputDecoration(hintText: 'e.g. Morning music'),
                      validator: (v) => (v ?? '').trim().isEmpty ? 'Give the routine a name.' : null,
                    ),
                    const SizedBox(height: 18),
                    const FieldLabel('Time'),
                    AppCard(
                      onTap: _pickTime,
                      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.cardInset, vertical: AppSpacing.s),
                      child: Semantics(
                        button: true,
                        label: 'Time, ${d.timeLabel}. Change',
                        excludeSemantics: true,
                        child: Row(
                          children: [
                            Expanded(child: Text(d.timeLabel, style: context.text.headlineLarge)),
                            const Icon(Icons.schedule_rounded, color: AppColors.muted),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 18),
                    const FieldLabel('Repeat on'),
                    Row(
                      children: [
                        for (var day = 1; day <= 7; day++) ...[
                          if (day > 1) const SizedBox(width: 6),
                          Expanded(
                            child: _DayToggle(
                              day: day,
                              selected: d.weekdays.contains(day),
                              onTap: () => _set((r) {
                                final days = {...r.weekdays};
                                days.contains(day) ? days.remove(day) : days.add(day);
                                return r.copyWith(weekdays: days);
                              }),
                            ),
                          ),
                        ],
                      ],
                    ),
                    Wrap(
                      children: [
                        TextButton(
                          onPressed: () => _set((r) => r.copyWith(weekdays: {1, 2, 3, 4, 5, 6, 7})),
                          child: const Text('Every day'),
                        ),
                        TextButton(
                          onPressed: () => _set((r) => r.copyWith(weekdays: {1, 2, 3, 4, 5})),
                          child: const Text('Weekdays'),
                        ),
                        TextButton(
                          onPressed: () => _set((r) => r.copyWith(weekdays: {6, 7})),
                          child: const Text('Weekends'),
                        ),
                      ],
                    ),
                    if (_submitted && d.weekdays.isEmpty)
                      Text(
                        'Choose at least one day.',
                        style: context.text.bodySmall?.copyWith(color: AppColors.danger),
                      ),
                    const SizedBox(height: AppSpacing.s),
                    const FieldLabel('What plays'),
                    AppCard(
                      onTap: _pickContent,
                      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.cardInset, vertical: 10),
                      child: Row(
                        children: [
                          IconTile(
                            icon: d.contentKind.icon,
                            background: d.contentKind.tint,
                            foreground: d.contentKind.ink,
                          ),
                          const SizedBox(width: AppSpacing.m),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(d.contentLabel, style: context.text.labelMedium),
                                const SizedBox(height: 2),
                                Text('${d.contentKind.noun} · on the box', style: context.text.bodySmall),
                              ],
                            ),
                          ),
                          Text(
                            'Change',
                            style: context.text.labelMedium?.copyWith(fontSize: 14, color: AppColors.accent),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 18),
                    const FieldLabel('Duration'),
                    SegmentedPills<int>(
                      semanticLabel: 'Duration',
                      options: const [(15, '15 min'), (30, '30 min'), (45, '45 min'), (60, '1 h')],
                      selected: d.duration.inMinutes,
                      onSelected: (m) => _set((r) => r.copyWith(duration: Duration(minutes: m))),
                    ),
                    const SizedBox(height: 18),
                    AppCard(
                      child: SwitchRow(
                        title: 'Active',
                        description: 'Turn off to keep the routine without running it.',
                        value: d.isActive,
                        onChanged: (v) => _set((r) => r.copyWith(isActive: v, clearPause: true)),
                      ),
                    ),
                    const SizedBox(height: 18),
                    const FieldLabel('If the box is off at this time'),
                    for (final p in MissedPolicy.values) ...[
                      SelectableCard(
                        selected: d.missedPolicy == p,
                        onTap: () => _set((r) => r.copyWith(missedPolicy: p)),
                        title: p == MissedPolicy.skip ? '${p.title} (recommended)' : p.title,
                        subtitle: p.description,
                      ),
                      const SizedBox(height: AppSpacing.s),
                    ],
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(AppSpacing.page, AppSpacing.s, AppSpacing.page, AppSpacing.xl),
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton(onPressed: _save, child: const Text('Save routine')),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DayToggle extends StatelessWidget {
  const _DayToggle({required this.day, required this.selected, required this.onTap});

  final int day;
  final bool selected;
  final VoidCallback onTap;

  static const _full = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: _full[day - 1],
      excludeSemantics: true,
      child: Material(
        color: selected ? AppColors.ink : AppColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: AppRadius.tile,
          side: BorderSide(color: selected ? AppColors.ink : AppColors.inputBorder),
        ),
        child: InkWell(
          borderRadius: AppRadius.tile,
          onTap: onTap,
          child: SizedBox(
            height: AppSizes.minTouch,
            child: Center(
              child: Text(
                Routine.weekdayNames[day - 1].substring(0, 1),
                style: context.text.labelMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: selected ? AppColors.ground : AppColors.ink,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

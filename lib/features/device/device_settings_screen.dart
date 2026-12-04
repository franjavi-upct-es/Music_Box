import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/router/app_router.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_tokens.dart';
import '../../core/theme/app_typography.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/controls.dart';
import '../../core/widgets/device_status_card.dart';
import '../../core/widgets/surfaces.dart';
import '../../data/backend/backend.dart';
import '../../data/box_store.dart';
import '../../data/family_store.dart';
import '../../data/remote_sync.dart';
import '../../data/stores.dart';
import '../../domain/box.dart';
import '../../domain/device.dart';
import '../../domain/family.dart';
import '../../domain/routine.dart';

/// Box settings (spec §2.7 screen 04). Every change is saved on the box.
class DeviceSettingsScreen extends ConsumerWidget {
  const DeviceSettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final local = ref.watch(standaloneProvider);
    final s = ref.watch(boxSettingsProvider);
    final device = ref.watch(currentDeviceProvider);
    final store = ref.read(boxSettingsProvider.notifier);
    final isAdmin = ref.watch(currentMemberProvider).role == MemberRole.administrator;

    Future<void> pickQuiet({required bool from}) async {
      final minutes = from ? s.quietFromMinutes : s.quietToMinutes;
      final t = await showTimePicker(
        context: context,
        initialTime: TimeOfDay(hour: minutes ~/ 60, minute: minutes % 60),
        builder: (context, child) =>
            MediaQuery(data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true), child: child!),
      );
      if (t == null) return;
      final m = t.hour * 60 + t.minute;
      store.update((x) => from ? x.copyWith(quietFromMinutes: m) : x.copyWith(quietToMinutes: m));
    }

    Widget timeButton(String label, int minutes, bool from) => Expanded(
      child: Semantics(
        button: true,
        label: '$label ${BoxSettings.hhmm(minutes)}. Change',
        excludeSemantics: true,
        child: AppCard(
          onTap: s.quietHours ? () => pickQuiet(from: from) : null,
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.m, vertical: AppSpacing.s),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: context.text.labelSmall?.copyWith(color: AppColors.inkSoft)),
              const SizedBox(height: 2),
              Text(
                BoxSettings.hhmm(minutes),
                style: context.text.labelMedium?.copyWith(color: s.quietHours ? AppColors.ink : AppColors.muted),
              ),
            ],
          ),
        ),
      ),
    );

    Widget block(String label, List<Widget> children) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: AppSpacing.l),
        GroupLabel(label),
        const SizedBox(height: AppSpacing.s),
        AppCard(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
        ),
      ],
    );

    Widget padded(Widget child) => Padding(
      padding: const EdgeInsets.fromLTRB(AppSpacing.cardInset, AppSpacing.m, AppSpacing.cardInset, AppSpacing.m),
      child: child,
    );

    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(AppSpacing.page, AppSpacing.l, AppSpacing.page, AppSpacing.xxl),
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: BackLink(label: 'Device', onPressed: () => context.go(AppRoutes.device)),
            ),
            const SizedBox(height: AppSpacing.s),
            Semantics(header: true, child: Text('Box settings', style: context.text.headlineMedium)),
            if (local) ...[
              const SizedBox(height: AppSpacing.m),
              const InfoNote(
                text: 'These settings are saved on this phone. Applying them to the box requires cloud sync.',
              ),
            ] else if (!device.isOnline) ...[
              const SizedBox(height: AppSpacing.m),
              const Callout(
                icon: Icons.schedule_rounded,
                background: AppColors.amberSoft,
                foreground: Color(0xFF4A3200),
                iconColor: AppColors.amberInk,
                bordered: false,
                child: Text('The box is offline. Changes are saved and applied when it reconnects.'),
              ),
            ],
            block('Sound', [
              padded(
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(child: Text('Maximum volume', style: context.text.labelMedium)),
                        Text('${s.maxVolume}%', style: context.text.labelMedium?.copyWith(fontWeight: FontWeight.w700)),
                      ],
                    ),
                    Slider(
                      value: s.maxVolume.toDouble(),
                      min: 30,
                      max: 100,
                      divisions: 14,
                      label: '${s.maxVolume}%',
                      semanticFormatterCallback: (v) => '${v.round()} percent',
                      onChanged: (v) => store.update((x) => x.copyWith(maxVolume: v.round())),
                    ),
                    Text('The volume wheel on the box can’t go beyond this.', style: context.text.bodySmall),
                  ],
                ),
              ),
              const Divider(indent: AppSpacing.cardInset, endIndent: AppSpacing.cardInset),
              SwitchRow(
                title: 'Spoken hints',
                description: 'The box says the category name as the dial turns.',
                value: s.spokenHints,
                onChanged: (v) => store.update((x) => x.copyWith(spokenHints: v)),
              ),
            ]),
            block('Hours', [
              SwitchRow(
                title: 'Quiet hours',
                description: 'No routines or sounds between these times. Family messages wait until morning.',
                value: s.quietHours,
                onChanged: (v) => store.update((x) => x.copyWith(quietHours: v)),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(AppSpacing.cardInset, 0, AppSpacing.cardInset, AppSpacing.m),
                child: Row(
                  children: [
                    timeButton('From', s.quietFromMinutes, true),
                    const SizedBox(width: 10),
                    timeButton('To', s.quietToMinutes, false),
                  ],
                ),
              ),
            ]),
            block('Playback', [
              padded(
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text('Playback order', style: context.text.labelMedium),
                    const SizedBox(height: AppSpacing.s),
                    SegmentedPills<PlaybackOrder>(
                      semanticLabel: 'Playback order',
                      options: [for (final o in PlaybackOrder.values) (o, o.label)],
                      selected: s.playbackOrder,
                      onSelected: (o) => store.update((x) => x.copyWith(playbackOrder: o)),
                    ),
                  ],
                ),
              ),
              const Divider(indent: AppSpacing.cardInset, endIndent: AppSpacing.cardInset),
              padded(
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text('Missed routines (default)', style: context.text.labelMedium),
                    const SizedBox(height: AppSpacing.s),
                    SegmentedPills<MissedPolicy>(
                      semanticLabel: 'Missed routines',
                      options: const [(MissedPolicy.skip, 'Skip them'), (MissedPolicy.playLate, 'Play late')],
                      selected: s.missedRoutines,
                      onSelected: (p) => store.update((x) => x.copyWith(missedRoutines: p)),
                    ),
                  ],
                ),
              ),
              const Divider(indent: AppSpacing.cardInset, endIndent: AppSpacing.cardInset),
              SwitchRow(
                title: 'Family messages come first',
                description: 'A routine waits until a family message has finished.',
                value: s.messagesFirst,
                onChanged: (v) => store.update((x) => x.copyWith(messagesFirst: v)),
              ),
            ]),
            if (!local)
              block('Storage', [
                padded(
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              '${Fmt.storage(device.storageUsedGb)} of ${Fmt.storage(device.storageTotalGb)} used',
                              style: context.text.labelMedium,
                            ),
                          ),
                          Text(
                            '${Fmt.storage(device.storageTotalGb - device.storageUsedGb)} free',
                            style: context.text.bodySmall,
                          ),
                        ],
                      ),
                      const SizedBox(height: AppSpacing.s),
                      StorageBar(
                        ratio: device.storageRatio,
                        track: AppColors.neutralChip,
                        fill: AppColors.accent,
                        height: 8,
                      ),
                    ],
                  ),
                ),
              ]),
            block('Updates', [
              SwitchRow(
                title: 'Install updates at night',
                description: local
                    ? 'Allow the box to install updates automatically.'
                    : 'Version ${device.softwareVersion}',
                value: s.autoUpdates,
                onChanged: (v) => store.update((x) => x.copyWith(autoUpdates: v)),
              ),
            ]),
            if (!local && isAdmin && device.id.isNotEmpty) _RemoveBox(device: device),
          ],
        ),
      ),
    );
  }
}

/// Removes the box from the family (administrators). Its settings, routines,
/// cards and messages go; the box forgets the family on its next sync and can
/// then be set up by anyone.
class _RemoveBox extends ConsumerStatefulWidget {
  const _RemoveBox({required this.device});
  final MusicBoxDevice device;

  @override
  ConsumerState<_RemoveBox> createState() => _RemoveBoxState();
}

class _RemoveBoxState extends ConsumerState<_RemoveBox> {
  bool _busy = false;

  void _toast(String text) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));

  Future<void> _remove() async {
    final d = widget.device;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text('Remove ${d.name}?'),
        content: const Text(
          'Its settings, routines, cards and messages are deleted. The box forgets this family the next time '
          'it connects, and can then be set up again. Songs and memories stay in the library.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Cancel')),
          TextButton(
            style: TextButton.styleFrom(foregroundColor: AppColors.danger),
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    try {
      await ref.read(devicesProvider.notifier).remove(d.id);
      // Messages, cards, routines and settings of the box went with it.
      if (ref.read(backendProvider).isRemote) await ref.read(remoteSyncProvider.notifier).load();
      if (!mounted) return;
      _toast('${d.name} was removed from the family.');
      context.go(AppRoutes.home);
    } on BackendException catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      _toast(e.message);
    }
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: AppSpacing.xl),
    child: OutlinedButton.icon(
      style: OutlinedButton.styleFrom(foregroundColor: AppColors.danger),
      onPressed: _busy ? null : _remove,
      icon: const Icon(Icons.link_off_rounded),
      label: Text(_busy ? 'Removing…' : 'Remove this box from the family'),
    ),
  );
}

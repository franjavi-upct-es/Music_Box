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
import '../../data/stores.dart';
import '../../domain/message.dart';
import '../messages/widgets/message_tile.dart';

/// Home (spec §2.2): understand the state of the system at a glance.
///
/// Online and offline are the same screen: when the box is offline a
/// "Nothing is lost" banner appears and waiting messages show as Pending.
class DashboardScreen extends ConsumerWidget {
  const DashboardScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final now = ref.watch(clockProvider)();
    final profile = ref.watch(currentProfileProvider);
    final device = ref.watch(currentDeviceProvider);
    final messages = ref.watch(currentMessagesProvider);
    final next = ref.watch(nextRoutineProvider);
    final waiting = messages.where((m) => m.status.isWaiting).length;
    final recent = messages.where((m) => m.status != DeliveryStatus.draft).take(2).toList();

    final local = ref.watch(standaloneProvider);

    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(AppSpacing.page, AppSpacing.xl, AppSpacing.page, AppSpacing.xxl),
          children: [
            Row(
              children: [
                if (!local) ...[
                  InitialAvatar(initial: profile.initial, color: AppColors.music, size: 48),
                  const SizedBox(width: AppSpacing.m),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        local ? Fmt.greeting(now) : '${Fmt.greeting(now)}, ${ref.watch(sessionProvider).userName}',
                        style: context.text.bodyMedium?.copyWith(fontSize: 14, color: AppColors.muted),
                      ),
                      const SizedBox(height: 2),
                      Semantics(header: true, child: Text(profile.boxName, style: context.text.headlineSmall)),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.xl),
            if (local)
              AppCard(
                child: NavRow(
                  icon: device.id.isEmpty ? Icons.bluetooth_searching_rounded : Icons.speaker_outlined,
                  title: device.id.isEmpty ? 'Connect a box' : device.name,
                  meta: device.id.isEmpty ? 'Set up the box over Bluetooth' : 'Wi-Fi set to “${device.wifiName}”',
                  onTap: () => device.id.isEmpty ? context.push(AppRoutes.pairBox) : context.go(AppRoutes.device),
                ),
              )
            else
              DeviceStatusCard(device: device, now: now, waitingCount: waiting),
            if (!local && !device.isOnline) ...[
              const SizedBox(height: AppSpacing.xl),
              _OfflineBanner(waiting: waiting, onCheck: () => context.go(AppRoutes.connection)),
            ],
            const SizedBox(height: AppSpacing.xl),
            const SectionHeader(title: 'Quick actions'),
            const SizedBox(height: AppSpacing.s),
            _QuickActions(
              actions: [
                _QuickAction(
                  icon: Icons.mic_rounded,
                  label: 'New message',
                  primary: true,
                  onTap: () {
                    ref.read(messageDraftProvider.notifier).startNew();
                    context.push(AppRoutes.record);
                  },
                ),
                _QuickAction(
                  icon: Icons.music_note_rounded,
                  label: 'Add music',
                  onTap: () => context.go(AppRoutes.library),
                ),
                _QuickAction(icon: Icons.nfc_rounded, label: 'NFC cards', onTap: () => context.go(AppRoutes.nfcCards)),
                _QuickAction(
                  icon: Icons.favorite_border_rounded,
                  label: 'New memory',
                  onTap: () => context.push(AppRoutes.recordMemory),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.xl),
            SectionHeader(
              title: 'Recent messages',
              actionLabel: 'See all',
              onAction: () => context.go(AppRoutes.messages),
            ),
            const SizedBox(height: AppSpacing.xs),
            if (recent.isEmpty)
              InfoNote(
                text: local
                    ? 'No messages yet. Record a voice message to save on this phone.'
                    : 'No messages yet. Record the first one: it plays on the box without Internet.',
              )
            else
              CardList(
                children: [
                  for (final m in recent)
                    MessageTile(message: m, now: now, onTap: () => context.go(AppRoutes.messages)),
                ],
              ),
            if (next != null) ...[
              const SizedBox(height: AppSpacing.xl),
              SectionHeader(
                title: local ? 'Next saved routine' : 'Next routine',
                actionLabel: 'All routines',
                onAction: () => context.go(AppRoutes.routines),
              ),
              const SizedBox(height: AppSpacing.xs),
              AppCard(
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.cardInset, vertical: AppSpacing.m),
                child: Row(
                  children: [
                    const IconTile(
                      icon: Icons.spa_outlined,
                      background: AppColors.wellbeing,
                      foreground: AppColors.wellbeingInk,
                      size: 40,
                    ),
                    const SizedBox(width: AppSpacing.m),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(next.routine.name, style: context.text.labelMedium),
                          const SizedBox(height: 2),
                          Text(
                            '${next.routine.daysLabel} · ${Fmt.longDuration(next.routine.duration)} · ${next.routine.contentLabel}',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: context.text.bodySmall,
                          ),
                        ],
                      ),
                    ),
                    Text(next.routine.timeLabel, style: context.text.titleLarge?.copyWith(fontSize: 22)),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Four tiles in a row on most phones. When a label's longest word wouldn't
/// fit in a quarter of the width (small phone or large text), they become a
/// 2 × 2 grid with the icon beside the label.
class _QuickActions extends StatelessWidget {
  const _QuickActions({required this.actions});

  final List<_QuickAction> actions;
  static const _gap = 10.0;

  @override
  Widget build(BuildContext context) {
    final style = _QuickAction.labelStyle(context);
    final scaler = MediaQuery.textScalerOf(context);
    final longestWord = [
      for (final a in actions)
        for (final word in a.label.split(' '))
          (TextPainter(
            text: TextSpan(text: word, style: style),
            textScaler: scaler,
            textDirection: TextDirection.ltr,
            maxLines: 1,
          )..layout()).width,
    ].reduce((a, b) => a > b ? a : b);

    return LayoutBuilder(
      builder: (context, c) {
        final tileWidth = (c.maxWidth - _gap * (actions.length - 1)) / actions.length;
        final fitsInOneRow = longestWord <= tileWidth - 2 * _QuickAction.inset;
        if (fitsInOneRow) {
          return IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (i, a) in actions.indexed) ...[if (i > 0) const SizedBox(width: _gap), Expanded(child: a)],
              ],
            ),
          );
        }
        final half = (c.maxWidth - _gap) / 2;
        return Wrap(
          spacing: _gap,
          runSpacing: _gap,
          children: [for (final a in actions) SizedBox(width: half, child: a.copyWith(horizontal: true))],
        );
      },
    );
  }
}

class _QuickAction extends StatelessWidget {
  const _QuickAction({
    required this.icon,
    required this.label,
    required this.onTap,
    this.primary = false,
    this.horizontal = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool primary;

  /// Icon beside the label (2 × 2 grid) instead of above it.
  final bool horizontal;

  static const inset = 4.0;

  static TextStyle? labelStyle(BuildContext context) => context.text.labelSmall?.copyWith(fontSize: 13, height: 1.2);

  _QuickAction copyWith({bool? horizontal}) =>
      _QuickAction(icon: icon, label: label, onTap: onTap, primary: primary, horizontal: horizontal ?? this.horizontal);

  @override
  Widget build(BuildContext context) {
    final fg = primary ? Colors.white : AppColors.ink;
    final text = Text(
      label,
      textAlign: horizontal ? TextAlign.start : TextAlign.center,
      style: labelStyle(context)?.copyWith(color: fg),
    );
    return Semantics(
      button: true,
      excludeSemantics: true,
      label: label,
      child: Material(
        color: primary ? AppColors.accent : AppColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: AppRadius.card,
          side: BorderSide(color: primary ? AppColors.accent : AppColors.border),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: horizontal ? AppSizes.button : 84),
            child: Padding(
              padding: horizontal
                  ? const EdgeInsets.symmetric(horizontal: AppSpacing.m, vertical: AppSpacing.s)
                  : const EdgeInsets.symmetric(horizontal: inset, vertical: AppSpacing.m),
              child: horizontal
                  ? Row(
                      children: [
                        Icon(icon, color: fg),
                        const SizedBox(width: AppSpacing.s),
                        Expanded(child: text),
                      ],
                    )
                  : Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(icon, color: fg),
                        const SizedBox(height: 6),
                        text,
                      ],
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

class _OfflineBanner extends StatelessWidget {
  const _OfflineBanner({required this.waiting, required this.onCheck});

  final int waiting;
  final VoidCallback onCheck;

  @override
  Widget build(BuildContext context) {
    final what = waiting == 0 ? 'New messages' : '$waiting ${waiting == 1 ? 'message' : 'messages'}';
    return Callout(
      icon: Icons.info_outline_rounded,
      background: AppColors.amberSoft,
      foreground: const Color(0xFF4A3200),
      iconColor: AppColors.amberInk,
      bordered: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Nothing is lost', style: context.text.labelMedium?.copyWith(color: const Color(0xFF4A3200))),
          const SizedBox(height: 4),
          Text(
            '$what will arrive automatically when the box is back online. Music and routines already on the box keep working.',
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: onCheck,
              style: TextButton.styleFrom(foregroundColor: AppColors.amberInk, padding: EdgeInsets.zero),
              child: const Text('Check connection'),
            ),
          ),
        ],
      ),
    );
  }
}

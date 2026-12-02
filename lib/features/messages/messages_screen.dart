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
import '../../domain/message.dart';
import 'widgets/delivery_timeline.dart';
import 'widgets/message_tile.dart';
import '../../core/widgets/fit_text.dart';

enum _Filter { all, waiting, drafts }

/// Family messages overview (spec §2.4 screen 01).
class MessagesScreen extends ConsumerStatefulWidget {
  const MessagesScreen({super.key});

  @override
  ConsumerState<MessagesScreen> createState() => _MessagesScreenState();
}

class _MessagesScreenState extends ConsumerState<MessagesScreen> {
  _Filter _filter = _Filter.all;

  void _openMessage(FamilyMessage m, DateTime now) {
    if (m.status == DeliveryStatus.draft) {
      ref.read(messageDraftProvider.notifier).resume(m);
      context.push(AppRoutes.preview);
      return;
    }
    showModalBottomSheet<void>(
      context: context,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(AppSpacing.page, 0, AppSpacing.page, AppSpacing.xxl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(m.title, style: context.text.titleLarge),
              const SizedBox(height: 4),
              Text(
                '${m.senderName} · ${Fmt.dayAndTime(m.createdAt, now)} · ${Fmt.duration(m.duration)}',
                style: context.text.bodySmall,
              ),
              if (m.description.isNotEmpty) ...[const SizedBox(height: AppSpacing.m), Text(m.description)],
              const SizedBox(height: AppSpacing.xl),
              DeliveryTimeline(current: m.status),
              const SizedBox(height: AppSpacing.l),
              InfoNote(
                text: switch (m.status) {
                  DeliveryStatus.uploaded => 'The server has it. The box downloads it the next time it connects.',
                  DeliveryStatus.pending => 'Waiting for the box to come online. Nothing is lost.',
                  DeliveryStatus.delivered => 'Saved on the box. It plays without Internet.',
                  DeliveryStatus.played => 'The box reported that it was played.',
                  DeliveryStatus.draft => 'Not sent yet.',
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final local = ref.watch(standaloneProvider);
    final now = ref.watch(clockProvider)();
    final profile = ref.watch(currentProfileProvider);
    final all = ref.watch(currentMessagesProvider);
    final waiting = all.where((m) => m.status.isWaiting).length;
    final drafts = all.where((m) => m.status == DeliveryStatus.draft).length;
    final shown = switch (_filter) {
      _Filter.all => all,
      _Filter.waiting => all.where((m) => m.status.isWaiting).toList(),
      _Filter.drafts => all.where((m) => m.status == DeliveryStatus.draft).toList(),
    };

    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(AppSpacing.page, AppSpacing.xl, AppSpacing.page, AppSpacing.xxl),
          children: [
            Row(
              children: [
                Expanded(
                  child: Semantics(header: true, child: FitText('Messages', style: context.text.headlineLarge)),
                ),
                if (!local)
                  Semantics(
                    label: 'Recipient: ${profile.name}',
                    excludeSemantics: true,
                    child: Container(
                      height: AppSizes.minTouch,
                      padding: const EdgeInsets.fromLTRB(6, 0, 12, 0),
                      decoration: BoxDecoration(
                        color: AppColors.surface,
                        border: Border.all(color: AppColors.border),
                        borderRadius: const BorderRadius.all(AppRadius.pill),
                      ),
                      child: Row(
                        children: [
                          InitialAvatar(initial: profile.initial, color: AppColors.music, size: 32),
                          const SizedBox(width: 6),
                          Text('To ${profile.name}', style: context.text.labelMedium?.copyWith(fontSize: 14)),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 18),
            Semantics(
              button: true,
              child: Material(
                color: AppColors.accent,
                borderRadius: AppRadius.hero,
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: () {
                    ref.read(messageDraftProvider.notifier).startNew();
                    context.push(AppRoutes.record);
                  },
                  child: Padding(
                    padding: const EdgeInsets.all(AppSpacing.l),
                    child: Row(
                      children: [
                        ExcludeSemantics(
                          child: Container(
                            width: 56,
                            height: 56,
                            decoration: const BoxDecoration(color: AppColors.surface, shape: BoxShape.circle),
                            child: const Icon(Icons.mic_rounded, color: AppColors.accent, size: 28),
                          ),
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('Record a message', style: context.text.titleLarge?.copyWith(color: Colors.white)),
                              const SizedBox(height: 2),
                              Text(
                                '${profile.name} hears it on her Music Box',
                                style: context.text.bodyMedium?.copyWith(fontSize: 14, color: AppColors.onAccentMuted),
                              ),
                            ],
                          ),
                        ),
                        const Icon(Icons.chevron_right_rounded, color: Colors.white),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 18),
            FilterPills<_Filter>(
              semanticLabel: 'Filter messages',
              options: [
                (_Filter.all, 'All'),
                if (!local) (_Filter.waiting, 'Waiting · $waiting'),
                (_Filter.drafts, 'Drafts · $drafts'),
              ],
              selected: _filter,
              onSelected: (f) => setState(() => _filter = f),
            ),
            const SizedBox(height: AppSpacing.m),
            if (shown.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: AppSpacing.l),
                child: InfoNote(
                  icon: Icons.check_circle_outline_rounded,
                  text: switch (_filter) {
                    _Filter.waiting => 'Nothing waiting. Every message has reached the box.',
                    _Filter.drafts => 'No drafts.',
                    _Filter.all => 'No messages yet.',
                  },
                ),
              )
            else
              CardList(
                children: [for (final m in shown) MessageTile(message: m, now: now, onTap: () => _openMessage(m, now))],
              ),
            const SizedBox(height: AppSpacing.l),
            InfoNote(
              text: local
                  ? 'Voice drafts are saved on this phone.'
                  : 'Delivered means the audio is saved on ${profile.name}’s box and plays without Internet. '
                        'Played appears once the box reports it.',
            ),
          ],
        ),
      ),
    );
  }
}

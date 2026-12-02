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
import '../../data/stores.dart';
import '../../domain/message.dart';
import 'widgets/delivery_timeline.dart';

/// Message delivery (spec §2.4 screen 04): send now, schedule, NFC card, draft.
class MessageDeliveryScreen extends ConsumerWidget {
  const MessageDeliveryScreen({super.key});

  static IconData _icon(DeliveryOption o) => switch (o) {
    DeliveryOption.sendNow => Icons.send_rounded,
    DeliveryOption.schedule => Icons.calendar_today_outlined,
    DeliveryOption.linkCard => Icons.nfc_rounded,
    DeliveryOption.draft => Icons.edit_outlined,
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final draft = ref.watch(messageDraftProvider);
    final ctrl = ref.read(messageDraftProvider.notifier);
    final now = ref.watch(clockProvider)();
    final local = ref.watch(standaloneProvider);
    final device = ref.watch(devicesProvider).where((d) => d.id == draft.recipientDeviceId).firstOrNull;
    final owner = ref.watch(profilesProvider).where((p) => p.deviceId == device?.id).firstOrNull?.name;
    final destination = owner == null || owner.isEmpty ? 'the box' : '$owner’s box';
    final online = device?.isOnline ?? false;
    final draftOnly = local || device == null;
    final scheduled = draft.scheduledFor ?? DateTime(now.year, now.month, now.day + 1, 10);
    final cards = ref.watch(nfcCardsProvider).where((c) => c.isActive).toList();
    final card = cards.where((c) => c.id == draft.nfcCardId).firstOrNull ?? cards.firstOrNull;
    final methods = draftOnly
        ? const [DeliveryOption.draft]
        : [
            for (final option in DeliveryOption.values)
              if (option != DeliveryOption.linkCard || card != null) option,
          ];
    final option = methods.contains(draft.option) ? draft.option : methods.first;

    String subtitle(DeliveryOption o) => switch (o) {
      DeliveryOption.sendNow =>
        online ? 'Arrives in seconds while $destination is online.' : 'Arrives as soon as $destination reconnects.',
      DeliveryOption.schedule => 'Choose the day and time it plays on the box.',
      DeliveryOption.linkCard => 'Play it by placing the card on the box.',
      DeliveryOption.draft => local ? 'Keep the recording on this phone.' : 'Keep it here and send it later.',
    };

    Future<void> pickDate() async {
      final d = await showDatePicker(
        context: context,
        initialDate: scheduled,
        firstDate: DateTime(now.year, now.month, now.day),
        lastDate: now.add(const Duration(days: 365)),
      );
      if (d != null) ctrl.setSchedule(DateTime(d.year, d.month, d.day, scheduled.hour, scheduled.minute));
    }

    Future<void> pickTime() async {
      final t = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(scheduled));
      if (t != null) ctrl.setSchedule(DateTime(scheduled.year, scheduled.month, scheduled.day, t.hour, t.minute));
    }

    Widget? expandedFor(DeliveryOption o) => switch (o) {
      DeliveryOption.schedule => Row(
        children: [
          Expanded(
            child: _PickerButton(label: 'Day', value: Fmt.shortDate(scheduled), onPressed: pickDate),
          ),
          const SizedBox(width: AppSpacing.s),
          Expanded(
            child: _PickerButton(label: 'Time', value: Fmt.clock(scheduled), onPressed: pickTime),
          ),
        ],
      ),
      DeliveryOption.linkCard => DropdownButtonFormField<String>(
        initialValue: card?.id,
        decoration: const InputDecoration(labelText: 'Card'),
        items: [for (final c in cards) DropdownMenuItem(value: c.id, child: Text(c.name))],
        onChanged: (v) => v == null ? null : ctrl.setCard(v),
      ),
      _ => null,
    };

    void submit() {
      final finalDraft = draft.copyWith(
        option: option,
        scheduledFor: option == DeliveryOption.schedule ? scheduled : null,
        nfcCardId: option == DeliveryOption.linkCard ? card?.id : null,
      );
      ref.read(messagesProvider.notifier).submit(finalDraft, senderName: ref.read(sessionProvider).userName);
      final text = switch (option) {
        DeliveryOption.sendNow =>
          online
              ? 'Sent. It will be on $destination in a few seconds.'
              : 'Sent. It will arrive when $destination is back online.',
        DeliveryOption.schedule => 'Scheduled for ${Fmt.shortDate(scheduled)}, ${Fmt.clock(scheduled)}.',
        DeliveryOption.linkCard => 'Sent and linked to the “${card?.name}” card.',
        DeliveryOption.draft => 'Saved as a draft.',
      };
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(text)));
      ctrl.startNew();
      context.go(AppRoutes.messages);
    }

    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(AppSpacing.page, AppSpacing.xl, AppSpacing.page, 0),
              child: ScreenTopBar(
                title: draftOnly ? 'Save message' : 'Send message',
                backTooltip: 'Back to review',
                onBack: () => context.pop(),
                trailing: Text('Step 3 of 3', style: context.text.bodySmall),
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(AppSpacing.page, AppSpacing.l, AppSpacing.page, AppSpacing.l),
                children: [
                  AppCard(
                    padding: const EdgeInsets.symmetric(horizontal: AppSpacing.cardInset, vertical: AppSpacing.m),
                    child: Row(
                      children: [
                        const IconTile(
                          icon: Icons.mic_rounded,
                          background: AppColors.accentSoft,
                          foreground: AppColors.accent,
                        ),
                        const SizedBox(width: AppSpacing.m),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                draft.title.isEmpty ? 'Untitled message' : draft.title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: context.text.labelMedium,
                              ),
                              const SizedBox(height: 2),
                              Text(
                                draftOnly
                                    ? Fmt.duration(draft.duration)
                                    : '${Fmt.duration(draft.duration)} · To ${device.name}',
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                                style: context.text.bodySmall,
                              ),
                            ],
                          ),
                        ),
                        if (!draftOnly) ConnectionPill(online: online),
                      ],
                    ),
                  ),
                  if (!draftOnly && !online) ...[
                    const SizedBox(height: AppSpacing.m),
                    Callout(
                      icon: Icons.schedule_rounded,
                      background: AppColors.amberSoft,
                      foreground: const Color(0xFF4A3200),
                      iconColor: AppColors.amberInk,
                      bordered: false,
                      child: Text(
                        '$destination is offline. The message waits safely on the server and arrives when the box reconnects.',
                      ),
                    ),
                  ],
                  const SizedBox(height: AppSpacing.xl),
                  Semantics(
                    header: true,
                    child: Text(
                      draftOnly ? 'Save your recording' : 'How should it arrive?',
                      style: context.text.titleSmall,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.s),
                  for (final o in methods) ...[
                    SelectableCard(
                      selected: option == o,
                      onTap: () => ctrl.setOption(o),
                      leading: IconTile(
                        icon: _icon(o),
                        size: 40,
                        background: option == o ? AppColors.accent : AppColors.ground,
                        foreground: option == o ? Colors.white : AppColors.inkSoft,
                      ),
                      title: o.title,
                      subtitle: subtitle(o),
                      expanded: expandedFor(o),
                    ),
                    const SizedBox(height: AppSpacing.s),
                  ],
                  if (!draftOnly) ...[
                    const SizedBox(height: AppSpacing.l),
                    Text('What happens next', style: context.text.labelMedium?.copyWith(fontSize: 14)),
                    const SizedBox(height: AppSpacing.m),
                    const DeliveryTimeline(current: DeliveryStatus.draft),
                    const SizedBox(height: AppSpacing.m),
                    Text(
                      '“Delivered” means it’s saved on the box and plays without Internet. '
                      'It’s removed 24 hours after it’s played, unless it’s linked to a card. '
                      'To keep a recording for good, record a memory in the Library.',
                      style: context.text.bodySmall,
                    ),
                  ],
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(AppSpacing.page, AppSpacing.s, AppSpacing.page, AppSpacing.xl),
              child: FilledButton.icon(onPressed: submit, icon: Icon(_icon(option)), label: Text(option.cta)),
            ),
          ],
        ),
      ),
    );
  }
}

class _PickerButton extends StatelessWidget {
  const _PickerButton({required this.label, required this.value, required this.onPressed});

  final String label;
  final String value;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: '$label: $value. Change',
      excludeSemantics: true,
      child: AppCard(
        onTap: onPressed,
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.m, vertical: AppSpacing.s),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: context.text.labelSmall?.copyWith(color: AppColors.inkSoft)),
            const SizedBox(height: 2),
            Text(value, style: context.text.labelMedium),
          ],
        ),
      ),
    );
  }
}

import 'package:material_ui/material_ui.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/format.dart';
import '../../../core/widgets/delivery_status_chip.dart';
import '../../../core/widgets/surfaces.dart';
import '../../../domain/message.dart';

/// Stable avatar colour per family member.
Color senderColor(String name) => switch (name) {
  'Anna' => AppColors.memories,
  'Javier' => AppColors.wellbeing,
  'Lucía' => AppColors.radio,
  _ => AppColors.music,
};

/// One message row: avatar · title / sender · when · length · status chip.
class MessageTile extends StatelessWidget {
  const MessageTile({super.key, required this.message, required this.now, this.onTap});

  final FamilyMessage message;
  final DateTime now;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final m = message;
    final when = m.status == DeliveryStatus.draft ? 'Not sent' : Fmt.dayAndTime(m.createdAt, now);
    final extra = m.scheduledFor != null
        ? ' · Plays ${Fmt.shortDate(m.scheduledFor!)} ${Fmt.clock(m.scheduledFor!)}'
        : '';
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.cardInset, vertical: AppSpacing.m),
        child: LayoutBuilder(
          builder: (context, c) {
            // Narrow row or large text: the status goes under the text so the
            // title keeps the full width.
            final stacked = c.maxWidth < MediaQuery.textScalerOf(context).scale(260);
            final texts = Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(m.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: context.text.labelMedium),
                const SizedBox(height: 2),
                Text(
                  '${m.senderName} · $when · ${Fmt.duration(m.duration)}$extra',
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: context.text.bodySmall,
                ),
                if (stacked) ...[const SizedBox(height: AppSpacing.xs), DeliveryStatusChip(m.status)],
              ],
            );
            return Row(
              children: [
                InitialAvatar(initial: m.senderInitial, color: senderColor(m.senderName)),
                const SizedBox(width: AppSpacing.m),
                Expanded(child: texts),
                if (!stacked) ...[const SizedBox(width: AppSpacing.s), DeliveryStatusChip(m.status)],
              ],
            );
          },
        ),
      ),
    );
  }
}

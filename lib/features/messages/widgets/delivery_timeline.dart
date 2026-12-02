import 'package:material_ui/material_ui.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../domain/message.dart';
import '../../../core/widgets/fit_text.dart';

/// Five-step tracker Draft → Uploaded → Pending → Delivered → Played.
class DeliveryTimeline extends StatelessWidget {
  const DeliveryTimeline({super.key, required this.current});

  final DeliveryStatus current;

  @override
  Widget build(BuildContext context) {
    final steps = DeliveryStatus.values;
    final at = steps.indexOf(current);
    return Semantics(
      label: 'Delivery progress: ${current.label}, step ${at + 1} of ${steps.length}',
      excludeSemantics: true,
      child: Stack(
        children: [
          Positioned(
            top: 11,
            left: 0,
            right: 0,
            child: FractionallySizedBox(widthFactor: 0.8, child: Container(height: 2, color: AppColors.inputBorder)),
          ),
          Row(
            children: [
              for (final (i, s) in steps.indexed)
                Expanded(
                  child: Column(
                    children: [
                      Container(
                        width: 24,
                        height: 24,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: i < at ? AppColors.pine : (i == at ? AppColors.accent : AppColors.ground),
                          border: Border.all(
                            color: i < at ? AppColors.pine : (i == at ? AppColors.accent : const Color(0xFFC9BBAB)),
                            width: 2,
                          ),
                        ),
                        child: i < at ? const Icon(Icons.check_rounded, size: 14, color: Colors.white) : null,
                      ),
                      const SizedBox(height: 6),
                      FitText(
                        s.label,
                        alignment: Alignment.center,
                        style: context.text.labelSmall?.copyWith(
                          fontWeight: i == at ? FontWeight.w700 : FontWeight.w500,
                          color: i == at ? AppColors.ink : AppColors.muted,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

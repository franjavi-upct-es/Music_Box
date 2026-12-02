import 'package:material_ui/material_ui.dart';

import '../../domain/message.dart';
import '../theme/app_colors.dart';
import 'surfaces.dart';

/// Chip for each [DeliveryStatus]. Colour is never the only signal:
/// every state also has its own icon and label.
class DeliveryStatusChip extends StatelessWidget {
  const DeliveryStatusChip(this.status, {super.key});

  final DeliveryStatus status;

  static ({Color bg, Color fg, IconData icon, bool outlined}) styleOf(DeliveryStatus s) => switch (s) {
    DeliveryStatus.played => (bg: AppColors.pine, fg: Colors.white, icon: Icons.done_all_rounded, outlined: false),
    DeliveryStatus.delivered => (
      bg: AppColors.pineSoft,
      fg: AppColors.pineInk,
      icon: Icons.check_rounded,
      outlined: false,
    ),
    DeliveryStatus.pending => (
      bg: AppColors.amberSoft,
      fg: AppColors.amberInk,
      icon: Icons.schedule_rounded,
      outlined: false,
    ),
    DeliveryStatus.uploaded => (
      bg: AppColors.neutralChip,
      fg: AppColors.inkSoft,
      icon: Icons.cloud_upload_outlined,
      outlined: false,
    ),
    DeliveryStatus.draft => (
      bg: Colors.transparent,
      fg: const Color(0xFF5E5148),
      icon: Icons.edit_outlined,
      outlined: true,
    ),
  };

  @override
  Widget build(BuildContext context) {
    final s = styleOf(status);
    return Semantics(
      label: 'Status: ${status.label}',
      excludeSemantics: true,
      child: Pill(label: status.label, icon: s.icon, background: s.bg, foreground: s.fg, outlined: s.outlined),
    );
  }
}

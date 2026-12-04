import 'package:material_ui/material_ui.dart';

import '../../domain/device.dart';
import '../theme/app_colors.dart';
import '../theme/app_tokens.dart';
import '../theme/app_typography.dart';
import '../utils/format.dart';

/// Dark "vintage radio" card showing connection, sync and storage.
///
/// [waitingCount] > 0 replaces the "up to date" line with a pending notice.
class DeviceStatusCard extends StatelessWidget {
  const DeviceStatusCard({super.key, required this.device, required this.now, this.waitingCount = 0});

  final MusicBoxDevice device;
  final DateTime now;
  final int waitingCount;

  @override
  Widget build(BuildContext context) {
    final online = device.isOnline;
    final when = Fmt.dayAndTime(device.lastSync, now).replaceFirst('Today ', '');
    final headline = online ? 'Connected · Last sync $when' : 'Not connected · Last seen $when';
    final footer = !online || waitingCount > 0
        ? (
            icon: Icons.schedule_rounded,
            color: AppColors.nightWarn,
            text: waitingCount == 0
                ? 'Changes will sync when the box reconnects'
                : '$waitingCount ${waitingCount == 1 ? 'message' : 'messages'} waiting to reach the box',
          )
        : (
            icon: Icons.check_circle_outline_rounded,
            color: AppColors.nightOk,
            text: 'Everything is up to date on the box',
          );

    final body = context.text.bodyMedium!.copyWith(color: AppColors.ground, fontSize: 14);
    final meta = context.text.bodySmall!.copyWith(color: AppColors.nightMuted);

    return Semantics(
      container: true,
      label: 'Device status',
      child: Container(
        padding: const EdgeInsets.all(18),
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
                      Text('Music Box · ${device.room}', style: meta),
                      const SizedBox(height: 4),
                      Text(headline, style: context.text.titleMedium!.copyWith(color: AppColors.ground)),
                    ],
                  ),
                ),
                const SizedBox(width: AppSpacing.m),
                ConnectionPill(online: online, onDark: true),
              ],
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(child: Text('Storage on the box', style: meta)),
                Text('${Fmt.storage(device.storageUsedGb)} of ${Fmt.storage(device.storageTotalGb)}', style: meta),
              ],
            ),
            const SizedBox(height: AppSpacing.s),
            StorageBar(ratio: device.storageRatio, track: AppColors.nightLine, fill: AppColors.nightStorage),
            const SizedBox(height: 14),
            const Divider(color: AppColors.nightLine),
            const SizedBox(height: AppSpacing.m),
            Row(
              children: [
                Icon(footer.icon, size: 18, color: footer.color),
                const SizedBox(width: AppSpacing.s),
                Expanded(child: Text(footer.text, style: body)),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// "Online" / "Offline" pill. Icon + text so it doesn't rely on colour.
class ConnectionPill extends StatelessWidget {
  const ConnectionPill({super.key, required this.online, this.onDark = false});

  final bool online;
  final bool onDark;

  @override
  Widget build(BuildContext context) {
    final bg = online ? AppColors.pineSoft : (onDark ? AppColors.nightLine : AppColors.neutralChip);
    final fg = online ? AppColors.pineInk : (onDark ? AppColors.ground : AppColors.inkSoft);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(color: bg, borderRadius: const BorderRadius.all(AppRadius.pill)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(online ? Icons.wifi_rounded : Icons.wifi_off_rounded, size: 16, color: fg),
          const SizedBox(width: 6),
          Text(
            online ? 'Online' : 'Offline',
            style: context.text.labelSmall!.copyWith(fontSize: 13, fontWeight: FontWeight.w700, color: fg),
          ),
        ],
      ),
    );
  }
}

class StorageBar extends StatelessWidget {
  const StorageBar({super.key, required this.ratio, required this.track, required this.fill, this.height = 6});

  final double ratio;
  final Color track;
  final Color fill;
  final double height;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(height / 2),
      child: LinearProgressIndicator(
        value: ratio.clamp(0, 1),
        minHeight: height,
        backgroundColor: track,
        valueColor: AlwaysStoppedAnimation(fill),
        semanticsLabel: 'Storage used',
        semanticsValue: '${(ratio * 100).round()}%',
      ),
    );
  }
}

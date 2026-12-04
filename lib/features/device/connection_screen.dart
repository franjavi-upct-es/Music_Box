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
import '../../data/remote_sync.dart';
import '../../data/stores.dart';
import '../../core/widgets/fit_text.dart';

enum CheckResult { pending, running, ok, failed }

@immutable
class ConnectionCheck {
  const ConnectionCheck(this.label, this.result, [this.detail]);
  final String label;
  final CheckResult result;
  final String? detail;
}

/// Refreshes the cloud status using the last heartbeat from the box.
class ConnectionTestController extends Notifier<List<ConnectionCheck>?> {
  @override
  List<ConnectionCheck>? build() => null;

  Future<void> run() async {
    state = const [ConnectionCheck('Music Box service', CheckResult.running)];
    try {
      final loaded = await ref.read(remoteSyncProvider.notifier).load();
      if (!ref.mounted) return;
      final device = ref.read(currentDeviceProvider);
      final now = ref.read(clockProvider)();
      state = [
        ConnectionCheck('Music Box service', loaded ? CheckResult.ok : CheckResult.failed),
        if (loaded && device.id.isNotEmpty)
          ConnectionCheck(
            'Box heartbeat',
            device.isOnline ? CheckResult.ok : CheckResult.failed,
            device.isOnline
                ? 'Last reported ${Fmt.dayAndTime(device.lastSync, now)}.'
                : 'Last reported ${Fmt.dayAndTime(device.lastSync, now)}. Check that the box is plugged in and the router is on.',
          ),
      ];
    } on Object {
      if (ref.mounted) {
        state = const [ConnectionCheck('Music Box service', CheckResult.failed, 'Couldn’t refresh box status.')];
      }
    }
  }
}

final connectionTestProvider = NotifierProvider.autoDispose<ConnectionTestController, List<ConnectionCheck>?>(
  ConnectionTestController.new,
);

/// Connection settings (spec §2.7 screen 05).
class ConnectionScreen extends ConsumerWidget {
  const ConnectionScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final device = ref.watch(currentDeviceProvider);
    final local = ref.watch(standaloneProvider);
    final hasBox = device.id.isNotEmpty;
    final checks = ref.watch(connectionTestProvider);
    final running = checks?.any((c) => c.result == CheckResult.running || c.result == CheckResult.pending) ?? false;

    Widget header(IconData icon, Color bg, Color fg, String title, String sub, {Widget? trailing}) => Padding(
      padding: const EdgeInsets.all(AppSpacing.cardInset),
      child: Row(
        children: [
          IconTile(icon: icon, background: bg, foreground: fg, size: 40),
          const SizedBox(width: AppSpacing.m),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Network names like "Casa_Maria" shrink instead of breaking.
                if (title.contains(' '))
                  Text(title, style: context.text.labelMedium)
                else
                  FitText(title, style: context.text.labelMedium),
                const SizedBox(height: 2),
                Text(sub, style: context.text.bodySmall),
              ],
            ),
          ),
          ?trailing,
        ],
      ),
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
            Semantics(header: true, child: Text('Connection', style: context.text.headlineMedium)),
            const SizedBox(height: AppSpacing.l),
            const GroupLabel('Wi-Fi'),
            const SizedBox(height: AppSpacing.s),
            CardList(
              children: [
                header(
                  device.isOnline ? Icons.wifi_rounded : Icons.wifi_off_rounded,
                  device.isOnline ? AppColors.pineSoft : AppColors.neutralChip,
                  device.isOnline ? AppColors.pineInk : AppColors.inkSoft,
                  hasBox ? device.wifiName : 'No network set',
                  local
                      ? (hasBox ? 'Last network configured on the box' : 'Connect a box to set up Wi-Fi')
                      : (device.isOnline ? 'Connected' : 'Not connected'),
                  trailing: local || !hasBox ? null : ConnectionPill(online: device.isOnline),
                ),
                if (hasBox)
                  ActionRow(
                    icon: Icons.swap_horiz_rounded,
                    label: 'Change Wi-Fi network',
                    onTap: () => context.push(AppRoutes.pairBox),
                  ),
              ],
            ),
            const SizedBox(height: AppSpacing.l),
            const GroupLabel('Bluetooth'),
            const SizedBox(height: AppSpacing.s),
            CardList(
              children: [
                header(
                  Icons.bluetooth_rounded,
                  AppColors.neutralChip,
                  AppColors.inkSoft,
                  'Nearby setup',
                  'Hold the two outer buttons on the box together for 3 seconds, until the lights chase red.',
                ),
                ActionRow(
                  icon: Icons.bluetooth_searching_rounded,
                  label: hasBox ? 'Pair again' : 'Connect a box',
                  onTap: () => context.push(AppRoutes.pairBox),
                ),
              ],
            ),
            if (!local) ...[
              const SizedBox(height: AppSpacing.xl),
              const SectionHeader(title: 'Connection test'),
              const SizedBox(height: AppSpacing.xs),
              if (checks == null)
                Text(
                  'Refresh the last heartbeat received from the box.',
                  style: context.text.bodyMedium?.copyWith(fontSize: 14),
                )
              else
                CardList(children: [for (final c in checks) _CheckRow(check: c)]),
              const SizedBox(height: AppSpacing.m),
              OutlinedButton.icon(
                onPressed: running ? null : ref.read(connectionTestProvider.notifier).run,
                style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                icon: const Icon(Icons.network_check_rounded),
                label: Text(checks == null ? 'Run connection test' : 'Run the test again'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _CheckRow extends StatelessWidget {
  const _CheckRow({required this.check});

  final ConnectionCheck check;

  @override
  Widget build(BuildContext context) {
    final icon = switch (check.result) {
      CheckResult.pending => const Icon(Icons.radio_button_unchecked_rounded, color: AppColors.inputBorder, size: 20),
      CheckResult.running => const Padding(
        padding: EdgeInsets.all(2),
        child: CircularProgressIndicator(strokeWidth: 2.5),
      ),
      CheckResult.ok => const Icon(Icons.check_circle_rounded, color: AppColors.pine, size: 20),
      CheckResult.failed => const Icon(Icons.error_rounded, color: AppColors.danger, size: 20),
    };
    final status = switch (check.result) {
      CheckResult.pending => 'waiting',
      CheckResult.running => 'checking',
      CheckResult.ok => 'OK',
      CheckResult.failed => 'problem',
    };
    return Semantics(
      label: '${check.label}: $status. ${check.detail ?? ''}',
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.cardInset, vertical: AppSpacing.m),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox.square(dimension: 20, child: icon),
            const SizedBox(width: AppSpacing.m),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(check.label, style: context.text.bodyMedium?.copyWith(color: AppColors.ink)),
                  if (check.detail != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      check.detail!,
                      style: context.text.bodySmall?.copyWith(
                        color: check.result == CheckResult.failed ? AppColors.danger : AppColors.muted,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/router/app_router.dart';
import '../../core/theme/app_tokens.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/controls.dart';
import '../../core/widgets/device_status_card.dart';
import '../../core/widgets/surfaces.dart';
import '../../data/backend/backend.dart';
import '../../data/remote_sync.dart';
import '../../data/box_store.dart';
import '../../data/stores.dart';

/// Device overview (spec §2.7 screen 01).
class DeviceScreen extends ConsumerWidget {
  const DeviceScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final local = ref.watch(standaloneProvider);
    final now = ref.watch(clockProvider)();
    final device = ref.watch(currentDeviceProvider);
    final cards = ref.watch(nfcCardsProvider);
    final settings = ref.watch(boxSettingsProvider);
    final waiting = ref.watch(currentMessagesProvider).where((m) => m.status.isWaiting).length;
    final unlinked = cards.where((c) => !c.isLinked).length;

    void toast(String t) => ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(t)));

    Widget stat(String label, String value) => Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: context.text.bodySmall),
          const SizedBox(height: 2),
          Text(value, style: context.text.labelMedium),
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
              child: BackLink(label: 'More', onPressed: () => context.go(AppRoutes.more)),
            ),
            const SizedBox(height: AppSpacing.s),
            Semantics(header: true, child: Text(device.name, style: context.text.headlineMedium)),
            const SizedBox(height: AppSpacing.l),
            if (!local) ...[
              DeviceStatusCard(device: device, now: now, waitingCount: waiting),
              const SizedBox(height: AppSpacing.m),
            ],
            if (device.id.isNotEmpty)
              AppCard(
                padding: const EdgeInsets.all(AppSpacing.cardInset),
                child: Row(
                  children: [
                    stat('Software', device.softwareVersion.isEmpty ? '—' : device.softwareVersion),
                    stat('Serial number', device.serial),
                  ],
                ),
              ),
            if (local && device.id.isEmpty)
              FilledButton.icon(
                onPressed: () => context.push(AppRoutes.pairBox),
                icon: const Icon(Icons.bluetooth_searching_rounded),
                label: const Text('Connect a box'),
              ),
            if (!local && device.id.isNotEmpty) ...[
              const SizedBox(height: AppSpacing.m),
              OutlinedButton.icon(
                onPressed: () async {
                  try {
                    final loaded = await ref.read(remoteSyncProvider.notifier).load();
                    if (context.mounted) toast(loaded ? 'Box status refreshed.' : 'Box status is unavailable.');
                  } on Object {
                    if (context.mounted) toast('Couldn’t refresh box status. Try again.');
                  }
                },
                style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                icon: const Icon(Icons.sync_rounded),
                label: const Text('Refresh box status'),
              ),
            ],
            const SizedBox(height: AppSpacing.xl),
            const GroupLabel('Set up the box'),
            const SizedBox(height: AppSpacing.s),
            CardList(
              children: [
                NavRow(
                  icon: Icons.nfc_rounded,
                  title: 'NFC cards',
                  meta: '${cards.length} cards${unlinked == 0 ? '' : ' · $unlinked without content'}',
                  onTap: () => context.go(AppRoutes.nfcCards),
                ),
                NavRow(
                  icon: Icons.tune_rounded,
                  title: 'Dial',
                  meta: '4 positions · spoken hints ${settings.spokenHints ? 'on' : 'off'}',
                  onTap: () => context.go(AppRoutes.dial),
                ),
                NavRow(
                  icon: Icons.settings_outlined,
                  title: 'Box settings',
                  meta: 'Volume ${settings.maxVolume}%${settings.quietHours ? ' · quiet ${settings.quietLabel}' : ''}',
                  onTap: () => context.go(AppRoutes.deviceSettings),
                ),
                NavRow(
                  icon: Icons.wifi_rounded,
                  title: 'Connection',
                  meta: device.id.isEmpty ? 'Bluetooth setup' : 'Wi-Fi “${device.wifiName}”',
                  onTap: () => context.go(AppRoutes.connection),
                ),
              ],
            ),
            // The TEDS Wi-Fi firmware on the local network; a web page can't reach it.
            if (!kIsWeb) ...[
              const SizedBox(height: AppSpacing.xl),
              const GroupLabel('Try the box'),
              const SizedBox(height: AppSpacing.s),
              CardList(
                children: [
                  NavRow(
                    icon: Icons.terminal_rounded,
                    title: 'Box terminal',
                    meta: 'Type commands: lights, motor, songs',
                    onTap: () => context.go(AppRoutes.boxTerminal),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

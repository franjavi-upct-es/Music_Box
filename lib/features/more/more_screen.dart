import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/router/app_router.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_tokens.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/controls.dart';
import '../../core/widgets/surfaces.dart';
import '../../data/backend/backend.dart';
import '../../data/box_store.dart';
import '../../data/family_store.dart';
import '../../data/stores.dart';

/// "More" tab (spec §8): profile, family & access, the music box, account.
class MoreScreen extends ConsumerWidget {
  const MoreScreen({super.key});

  Future<void> _showAccount(BuildContext context, WidgetRef ref) async {
    final session = ref.read(sessionProvider);
    final me = ref.read(currentMemberProvider);
    final signOut = await showModalBottomSheet<bool>(
      context: context,
      builder: (sheet) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(AppSpacing.page, 0, AppSpacing.page, AppSpacing.xl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(session.userName, style: sheet.text.titleLarge),
              const SizedBox(height: 2),
              Text(
                '${session.email.isEmpty ? me.email : session.email} · ${me.role.label}',
                style: sheet.text.bodySmall,
              ),
              const SizedBox(height: AppSpacing.xl),
              OutlinedButton.icon(
                onPressed: () => Navigator.pop(sheet, true),
                style: OutlinedButton.styleFrom(foregroundColor: AppColors.danger),
                icon: const Icon(Icons.logout_rounded),
                label: const Text('Sign out'),
              ),
            ],
          ),
        ),
      ),
    );
    if (signOut == true && context.mounted) {
      ref.read(sessionProvider.notifier).signOut();
      context.go(AppRoutes.welcome);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final local = ref.watch(standaloneProvider);
    final profile = ref.watch(currentProfileProvider);
    final device = ref.watch(currentDeviceProvider);
    final members = ref.watch(familyProvider);
    final invites = ref.watch(invitationsProvider);
    final cards = ref.watch(nfcCardsProvider);
    final me = ref.watch(currentMemberProvider);
    final session = ref.watch(sessionProvider);

    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(AppSpacing.page, AppSpacing.xl, AppSpacing.page, AppSpacing.xxl),
          children: [
            Semantics(header: true, child: Text('More', style: context.text.headlineLarge)),
            const SizedBox(height: AppSpacing.l),
            if (!local) ...[
              AppCard(
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.cardInset, vertical: AppSpacing.m),
                child: Row(
                  children: [
                    InitialAvatar(initial: profile.initial, color: AppColors.music, size: 52),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(profile.name, style: context.text.titleLarge),
                          const SizedBox(height: 2),
                          Text(
                            'Profile · ${profile.language} · ${profile.favouriteGenres.take(2).join(', ')}',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: context.text.bodySmall,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: AppSpacing.l),
              const GroupLabel('Family & access'),
              const SizedBox(height: AppSpacing.s),
              CardList(
                children: [
                  NavRow(
                    icon: Icons.group_outlined,
                    title: 'Family members',
                    meta: '${members.length} people${invites.isEmpty ? '' : ' · ${invites.length} invitation pending'}',
                    onTap: () => context.go(AppRoutes.family),
                  ),
                  NavRow(
                    icon: Icons.mail_outline_rounded,
                    title: 'Invite someone',
                    onTap: () => context.push(AppRoutes.invite),
                  ),
                  NavRow(
                    icon: Icons.shield_outlined,
                    title: 'Permissions',
                    meta: 'Who can change what',
                    onTap: () => context.go(AppRoutes.permissions),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.l),
            ],
            const GroupLabel('Music box'),
            const SizedBox(height: AppSpacing.s),
            CardList(
              children: [
                NavRow(
                  icon: Icons.speaker_outlined,
                  title: 'Device',
                  meta: local
                      ? (device.id.isEmpty ? 'Connect a box' : device.serial)
                      : '${device.isOnline ? 'Online' : 'Offline'} · ${device.room}',
                  onTap: () => context.go(AppRoutes.device),
                ),
                NavRow(
                  icon: Icons.nfc_rounded,
                  title: 'NFC cards',
                  meta: '${cards.length} cards',
                  onTap: () => context.go(AppRoutes.nfcCards),
                ),
                NavRow(
                  icon: Icons.tune_rounded,
                  title: 'Dial',
                  meta: '4 positions',
                  onTap: () => context.go(AppRoutes.dial),
                ),
                NavRow(
                  icon: Icons.settings_outlined,
                  title: 'Box settings',
                  meta: 'Volume, quiet hours, playback',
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
            if (!local) ...[
              const SizedBox(height: AppSpacing.l),
              CardList(
                children: [
                  NavRow(
                    icon: Icons.person_outline_rounded,
                    title: 'Your account',
                    meta: '${session.userName} · ${me.role.label}',
                    onTap: () => _showAccount(context, ref),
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

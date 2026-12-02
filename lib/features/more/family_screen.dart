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
import '../../data/family_store.dart';
import '../../data/stores.dart';
import '../../domain/family.dart';
import '../messages/widgets/message_tile.dart';

/// Colours of the role chips.
({Color bg, Color fg}) roleColors(MemberRole r) => switch (r) {
  MemberRole.administrator => (bg: AppColors.ink, fg: AppColors.ground),
  MemberRole.family => (bg: AppColors.neutralChip, fg: AppColors.inkSoft),
  MemberRole.caregiver => (bg: AppColors.pineSoft, fg: AppColors.pineInk),
};

/// Family members (spec §2.5 screen 01).
class FamilyScreen extends ConsumerWidget {
  const FamilyScreen({super.key});

  void _toast(BuildContext context, String text) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));

  Future<void> _manage(BuildContext context, WidgetRef ref, FamilyMember m) async {
    final profile = ref.read(currentProfileProvider);
    await showModalBottomSheet<void>(
      context: context,
      builder: (sheet) => Consumer(
        builder: (sheet, ref, _) {
          final member = ref.watch(familyProvider).where((x) => x.id == m.id).firstOrNull;
          if (member == null) return const SizedBox.shrink();
          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(AppSpacing.page, 0, AppSpacing.page, AppSpacing.xl),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(member.name, style: sheet.text.titleLarge),
                  Text([member.relation, ?member.email].join(' · '), style: sheet.text.bodySmall),
                  const SizedBox(height: AppSpacing.l),
                  Text('Role', style: sheet.text.labelMedium?.copyWith(fontSize: 14)),
                  const SizedBox(height: AppSpacing.s),
                  for (final r in MemberRole.values) ...[
                    SelectableCard(
                      selected: member.role == r,
                      title: r.label,
                      subtitle: r.description,
                      onTap: () {
                        final error = ref.read(familyProvider.notifier).setRole(member.id, r);
                        if (error != null) _toast(context, error);
                      },
                    ),
                    const SizedBox(height: AppSpacing.s),
                  ],
                  const SizedBox(height: AppSpacing.s),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(foregroundColor: AppColors.danger),
                    onPressed: () async {
                      final ok = await showDialog<bool>(
                        context: sheet,
                        builder: (d) => AlertDialog(
                          title: Text('Remove ${member.name}?'),
                          content: Text('They will no longer be able to send messages or manage ${profile.boxName}.'),
                          actions: [
                            TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
                            TextButton(
                              style: TextButton.styleFrom(foregroundColor: AppColors.danger),
                              onPressed: () => Navigator.pop(d, true),
                              child: const Text('Remove'),
                            ),
                          ],
                        ),
                      );
                      if (ok == true && sheet.mounted) {
                        Navigator.pop(sheet);
                        ref.read(familyProvider.notifier).remove(member.id);
                        if (context.mounted) _toast(context, '${member.name} was removed.');
                      }
                    },
                    icon: const Icon(Icons.person_remove_outlined),
                    label: const Text('Remove from the family'),
                  ),
                ],
              ),
            ),
          );
        },
      ),
      isScrollControlled: true,
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final now = ref.watch(clockProvider)();
    final profile = ref.watch(currentProfileProvider);
    final members = ref.watch(familyProvider);
    final invites = ref.watch(invitationsProvider);

    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(AppSpacing.page, AppSpacing.l, AppSpacing.page, AppSpacing.xxl),
          children: [
            Row(
              children: [
                BackLink(label: 'More', onPressed: () => context.go(AppRoutes.more)),
                const Spacer(),
                CircleIconButton(
                  icon: Icons.person_add_alt_1_outlined,
                  tooltip: 'Invite someone',
                  filled: true,
                  onPressed: () => context.push(AppRoutes.invite),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.s),
            Semantics(header: true, child: Text('Family members', style: context.text.headlineMedium)),
            const SizedBox(height: 4),
            Text('People who can manage ${profile.boxName}.', style: context.text.bodyMedium),
            const SizedBox(height: AppSpacing.l),
            CardList(
              children: [
                for (final m in members)
                  InkWell(
                    onTap: m.isYou ? null : () => _manage(context, ref, m),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.cardInset, vertical: AppSpacing.m),
                      child: Row(
                        children: [
                          InitialAvatar(
                            initial: m.initial,
                            color: senderColor(m.name) == AppColors.music
                                ? const Color(0xFFC9D6E3)
                                : senderColor(m.name),
                          ),
                          const SizedBox(width: AppSpacing.m),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(m.isYou ? '${m.name} (you)' : m.name, style: context.text.labelMedium),
                                const SizedBox(height: 2),
                                if (m.relation.isNotEmpty) Text(m.relation, style: context.text.bodySmall),
                                if (m.email case final email?) _Email(email, style: context.text.bodySmall),
                              ],
                            ),
                          ),
                          const SizedBox(width: AppSpacing.s),
                          Pill(
                            label: m.role.short,
                            background: roleColors(m.role).bg,
                            foreground: roleColors(m.role).fg,
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
            if (invites.isNotEmpty) ...[
              const SizedBox(height: AppSpacing.xl),
              const SectionHeader(title: 'Pending invitations'),
              const SizedBox(height: AppSpacing.xs),
              CardList(
                children: [
                  for (final i in invites)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(
                        AppSpacing.cardInset,
                        AppSpacing.s,
                        AppSpacing.xs,
                        AppSpacing.s,
                      ),
                      child: Row(
                        children: [
                          const IconTile(icon: Icons.mail_outline_rounded, size: 40, iconSize: 18, radius: 20),
                          const SizedBox(width: AppSpacing.m),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                _Email(i.email, style: context.text.labelMedium),
                                const SizedBox(height: 2),
                                Text(
                                  '${i.role.short} · sent ${Fmt.dayAndTime(i.sentAt, now)}',
                                  style: context.text.bodySmall,
                                ),
                              ],
                            ),
                          ),
                          PopupMenuButton<String>(
                            tooltip: 'Invitation options',
                            onSelected: (v) {
                              if (v == 'resend') {
                                ref.read(invitationsProvider.notifier).resend(i.email);
                                _toast(context, 'Invitation sent again to ${i.email}.');
                              } else {
                                ref.read(invitationsProvider.notifier).cancel(i.email);
                                _toast(context, 'Invitation cancelled.');
                              }
                            },
                            itemBuilder: (_) => const [
                              PopupMenuItem(value: 'resend', child: Text('Resend')),
                              PopupMenuItem(value: 'cancel', child: Text('Cancel invitation')),
                            ],
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ],
            const SizedBox(height: AppSpacing.l),
            const InfoNote(
              icon: Icons.shield_outlined,
              text: 'Only administrators can add or remove people and change the box’s settings. Tap a person to change their role.',
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: () => context.go(AppRoutes.permissions),
                child: const Text('Review permissions'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// An email address on one line: it shrinks a little to fit rather than
/// breaking in the middle of the address.
class _Email extends StatelessWidget {
  const _Email(this.email, {this.style});

  final String email;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) => FittedBox(
    fit: BoxFit.scaleDown,
    alignment: AlignmentDirectional.centerStart,
    child: Text(email, maxLines: 1, style: style),
  );
}

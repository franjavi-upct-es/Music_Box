import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/router/app_router.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_tokens.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/controls.dart';
import '../../core/widgets/surfaces.dart';
import '../../data/family_store.dart';
import '../../domain/family.dart';
import '../../core/widgets/fit_text.dart';

/// Permissions (spec §2.5 screen 03). Fixed cells show a lock; optional
/// cells are switches only administrators can change.
class PermissionsScreen extends ConsumerStatefulWidget {
  const PermissionsScreen({super.key});

  @override
  ConsumerState<PermissionsScreen> createState() => _PermissionsScreenState();
}

class _PermissionsScreenState extends ConsumerState<PermissionsScreen> {
  MemberRole _role = MemberRole.family;

  @override
  Widget build(BuildContext context) {
    ref.watch(permissionsProvider);
    final store = ref.read(permissionsProvider.notifier);
    final members = ref.watch(familyProvider).where((m) => m.role == _role).map((m) => m.name).toList();
    final who = members.isEmpty ? 'Nobody has this role yet.' : 'Applies to ${members.join(' and ')}.';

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
            Semantics(header: true, child: FitText('Permissions', style: context.text.headlineMedium)),
            const SizedBox(height: AppSpacing.l),
            SegmentedPills<MemberRole>(
              semanticLabel: 'Role',
              options: [for (final r in MemberRole.values) (r, r.short)],
              selected: _role,
              onSelected: (r) => setState(() => _role = r),
            ),
            const SizedBox(height: AppSpacing.m),
            Text(who, style: context.text.bodyMedium),
            const SizedBox(height: AppSpacing.m),
            CardList(
              children: [
                for (final a in PermissionAction.values)
                  _PermissionRow(
                    action: a,
                    rule: PermissionPolicy.ruleFor(_role, a),
                    allowed: store.isAllowed(_role, a),
                    onChanged: (v) => store.set(_role, a, v),
                  ),
              ],
            ),
            const SizedBox(height: AppSpacing.l),
            const InfoNote(
              icon: Icons.shield_outlined,
              text: 'Adding people and changing the box’s settings stay with administrators, so nobody makes critical changes by accident.',
            ),
          ],
        ),
      ),
    );
  }
}

class _PermissionRow extends StatelessWidget {
  const _PermissionRow({required this.action, required this.rule, required this.allowed, required this.onChanged});

  final PermissionAction action;
  final PermissionRule rule;
  final bool allowed;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final fixed = switch (rule) {
      Always() => ('Always', AppColors.pine),
      OwnOnly() => ('Own only', AppColors.inkSoft),
      Never() => ('Never', AppColors.danger),
      Optional() => null,
    };
    return MergeSemantics(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          AppSpacing.cardInset,
          AppSpacing.s,
          fixed == null ? AppSpacing.s : AppSpacing.cardInset,
          AppSpacing.s,
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(action.label, style: context.text.labelMedium),
                    const SizedBox(height: 2),
                    Text(action.hint, style: context.text.bodySmall),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.s),
              if (fixed != null)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.lock_outline_rounded, size: 14, color: fixed.$2),
                    const SizedBox(width: 4),
                    Text(fixed.$1, style: context.text.labelSmall?.copyWith(fontSize: 13, color: fixed.$2)),
                  ],
                )
              else
                Switch(value: allowed, onChanged: onChanged),
            ],
          ),
        ),
      ),
    );
  }
}

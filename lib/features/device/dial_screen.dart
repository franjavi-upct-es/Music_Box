import 'dart:math' as math;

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
import '../../domain/box.dart';

/// Dial configuration (spec §2.7 screen 03 + §4.3).
class DialScreen extends ConsumerStatefulWidget {
  const DialScreen({super.key});

  @override
  ConsumerState<DialScreen> createState() => _DialScreenState();
}

class _DialScreenState extends ConsumerState<DialScreen> {
  int _selected = 0;

  Future<void> _change(int index) async {
    final current = ref.read(dialProvider)[index];
    final picked = await showModalBottomSheet<DialPosition>(
      context: context,
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(AppSpacing.page, 0, AppSpacing.page, AppSpacing.s),
              child: Text('Position ${index + 1} opens…', style: sheet.text.titleMedium),
            ),
            for (final o in DialStore.options)
              ListTile(
                minTileHeight: 56,
                title: Text(o.label, style: sheet.text.labelMedium),
                subtitle: Text(o.meta, style: sheet.text.bodySmall),
                trailing: o.label == current.label ? const Icon(Icons.check_rounded, color: AppColors.pine) : null,
                onTap: () => Navigator.pop(sheet, o),
              ),
            const SizedBox(height: AppSpacing.s),
          ],
        ),
      ),
    );
    if (picked != null) ref.read(dialProvider.notifier).set(index, picked);
  }

  @override
  Widget build(BuildContext context) {
    final positions = ref.watch(dialProvider);

    Widget gesture(String g, String result) => Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.m, vertical: 10),
        decoration: BoxDecoration(color: AppColors.ground, borderRadius: BorderRadius.circular(12)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(g, style: context.text.bodySmall?.copyWith(fontSize: 12)),
            const SizedBox(height: 2),
            Text(result, style: context.text.labelMedium),
          ],
        ),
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
            Semantics(header: true, child: Text('Dial', style: context.text.headlineMedium)),
            if (ref.watch(standaloneProvider)) ...[
              const SizedBox(height: AppSpacing.m),
              const InfoNote(
                text: 'Dial assignments are saved on this phone. Applying them to the box requires cloud sync.',
              ),
            ],
            const SizedBox(height: AppSpacing.s),
            _DialPreview(positions: positions, selected: _selected),
            const SizedBox(height: AppSpacing.l),
            const SectionHeader(title: 'Positions'),
            const SizedBox(height: AppSpacing.xs),
            CardList(
              children: [
                for (final (i, p) in positions.indexed)
                  Semantics(
                    selected: i == _selected,
                    child: InkWell(
                      onTap: () => setState(() => _selected = i),
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(
                          AppSpacing.cardInset,
                          AppSpacing.xs,
                          AppSpacing.xs,
                          AppSpacing.xs,
                        ),
                        child: Row(
                          children: [
                            Container(
                              width: 32,
                              height: 32,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: i == _selected ? AppColors.accent : AppColors.neutralChip,
                                shape: BoxShape.circle,
                              ),
                              child: Text(
                                '${i + 1}',
                                style: context.text.labelMedium?.copyWith(
                                  fontSize: 14,
                                  color: i == _selected ? Colors.white : AppColors.inkSoft,
                                ),
                              ),
                            ),
                            const SizedBox(width: AppSpacing.m),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(p.label, style: context.text.labelMedium),
                                  const SizedBox(height: 2),
                                  Text(p.meta, style: context.text.bodySmall),
                                ],
                              ),
                            ),
                            TextButton(onPressed: () => _change(i), child: const Text('Change')),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: AppSpacing.l),
            const GroupLabel('How the dial works'),
            const SizedBox(height: AppSpacing.s),
            AppCard(
              padding: const EdgeInsets.all(AppSpacing.m),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      gesture('Turn right', 'Next'),
                      const SizedBox(width: AppSpacing.s),
                      gesture('Turn left', 'Previous'),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.s),
                  Row(
                    children: [
                      gesture('Short press', 'Choose'),
                      const SizedBox(width: AppSpacing.s),
                      gesture('Long press', 'Back to start'),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Text('A long press never deletes or changes anything.', style: context.text.bodySmall),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The dial drawn from above, with its indicator pointing at [selected].
class _DialPreview extends StatelessWidget {
  const _DialPreview({required this.positions, required this.selected});

  final List<DialPosition> positions;
  final int selected;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: 'Dial pointing to position ${selected + 1}, ${positions[selected].label}',
      excludeSemantics: true,
      child: SizedBox(
        height: 230,
        child: LayoutBuilder(
          builder: (context, c) {
            final center = Offset(c.maxWidth / 2, 115);
            const radius = 100.0;
            // Side labels get narrower slots on small phones so they stay on
            // screen and clear of the knob (60 + 10 glow).
            final slot = math.min(116.0, (c.maxWidth - 2 * 70) / 2);
            final sideRadius = math.min(radius * 1.2, c.maxWidth / 2 - slot / 2);
            return Stack(
              children: [
                Positioned(
                  left: center.dx - 60,
                  top: center.dy - 60,
                  child: Container(
                    width: 120,
                    height: 120,
                    decoration: const BoxDecoration(
                      color: AppColors.night,
                      shape: BoxShape.circle,
                      boxShadow: [BoxShadow(color: Color(0xFFE2D6C6), spreadRadius: 10)],
                    ),
                    child: AnimatedRotation(
                      turns: selected / 4,
                      duration: const Duration(milliseconds: 300),
                      curve: Curves.easeOutBack,
                      child: Stack(
                        children: [
                          Positioned(
                            left: 56,
                            top: 8,
                            child: Container(
                              width: 8,
                              height: 26,
                              decoration: BoxDecoration(
                                color: AppColors.accent,
                                borderRadius: BorderRadius.circular(4),
                              ),
                            ),
                          ),
                          Center(
                            child: Container(
                              width: 24,
                              height: 24,
                              decoration: const BoxDecoration(color: AppColors.nightLine, shape: BoxShape.circle),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                for (final (i, p) in positions.indexed)
                  Positioned(
                    left: center.dx + sideRadius * math.sin(i * math.pi / 2) - slot / 2,
                    top: center.dy - radius * math.cos(i * math.pi / 2) - 16,
                    width: slot,
                    child: Center(
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 200),
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                        decoration: BoxDecoration(
                          color: i == selected ? AppColors.accent : AppColors.surface,
                          borderRadius: const BorderRadius.all(AppRadius.pill),
                          border: Border.all(color: i == selected ? AppColors.accent : AppColors.border),
                        ),
                        // Large text: shrink the label to its slot rather than cut it.
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            p.shortLabel,
                            maxLines: 1,
                            style: context.text.labelSmall?.copyWith(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              color: i == selected ? Colors.white : AppColors.ink,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

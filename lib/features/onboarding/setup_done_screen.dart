import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/router/app_router.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_tokens.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/surfaces.dart';
import '../../data/stores.dart';

/// Onboarding 05 — Setup completed.
class SetupDoneScreen extends ConsumerWidget {
  const SetupDoneScreen({super.key, this.wifiName});

  final String? wifiName;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final profile = ref.watch(currentProfileProvider);
    final wifi = wifiName ?? ref.watch(currentDeviceProvider).wifiName;

    void finish(void Function() then) {
      ref.read(sessionProvider.notifier).completeOnboarding();
      then();
    }

    Widget check(String text) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.cardInset),
      child: SizedBox(
        height: 48,
        child: Row(
          children: [
            const Icon(Icons.check_circle_outline_rounded, color: AppColors.pine, size: 20),
            const SizedBox(width: AppSpacing.m),
            Expanded(
              child: Text(text, style: context.text.bodyMedium?.copyWith(color: AppColors.ink)),
            ),
          ],
        ),
      ),
    );

    Widget firstStep(IconData icon, String label, VoidCallback onTap) => AppCard(
      onTap: onTap,
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.cardInset, vertical: AppSpacing.m),
      child: Row(
        children: [
          Icon(icon, size: 22),
          const SizedBox(width: 10),
          Expanded(child: Text(label, style: context.text.labelSmall?.copyWith(fontSize: 13))),
        ],
      ),
    );

    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(AppSpacing.xxl, 56, AppSpacing.xxl, AppSpacing.l),
                children: [
                  Center(
                    child: ExcludeSemantics(
                      child: Container(
                        width: 104,
                        height: 104,
                        decoration: const BoxDecoration(
                          color: AppColors.pineSoft,
                          shape: BoxShape.circle,
                          boxShadow: [BoxShadow(color: Color(0xFFEAF1EC), spreadRadius: 12)],
                        ),
                        child: const Icon(Icons.check_rounded, color: AppColors.pineInk, size: 52),
                      ),
                    ),
                  ),
                  const SizedBox(height: 32),
                  Text(
                    'Step 4 of 4 · All set',
                    textAlign: TextAlign.center,
                    style: context.text.labelMedium?.copyWith(fontSize: 14, color: AppColors.pine),
                  ),
                  const SizedBox(height: 6),
                  Semantics(
                    header: true,
                    child: Text(
                      '${profile.boxName} is ready',
                      textAlign: TextAlign.center,
                      style: context.text.headlineLarge,
                    ),
                  ),
                  const SizedBox(height: 28),
                  CardList(
                    children: [
                      check('Your account is created'),
                      check('${profile.name}’s profile is set up'),
                      check('The box is linked to your account'),
                      check('Connected to Wi-Fi “$wifi”'),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.xxl),
                  Text('Good first steps', style: context.text.titleSmall),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: firstStep(
                          Icons.music_note_rounded,
                          'Add the first songs',
                          () => finish(() => context.go(AppRoutes.library)),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: firstStep(Icons.mic_rounded, 'Record a hello', () {
                          finish(() {
                            ref.read(messageDraftProvider.notifier).startNew();
                            context.go(AppRoutes.messages);
                            context.push(AppRoutes.record);
                          });
                        }),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(AppSpacing.xxl, AppSpacing.s, AppSpacing.xxl, AppSpacing.xl),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: () => finish(() => context.go(AppRoutes.home)),
                  child: const Text('Go to the dashboard'),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/router/app_router.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_tokens.dart';
import '../../core/theme/app_typography.dart';
import '../../data/stores.dart';
import '../../data/backend/backend.dart';
import 'onboarding_widgets.dart';

/// Onboarding 01 — Welcome.
class WelcomeScreen extends ConsumerWidget {
  const WelcomeScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Scaffold(
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) => SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(AppSpacing.xxl, 40, AppSpacing.xxl, 36),
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: constraints.maxHeight - 76),
              child: IntrinsicHeight(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 32,
                          height: 32,
                          decoration: BoxDecoration(color: AppColors.accent, borderRadius: BorderRadius.circular(10)),
                          child: const Icon(Icons.music_note_rounded, size: 18, color: Colors.white),
                        ),
                        const SizedBox(width: AppSpacing.s),
                        Text('Music Box', style: context.text.titleLarge),
                      ],
                    ),
                    const Expanded(
                      child: Center(
                        child: Padding(padding: EdgeInsets.symmetric(vertical: 24), child: MusicBoxIllustration()),
                      ),
                    ),
                    Semantics(
                      header: true,
                      child: Text(
                        'Music, memories and familiar voices, close at hand.',
                        style: context.text.headlineLarge?.copyWith(fontSize: 32, height: 1.12),
                      ),
                    ),
                    const SizedBox(height: AppSpacing.m),
                    Text(
                      'Set up a simple music box for someone you love. You manage everything from here; they just place a card and listen.',
                      style: context.text.bodyLarge?.copyWith(color: AppColors.inkSoft),
                    ),
                    const SizedBox(height: 28),
                    FilledButton(
                      onPressed: () => context.push(AppRoutes.onboardingAccount),
                      child: const Text('Get started'),
                    ),
                    const SizedBox(height: AppSpacing.m),
                    OutlinedButton(
                      onPressed: () {
                        if (ref.read(backendProvider).isRemote) {
                          context.go(AppRoutes.signIn);
                          return;
                        }
                        ref.read(sessionProvider.notifier).signIn(); // Sample-data tests.
                        context.go(AppRoutes.home);
                      },
                      child: const Text('I already have an account'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/router/app_router.dart';
import '../../core/theme/app_tokens.dart';
import '../../core/widgets/controls.dart';
import '../../core/widgets/surfaces.dart';
import '../../data/family_store.dart';
import '../../domain/family.dart';
import '../recording/recorder_controller.dart';
import '../recording/recorder_view.dart';

/// Library → "Record a memory": a story, a song or a voice the family wants
/// to keep. Recorded on the phone, then named and saved to Memories on the
/// next screen, so the box can play it without Internet.
class RecordMemoryScreen extends ConsumerWidget {
  const RecordMemoryScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final member = ref.watch(currentMemberProvider);
    ref.watch(permissionsProvider);
    final allowed = ref.read(permissionsProvider.notifier).isAllowed(member.role, PermissionAction.manageMusic);
    if (!allowed) return const _NotAllowed();

    return RecorderView(
      title: 'New memory',
      subtitle: 'Saved to Memories',
      tip: 'Start with who’s speaking and when it happened: “It’s Grandad Luis. This is the summer we met, in 1962…”',
      limit: RecorderController.memoryLimit,
      onFinish: (r) => context.pushReplacement(AppRoutes.saveMemory, extra: r),
    );
  }
}

class _NotAllowed extends StatelessWidget {
  const _NotAllowed();

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(AppSpacing.page, AppSpacing.xl, AppSpacing.page, AppSpacing.xl),
        child: Column(
          children: [
            ScreenTopBar(
              title: 'New memory',
              backIcon: Icons.close_rounded,
              backTooltip: 'Close',
              onBack: () => context.pop(),
            ),
            const SizedBox(height: AppSpacing.xl),
            const Callout(
              icon: Icons.lock_outline_rounded,
              child: Text('Your role can’t add to the library. Ask an administrator to turn on “Manage music”.'),
            ),
          ],
        ),
      ),
    ),
  );
}

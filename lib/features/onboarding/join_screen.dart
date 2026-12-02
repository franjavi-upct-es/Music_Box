import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/router/app_router.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_tokens.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/surfaces.dart';
import '../../data/backend/backend.dart';
import '../../data/remote_sync.dart';
import '../../data/stores.dart';
import 'onboarding_widgets.dart';

/// An invitation token waiting for the person to sign in or create an account.
class PendingInvite extends Notifier<String?> {
  @override
  String? build() => null;
  void set(String? token) => state = token;
}

final pendingInviteProvider = NotifierProvider<PendingInvite, String?>(PendingInvite.new);

/// After signing in or up: accept a pending invitation (if any), then load
/// the family. [RemoteSync]'s state tells whether a family was found.
Future<void> afterAuthentication(WidgetRef ref, {required String displayName}) async {
  final token = ref.read(pendingInviteProvider);
  if (token != null) {
    await ref.read(backendProvider).acceptInvitation(token: token, displayName: displayName);
    ref.read(pendingInviteProvider.notifier).set(null);
  }
  await ref.read(remoteSyncProvider.notifier).load();
}

/// Opened from the invitation email: musicbox://app/join?token=…
class JoinScreen extends ConsumerStatefulWidget {
  const JoinScreen({super.key, required this.token});

  final String token;

  @override
  ConsumerState<JoinScreen> createState() => _JoinScreenState();
}

class _JoinScreenState extends ConsumerState<JoinScreen> {
  final _name = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => ref.read(pendingInviteProvider.notifier).set(widget.token));
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _accept() async {
    if (_name.text.trim().isEmpty) return setState(() => _error = 'Tell the family your name.');
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await afterAuthentication(ref, displayName: _name.text.trim());
      if (!mounted) return;
      ref.read(sessionProvider.notifier).signIn();
      context.go(AppRoutes.home);
    } on Object catch (e) {
      setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final signedIn = ref.watch(backendProvider).hasSession;
    return Scaffold(
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(AppSpacing.xxl, 56, AppSpacing.xxl, AppSpacing.xxl),
          children: [
            const Center(child: MusicBoxIllustration(size: 180)),
            const SizedBox(height: AppSpacing.xxl),
            Semantics(
              header: true,
              child: Text('You’re invited to a family Music Box', style: context.text.headlineLarge),
            ),
            const SizedBox(height: AppSpacing.m),
            Text(
              'Join to send voice messages and music to the box.',
              style: context.text.bodyLarge?.copyWith(color: AppColors.inkSoft),
            ),
            const SizedBox(height: AppSpacing.xxl),
            if (!signedIn) ...[
              const Callout(
                icon: Icons.mail_outline_rounded,
                child: Text('Use the same email address the invitation was sent to.'),
              ),
              const SizedBox(height: AppSpacing.l),
              FilledButton(
                onPressed: () => context.go(AppRoutes.onboardingAccount),
                child: const Text('Create an account'),
              ),
              const SizedBox(height: AppSpacing.m),
              OutlinedButton(
                onPressed: () => context.go(AppRoutes.signIn),
                child: const Text('I already have an account'),
              ),
            ] else ...[
              const FieldLabel('Your name'),
              TextField(
                controller: _name,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(hintText: 'How the family knows you'),
              ),
              if (_error != null) ...[
                const SizedBox(height: AppSpacing.m),
                Text(_error!, style: context.text.bodySmall?.copyWith(color: AppColors.danger)),
              ],
              const SizedBox(height: AppSpacing.xl),
              FilledButton(
                onPressed: _busy ? null : _accept,
                child: _busy
                    ? const SizedBox.square(dimension: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
                    : const Text('Join the family'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

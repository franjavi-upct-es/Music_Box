import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/router/app_router.dart';
import '../../core/theme/app_tokens.dart';
import '../../core/theme/app_typography.dart';
import '../../data/backend/backend.dart';
import '../../data/remote_sync.dart';
import '../../data/stores.dart';
import 'join_screen.dart';
import 'onboarding_widgets.dart';

/// After any sign-in (the email form, or a link back into the app): accept a
/// pending invitation, load the family, then open Home (existing family) or
/// the profile step (account without a family yet).
Future<void> finishSignIn(BuildContext context, WidgetRef ref) async {
  final backend = ref.read(backendProvider);
  final email = backend.currentUserEmail ?? '';
  final name = backend.currentUserName ?? (email.contains('@') ? email.split('@').first : 'Me');
  if (backend.isRemote) await afterAuthentication(ref, displayName: name);
  if (!context.mounted) return;
  final session = ref.read(sessionProvider.notifier)..createAccount(name: name, email: email);
  if (backend.isRemote && ref.read(remoteSyncProvider)) {
    session.signIn();
    context.go(AppRoutes.home);
  } else {
    context.go(AppRoutes.onboardingProfile);
  }
}

/// Where Supabase links back into the app: musicbox://app/login-callback (or
/// /login-callback on the web), e.g. from an email confirmation link when
/// confirmations are turned on.
class AuthCallbackScreen extends ConsumerStatefulWidget {
  const AuthCallbackScreen({super.key, this.error});

  /// `error_description` from Supabase, e.g. an expired link.
  final String? error;

  @override
  ConsumerState<AuthCallbackScreen> createState() => _AuthCallbackScreenState();
}

class _AuthCallbackScreenState extends ConsumerState<AuthCallbackScreen> {
  String? _error;

  @override
  void initState() {
    super.initState();
    _error = widget.error;
    if (_error == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _complete());
    }
  }

  Future<void> _complete() async {
    try {
      // supabase_flutter exchanges the code in the link for a session.
      final ok = await ref.read(backendProvider).waitForSession();
      if (!mounted) return;
      if (!ok) {
        // E.g. an email confirmation link opened on another phone: the email
        // is confirmed, but this app has no session to finish.
        return setState(
          () => _error =
              'We couldn’t sign you in automatically. If you just confirmed your email, it’s confirmed: '
              'sign in with your email and password.',
        );
      }
      await finishSignIn(context, ref);
    } on Object catch (e) {
      if (mounted) setState(() => _error = e.toString());
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.xxl),
            child: _error == null
                ? Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const SizedBox.square(dimension: 40, child: CircularProgressIndicator()),
                      const SizedBox(height: AppSpacing.xl),
                      Text('Signing you in…', style: context.text.titleLarge),
                    ],
                  )
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Center(child: MusicBoxIllustration(size: 140)),
                      const SizedBox(height: AppSpacing.xl),
                      Text(_error!, textAlign: TextAlign.center, style: context.text.titleMedium),
                      const SizedBox(height: AppSpacing.xl),
                      FilledButton(onPressed: () => context.go(AppRoutes.signIn), child: const Text('Sign in')),
                      const SizedBox(height: AppSpacing.s),
                      TextButton(onPressed: () => context.go(AppRoutes.welcome), child: const Text('Back')),
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}

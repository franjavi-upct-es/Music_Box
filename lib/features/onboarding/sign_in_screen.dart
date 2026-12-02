import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/router/app_router.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_tokens.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/controls.dart';
import '../../data/backend/backend.dart';
import '../../data/remote_sync.dart';
import '../../data/stores.dart';
import 'join_screen.dart';
import 'onboarding_widgets.dart';

/// Sign in with an existing account (backend mode).
class SignInScreen extends ConsumerStatefulWidget {
  const SignInScreen({super.key});

  @override
  ConsumerState<SignInScreen> createState() => _SignInScreenState();
}

class _SignInScreenState extends ConsumerState<SignInScreen> {
  final _form = GlobalKey<FormState>();
  final _email = TextEditingController();
  final _password = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_form.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref.read(backendProvider).signIn(email: _email.text.trim(), password: _password.text);
      await afterAuthentication(ref, displayName: _email.text.trim().split('@').first);
      if (!mounted) return;
      final hasFamily = ref.read(remoteSyncProvider);
      if (hasFamily) {
        ref.read(sessionProvider.notifier).signIn();
        context.go(AppRoutes.home);
      } else {
        // Account without a family yet: continue the setup.
        context.go(AppRoutes.onboardingProfile);
      }
    } on Object catch (e) {
      setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Form(
          key: _form,
          child: ListView(
            padding: const EdgeInsets.all(AppSpacing.page),
            children: [
              ScreenTopBar(title: 'Sign in', onBack: () => context.go(AppRoutes.welcome)),
              const SizedBox(height: AppSpacing.xxl),
              const SizedBox(height: AppSpacing.l),
              const FieldLabel('Email'),
              TextFormField(
                controller: _email,
                keyboardType: TextInputType.emailAddress,
                autofillHints: const [AutofillHints.email],
                decoration: const InputDecoration(hintText: 'you@example.com'),
                validator: (v) => (v ?? '').contains('@') ? null : 'Enter your email.',
              ),
              const SizedBox(height: AppSpacing.l),
              const FieldLabel('Password'),
              TextFormField(
                controller: _password,
                obscureText: true,
                autofillHints: const [AutofillHints.password],
                onFieldSubmitted: (_) => _submit(),
                validator: (v) => (v ?? '').isEmpty ? 'Enter your password.' : null,
              ),
              if (_error != null) ...[
                const SizedBox(height: AppSpacing.m),
                Text(_error!, style: context.text.bodySmall?.copyWith(color: AppColors.danger)),
              ],
              const SizedBox(height: AppSpacing.xxl),
              FilledButton(
                onPressed: _busy ? null : _submit,
                child: _busy
                    ? const SizedBox.square(dimension: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
                    : const Text('Sign in'),
              ),
              const SizedBox(height: AppSpacing.s),
              TextButton(
                onPressed: () => context.go(AppRoutes.onboardingAccount),
                child: const Text('Create an account instead'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

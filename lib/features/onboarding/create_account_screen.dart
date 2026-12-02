import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/router/app_router.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_tokens.dart';
import '../../core/theme/app_typography.dart';
import '../../data/stores.dart';
import 'join_screen.dart';
import '../../data/remote_sync.dart';
import '../../data/backend/backend.dart';
import 'onboarding_widgets.dart';

/// Onboarding 02 — Create account (the family member's account).
class CreateAccountScreen extends ConsumerStatefulWidget {
  const CreateAccountScreen({super.key});

  @override
  ConsumerState<CreateAccountScreen> createState() => _CreateAccountScreenState();
}

class _CreateAccountScreenState extends ConsumerState<CreateAccountScreen> {
  final _form = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  bool _showPassword = false;
  bool _accepted = false;
  bool _submitted = false;

  static final _emailPattern = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');

  @override
  void dispose() {
    for (final c in [_name, _email, _password, _confirm]) {
      c.dispose();
    }
    super.dispose();
  }

  bool _busy = false;
  String? _error;

  Future<void> _submit() async {
    setState(() {
      _submitted = true;
      _error = null;
    });
    final valid = _form.currentState!.validate();
    if (!valid || !_accepted) return;
    final backend = ref.read(backendProvider);
    if (backend.isRemote) {
      setState(() => _busy = true);
      try {
        await backend.signUp(email: _email.text.trim(), password: _password.text, name: _name.text.trim());
        if (!mounted) return;
        if (!backend.hasSession) {
          // Email confirmation is on: they confirm, then sign in.
          await showDialog<void>(
            context: context,
            builder: (d) => AlertDialog(
              title: const Text('Check your email'),
              content: Text(
                'We sent a link to ${_email.text.trim()}. Open it on this phone: it confirms your account '
                'and brings you back to Music Box. Opened somewhere else, it still confirms it; then sign in here.',
              ),
              actions: [TextButton(onPressed: () => Navigator.pop(d), child: const Text('OK'))],
            ),
          );
          if (mounted) context.go(AppRoutes.signIn);
          return;
        }
        await afterAuthentication(ref, displayName: _name.text.trim());
      } on Object catch (e) {
        if (mounted) setState(() => _error = e.toString());
        return;
      } finally {
        if (mounted) setState(() => _busy = false);
      }
    }
    if (!mounted) return;
    ref.read(sessionProvider.notifier).createAccount(name: _name.text, email: _email.text);
    if (backend.isRemote && ref.read(remoteSyncProvider)) {
      // Joined an existing family through an invitation: no setup needed.
      ref.read(sessionProvider.notifier).signIn();
      return context.go(AppRoutes.home);
    }
    context.push(AppRoutes.onboardingProfile);
  }

  @override
  Widget build(BuildContext context) {
    final eye = IconButton(
      tooltip: _showPassword ? 'Hide password' : 'Show password',
      onPressed: () => setState(() => _showPassword = !_showPassword),
      icon: Icon(_showPassword ? Icons.visibility_off_outlined : Icons.visibility_outlined, color: AppColors.muted),
    );

    return Form(
      key: _form,
      child: OnboardingScaffold(
        title: 'Create account',
        step: 1,
        bottom: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(bottom: AppSpacing.s),
                child: Text(
                  _error!,
                  textAlign: TextAlign.center,
                  style: context.text.bodySmall?.copyWith(color: AppColors.danger),
                ),
              ),
            FilledButton(
              onPressed: _busy ? null : _submit,
              child: _busy
                  ? const SizedBox.square(dimension: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
                  : const Text('Create account'),
            ),
            const SizedBox(height: AppSpacing.xs),
            Wrap(
              alignment: WrapAlignment.center,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text('Already have an account?', style: context.text.bodyMedium?.copyWith(fontSize: 14)),
                TextButton(
                  onPressed: () {
                    if (ref.read(backendProvider).isRemote) {
                      context.go(AppRoutes.signIn);
                      return;
                    }
                    ref.read(sessionProvider.notifier).signIn(); // Sample-data tests.
                    context.go(AppRoutes.home);
                  },
                  child: const Text('Sign in'),
                ),
              ],
            ),
          ],
        ),
        children: [
          Text(
            "This account is yours, the family member's. You can invite others later.",
            style: context.text.bodyMedium,
          ),
          const SizedBox(height: 18),
          const SizedBox(height: AppSpacing.l),
          const FieldLabel('Full name'),
          TextFormField(
            controller: _name,
            textCapitalization: TextCapitalization.words,
            autofillHints: const [AutofillHints.name],
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(hintText: 'Your name'),
            validator: (v) => (v ?? '').trim().isEmpty ? 'Enter your name.' : null,
          ),
          const SizedBox(height: AppSpacing.l),
          const FieldLabel('Email'),
          TextFormField(
            controller: _email,
            keyboardType: TextInputType.emailAddress,
            autofillHints: const [AutofillHints.email],
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(hintText: 'you@example.com'),
            validator: (v) => _emailPattern.hasMatch((v ?? '').trim()) ? null : 'Enter a valid email address.',
          ),
          const SizedBox(height: AppSpacing.l),
          const FieldLabel('Password'),
          TextFormField(
            controller: _password,
            obscureText: !_showPassword,
            autofillHints: const [AutofillHints.newPassword],
            textInputAction: TextInputAction.next,
            decoration: InputDecoration(hintText: 'At least 8 characters', suffixIcon: eye),
            validator: (v) => (v ?? '').length < 8 ? 'Use at least 8 characters.' : null,
          ),
          const SizedBox(height: AppSpacing.l),
          const FieldLabel('Confirm password'),
          TextFormField(
            controller: _confirm,
            obscureText: !_showPassword,
            textInputAction: TextInputAction.done,
            onFieldSubmitted: (_) => _submit(),
            decoration: const InputDecoration(hintText: 'Type it again'),
            validator: (v) => v != _password.text ? 'The passwords don’t match.' : null,
          ),
          const SizedBox(height: AppSpacing.l),
          MergeSemantics(
            child: InkWell(
              onTap: () => setState(() => _accepted = !_accepted),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Checkbox(value: _accepted, onChanged: (v) => setState(() => _accepted = v ?? false)),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Text(
                        'I accept the Terms of use and the Privacy policy.',
                        style: context.text.bodyMedium?.copyWith(fontSize: 14),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (_submitted && !_accepted)
            Padding(
              padding: const EdgeInsets.only(left: 48),
              child: Text(
                'Please accept to continue.',
                style: context.text.bodySmall?.copyWith(color: AppColors.danger),
              ),
            ),
        ],
      ),
    );
  }
}

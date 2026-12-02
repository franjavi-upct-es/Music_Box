import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_tokens.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/controls.dart';
import '../../core/widgets/surfaces.dart';
import '../../data/family_store.dart';
import '../../data/stores.dart';
import '../../domain/family.dart';
import '../onboarding/onboarding_widgets.dart';

/// Invite member (spec §2.5 screen 02): email, role, which boxes.
class InviteScreen extends ConsumerStatefulWidget {
  const InviteScreen({super.key});

  @override
  ConsumerState<InviteScreen> createState() => _InviteScreenState();
}

class _InviteScreenState extends ConsumerState<InviteScreen> {
  final _form = GlobalKey<FormState>();
  final _email = TextEditingController();
  MemberRole _role = MemberRole.family;
  late final Set<String> _boxes = {ref.read(currentDeviceProvider).id};
  bool _submitted = false;
  String? _serverError;

  static final _emailPattern = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');

  @override
  void dispose() {
    _email.dispose();
    super.dispose();
  }

  String get _summary => switch (_role) {
    MemberRole.family => 'They can record messages and manage music. They can only delete their own messages.',
    MemberRole.caregiver => 'Starts with messages, music and routines. Adjust it any time in Permissions.',
    MemberRole.administrator => 'Administrators can invite people and change every setting. Choose carefully.',
  };

  void _send() {
    setState(() {
      _submitted = true;
      _serverError = null;
    });
    if (!_form.currentState!.validate() || _boxes.isEmpty) return;
    // Phase 4: Supabase edge function that emails a magic link.
    final error = ref.read(invitationsProvider.notifier).invite(email: _email.text, role: _role, deviceIds: _boxes);
    if (error != null) return setState(() => _serverError = error);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text('Invitation sent to ${_email.text.trim()}.')));
    context.pop();
  }

  @override
  Widget build(BuildContext context) {
    final profiles = ref.watch(profilesProvider);
    return Scaffold(
      body: SafeArea(
        child: Form(
          key: _form,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(AppSpacing.page, AppSpacing.xl, AppSpacing.page, 0),
                child: const ScreenTopBar(
                  title: 'Invite someone',
                  backIcon: Icons.close_rounded,
                  backTooltip: 'Cancel',
                ),
              ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(AppSpacing.page, 18, AppSpacing.page, AppSpacing.xl),
                  children: [
                    const FieldLabel('Email'),
                    TextFormField(
                      controller: _email,
                      keyboardType: TextInputType.emailAddress,
                      decoration: InputDecoration(hintText: 'name@example.com', errorText: _serverError),
                      validator: (v) =>
                          _emailPattern.hasMatch((v ?? '').trim()) ? null : 'Enter a valid email address.',
                    ),
                    const SizedBox(height: 18),
                    const FieldLabel('Role'),
                    for (final r in MemberRole.values) ...[
                      SelectableCard(
                        selected: _role == r,
                        onTap: () => setState(() => _role = r),
                        title: r.label,
                        subtitle: r.description,
                      ),
                      const SizedBox(height: AppSpacing.s),
                    ],
                    const SizedBox(height: 10),
                    const FieldLabel('Can manage'),
                    AppCard(
                      child: Column(
                        children: [
                          for (final (i, p) in profiles.indexed) ...[
                            if (i > 0) const Divider(indent: AppSpacing.cardInset, endIndent: AppSpacing.cardInset),
                            CheckboxListTile(
                              value: _boxes.contains(p.deviceId),
                              onChanged: (v) =>
                                  setState(() => v == true ? _boxes.add(p.deviceId) : _boxes.remove(p.deviceId)),
                              controlAffinity: ListTileControlAffinity.leading,
                              title: Text(p.boxName, style: context.text.labelMedium),
                            ),
                          ],
                        ],
                      ),
                    ),
                    if (_submitted && _boxes.isEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(
                          'Choose at least one box.',
                          style: context.text.bodySmall?.copyWith(color: AppColors.danger),
                        ),
                      ),
                    const SizedBox(height: AppSpacing.l),
                    InfoNote(text: _summary),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(AppSpacing.page, AppSpacing.s, AppSpacing.page, AppSpacing.xl),
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: _send,
                    icon: const Icon(Icons.send_rounded),
                    label: const Text('Send invitation'),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

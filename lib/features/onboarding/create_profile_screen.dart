import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/router/app_router.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_tokens.dart';
import '../../core/theme/app_typography.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/surfaces.dart';
import '../../data/stores.dart';
import '../../data/remote_sync.dart';
import '../../data/backend/backend.dart';
import 'onboarding_widgets.dart';

/// Onboarding 03 — Create elderly profile.
class CreateProfileScreen extends ConsumerStatefulWidget {
  const CreateProfileScreen({super.key});

  static const languages = ['Español', 'English', 'Català', 'Galego', 'Euskara', 'Português'];
  static const genres = [
    'Boleros',
    'Copla',
    '60s pop',
    'Rock & roll',
    'Flamenco',
    'Zarzuela',
    'Classical',
    'Radio shows',
    'Folk songs',
    'Nature sounds',
  ];

  @override
  ConsumerState<CreateProfileScreen> createState() => _CreateProfileScreenState();
}

class _CreateProfileScreenState extends ConsumerState<CreateProfileScreen> {
  final _form = GlobalKey<FormState>();
  final _name = TextEditingController();
  String _language = CreateProfileScreen.languages.first;
  DateTime? _birthDate;
  final Set<String> _picked = {'Boleros', '60s pop', 'Radio shows'};

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _pickBirthDate() async {
    final now = ref.read(clockProvider)();
    final d = await showDatePicker(
      context: context,
      initialDate: _birthDate ?? DateTime(now.year - 80),
      firstDate: DateTime(1915),
      lastDate: now,
      initialEntryMode: DatePickerEntryMode.input,
    );
    if (d != null) setState(() => _birthDate = d);
  }

  bool _busy = false;

  Future<void> _continue() async {
    if (!_form.currentState!.validate()) return;
    final genres = CreateProfileScreen.genres.where(_picked.contains).toList();
    final backend = ref.read(backendProvider);
    if (backend.isRemote) {
      setState(() => _busy = true);
      try {
        // Creates the family (you as administrator) and the profile on the server.
        await backend.createFamily(
          displayName: ref.read(sessionProvider).userName,
          profileName: _name.text.trim(),
          language: _language,
          genres: genres,
          birthDate: _birthDate,
        );
        await ref.read(remoteSyncProvider.notifier).load();
      } on Object catch (e) {
        ref.read(syncIssuesProvider.notifier).report(e);
        return;
      } finally {
        if (mounted) setState(() => _busy = false);
      }
    } else {
      ref
          .read(profilesProvider.notifier)
          .updatePrimary(name: _name.text, language: _language, genres: genres, birthDate: _birthDate);
    }
    if (mounted) context.push(AppRoutes.onboardingConnect);
  }

  @override
  Widget build(BuildContext context) {
    return Form(
      key: _form,
      child: OnboardingScaffold(
        title: 'Who is it for?',
        step: 2,
        bottom: FilledButton(
          onPressed: _busy ? null : _continue,
          child: _busy
              ? const SizedBox.square(dimension: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
              : const Text('Continue'),
        ),
        children: [
          Text('Tell us about the person who will listen to the music box.', style: context.text.bodyMedium),
          const SizedBox(height: 18),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Tooltip(
                message: 'Add a photo',
                child: Material(
                  color: AppColors.surfaceWarm,
                  shape: const CircleBorder(side: BorderSide(color: AppColors.dashed, width: 1.5)),
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    // Phase 4: image_picker + upload to Supabase Storage.
                    onTap: () => ScaffoldMessenger.of(context)
                      ..hideCurrentSnackBar()
                      ..showSnackBar(
                        const SnackBar(content: Text('Adding a photo arrives with the backend integration.')),
                      ),
                    child: SizedBox.square(
                      dimension: 84,
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const Icon(Icons.photo_camera_outlined, color: Color(0xFF5E5148)),
                          Text('Photo', style: context.text.labelSmall?.copyWith(color: const Color(0xFF5E5148))),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.l),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const FieldLabel('Name'),
                    TextFormField(
                      controller: _name,
                      textCapitalization: TextCapitalization.words,
                      decoration: const InputDecoration(hintText: 'e.g. Maria'),
                      validator: (v) => (v ?? '').trim().isEmpty ? 'Enter their name.' : null,
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.l),
          const FieldLabel('Language'),
          DropdownButtonFormField<String>(
            initialValue: _language,
            items: [for (final l in CreateProfileScreen.languages) DropdownMenuItem(value: l, child: Text(l))],
            onChanged: (v) => setState(() => _language = v ?? _language),
          ),
          const SizedBox(height: AppSpacing.l),
          const FieldLabel('Birth date', optional: true),
          AppCard(
            onTap: _pickBirthDate,
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.cardInset, vertical: 13),
            child: Semantics(
              button: true,
              label: 'Birth date, ${_birthDate == null ? 'not set' : Fmt.shortDate(_birthDate!)}',
              excludeSemantics: true,
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      _birthDate == null ? 'Add a date' : '${_birthDate!.day}/${_birthDate!.month}/${_birthDate!.year}',
                      style: context.text.bodyLarge?.copyWith(
                        color: _birthDate == null ? AppColors.muted : AppColors.ink,
                      ),
                    ),
                  ),
                  const Icon(Icons.calendar_today_outlined, size: 20, color: AppColors.muted),
                ],
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.xl),
          Semantics(
            header: true,
            child: Text('Music they love', style: context.text.labelMedium?.copyWith(fontSize: 14)),
          ),
          const SizedBox(height: 2),
          Text('Pick a few. You can change them any time.', style: context.text.bodySmall),
          const SizedBox(height: AppSpacing.m),
          Wrap(
            spacing: AppSpacing.s,
            runSpacing: AppSpacing.s,
            children: [
              for (final g in CreateProfileScreen.genres)
                _GenreChip(
                  label: g,
                  selected: _picked.contains(g),
                  onTap: () => setState(() => _picked.contains(g) ? _picked.remove(g) : _picked.add(g)),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _GenreChip extends StatelessWidget {
  const _GenreChip({required this.label, required this.selected, required this.onTap});

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final fg = selected ? AppColors.ground : AppColors.ink;
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: selected ? AppColors.ink : AppColors.surface,
        shape: StadiumBorder(side: BorderSide(color: selected ? AppColors.ink : AppColors.inputBorder)),
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: onTap,
          child: Container(
            height: AppSizes.minTouch,
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.cardInset),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (selected) ...[Icon(Icons.check_rounded, size: 16, color: fg), const SizedBox(width: 6)],
                Text(label, style: context.text.labelMedium?.copyWith(fontSize: 14, color: fg)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

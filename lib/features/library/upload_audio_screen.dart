import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/router/app_router.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_tokens.dart';
import '../../core/theme/app_typography.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/controls.dart';
import '../../core/widgets/surfaces.dart';
import '../../data/backend/backend.dart';
import '../../data/audio/audio_file_picker.dart';
import '../../data/audio/picked_audio.dart';
import '../../data/family_store.dart';
import '../../data/stores.dart';
import '../../domain/family.dart';
import '../../domain/library.dart';
import '../onboarding/onboarding_widgets.dart';
import 'library_widgets.dart';

/// Library → "Upload an audio file": the family's own recordings and music
/// files go to the library and, from there, to the box (offline playback).
class UploadAudioScreen extends ConsumerStatefulWidget {
  const UploadAudioScreen({super.key, this.category});

  /// Preselected category (e.g. "Add a radio recording").
  final LibraryCategory? category;

  @override
  ConsumerState<UploadAudioScreen> createState() => _UploadAudioScreenState();
}

class _UploadAudioScreenState extends ConsumerState<UploadAudioScreen> {
  final _form = GlobalKey<FormState>();
  final _title = TextEditingController();
  final _artist = TextEditingController();
  final _year = TextEditingController();
  final _description = TextEditingController();

  PickedAudio? _file;
  Duration? _duration;
  late LibraryCategory _category = widget.category ?? LibraryCategory.music;
  bool _sendToBox = true;
  bool _checking = false;
  bool _uploading = false;
  String? _error;

  @override
  void dispose() {
    for (final c in [_title, _artist, _year, _description]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _choose() async {
    setState(() => _error = null);
    final PickedAudio? file;
    try {
      file = await ref.read(audioFilePickerProvider).pick();
    } on Object {
      return setState(() => _error = 'The file couldn’t be opened. Try another one.');
    }
    if (file == null || !mounted) return;
    final problem = file.problem;
    if (problem != null) return setState(() => _error = problem);
    setState(() => _checking = true);
    final duration = await ref.read(audioProbeProvider).duration(file);
    if (!mounted) return;
    setState(() => _checking = false);
    if (duration == null) {
      return setState(() => _error = 'This file couldn’t be played. Try an MP3 or M4A file.');
    }
    if (duration > maxUploadDuration) {
      return setState(() => _error = 'This recording is longer than 2 hours. Split it into shorter parts.');
    }
    final tags = file.guessTags();
    setState(() {
      _file = file;
      _duration = duration;
      if (_title.text.isEmpty) _title.text = tags.title;
      if (_artist.text.isEmpty) _artist.text = tags.artist;
      if (_year.text.isEmpty && tags.year != null) _year.text = '${tags.year}';
    });
  }

  Future<void> _upload() async {
    final file = _file;
    if (file == null || !_form.currentState!.validate()) return;
    setState(() {
      _uploading = true;
      _error = null;
    });
    try {
      final item = await ref
          .read(libraryProvider.notifier)
          .upload(
            file: file,
            duration: _duration!,
            title: _title.text,
            artist: _artist.text,
            year: int.tryParse(_year.text.trim()),
            category: _category,
            description: _description.text,
            sendToBox: _sendToBox && !ref.read(standaloneProvider),
          );
      if (!mounted) return;
      final where = libraryAddedNote(
        local: ref.read(standaloneProvider),
        sentToBox: _sendToBox,
        boxOnline: ref.read(currentDeviceProvider).isOnline,
      );
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('“${item.title}” was added to ${item.category.label}. $where')));
      context.go(AppRoutes.category(item.category));
    } on Object catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final member = ref.watch(currentMemberProvider);
    final allowed = ref.watch(permissionsProvider.notifier).isAllowed(member.role, PermissionAction.manageMusic);
    final local = ref.watch(standaloneProvider);
    final device = ref.watch(currentDeviceProvider);
    final file = _file;

    return Scaffold(
      body: SafeArea(
        child: Form(
          key: _form,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(AppSpacing.page, AppSpacing.xl, AppSpacing.page, 0),
                child: ScreenTopBar(
                  title: 'Upload an audio file',
                  backIcon: Icons.close_rounded,
                  backTooltip: 'Cancel',
                  onBack: _uploading ? null : () => context.pop(),
                ),
              ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(AppSpacing.page, 18, AppSpacing.page, AppSpacing.xl),
                  children: [
                    if (!allowed) ...[
                      const Callout(
                        icon: Icons.lock_outline_rounded,
                        child: Text('Your role can’t add music. Ask an administrator to turn on “Manage music”.'),
                      ),
                      const SizedBox(height: AppSpacing.l),
                    ],
                    if (file == null)
                      _ChooseFileCard(checking: _checking, onTap: allowed && !_checking ? _choose : null)
                    else
                      _ChosenFile(file: file, duration: _duration!, onChange: _uploading ? null : _choose),
                    if (_error != null) ...[
                      const SizedBox(height: AppSpacing.m),
                      Text(_error!, style: context.text.bodySmall?.copyWith(color: AppColors.danger)),
                    ],
                    const SizedBox(height: AppSpacing.l),
                    if (file == null) ...[
                      const InfoNote(
                        icon: Icons.verified_user_outlined,
                        text: 'Upload recordings you own or may share: family recordings, voice notes, or music you bought as a file.',
                      ),
                      const SizedBox(height: AppSpacing.m),
                      const InfoNote(
                        icon: Icons.cloud_off_outlined,
                        text: 'Songs inside streaming apps (Spotify, Apple Music…) can’t be copied to the box. If you have the song as a file, upload it here.',
                      ),
                    ] else ...[
                      const FieldLabel('Title'),
                      TextFormField(
                        controller: _title,
                        textCapitalization: TextCapitalization.sentences,
                        textInputAction: TextInputAction.next,
                        decoration: const InputDecoration(hintText: 'What Maria will hear it called'),
                        validator: (v) => (v ?? '').trim().isEmpty ? 'Give it a title.' : null,
                      ),
                      const SizedBox(height: AppSpacing.l),
                      const FieldLabel('Artist or voice', optional: true),
                      TextFormField(
                        controller: _artist,
                        textCapitalization: TextCapitalization.words,
                        textInputAction: TextInputAction.next,
                        decoration: const InputDecoration(hintText: 'e.g. Los Panchos, or Grandad Luis'),
                      ),
                      const SizedBox(height: AppSpacing.l),
                      const FieldLabel('Year', optional: true),
                      TextFormField(
                        controller: _year,
                        keyboardType: TextInputType.number,
                        inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(4)],
                        decoration: const InputDecoration(hintText: 'e.g. 1962'),
                        validator: validateOptionalYear,
                      ),
                      const SizedBox(height: AppSpacing.l),
                      const FieldLabel('Category'),
                      FilterPills<LibraryCategory>(
                        semanticLabel: 'Category',
                        options: [for (final c in LibraryCategory.values) (c, c.label)],
                        selected: _category,
                        onSelected: (c) => setState(() => _category = c),
                      ),
                      const SizedBox(height: AppSpacing.l),
                      const FieldLabel('Description', optional: true),
                      TextFormField(
                        controller: _description,
                        maxLines: 3,
                        textCapitalization: TextCapitalization.sentences,
                        decoration: const InputDecoration(hintText: 'A memory or a note for the family'),
                      ),
                      const SizedBox(height: AppSpacing.l),
                      if (!local)
                        AppCard(
                          padding: EdgeInsets.zero,
                          child: SwitchRow(
                            title: 'Send to ${device.name} now',
                            description: device.isOnline
                                ? 'So it plays without Internet.'
                                : 'The box is offline: it will download it when it reconnects.',
                            value: _sendToBox,
                            onChanged: (v) => setState(() => _sendToBox = v),
                          ),
                        ),
                    ],
                  ],
                ),
              ),
              if (file != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(AppSpacing.page, AppSpacing.s, AppSpacing.page, AppSpacing.xl),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (_uploading) ...[
                        Text(
                          'Uploading ${file.sizeLabel}… keep the app open.',
                          textAlign: TextAlign.center,
                          style: context.text.bodySmall,
                        ),
                        const SizedBox(height: AppSpacing.s),
                        const LinearProgressIndicator(),
                        const SizedBox(height: AppSpacing.m),
                      ],
                      FilledButton(
                        onPressed: allowed && !_uploading ? _upload : null,
                        child: Text(_uploading ? 'Uploading…' : 'Upload'),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ChooseFileCard extends StatelessWidget {
  const _ChooseFileCard({required this.checking, required this.onTap});

  final bool checking;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.surfaceWarm,
      shape: const RoundedRectangleBorder(
        borderRadius: AppRadius.card,
        side: BorderSide(color: AppColors.dashed, width: 1.5),
      ),
      child: InkWell(
        borderRadius: AppRadius.card,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.xl),
          child: Column(
            children: [
              if (checking)
                const SizedBox.square(dimension: 48, child: CircularProgressIndicator())
              else
                const IconTile(
                  icon: Icons.upload_file_rounded,
                  background: AppColors.accent,
                  foreground: Colors.white,
                  size: 56,
                  iconSize: 28,
                ),
              const SizedBox(height: AppSpacing.m),
              Text(checking ? 'Checking the file…' : 'Choose an audio file', style: context.text.titleMedium),
              const SizedBox(height: AppSpacing.xs),
              Text(
                'MP3, M4A, WAV, OGG or FLAC · up to 50 MB',
                textAlign: TextAlign.center,
                style: context.text.bodySmall,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ChosenFile extends StatelessWidget {
  const _ChosenFile({required this.file, required this.duration, required this.onChange});

  final PickedAudio file;
  final Duration duration;
  final VoidCallback? onChange;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      padding: const EdgeInsets.all(AppSpacing.cardInset),
      child: Row(
        children: [
          const IconTile(
            icon: Icons.audio_file_rounded,
            background: AppColors.accentSoft,
            foreground: AppColors.accent,
          ),
          const SizedBox(width: AppSpacing.m),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(file.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: context.text.labelMedium),
                const SizedBox(height: 2),
                Text('${file.sizeLabel} · ${Fmt.duration(duration)}', style: context.text.bodySmall),
              ],
            ),
          ),
          TextButton(onPressed: onChange, child: const Text('Change')),
        ],
      ),
    );
  }
}

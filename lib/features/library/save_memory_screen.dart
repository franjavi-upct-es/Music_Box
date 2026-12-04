import 'dart:async';

import 'package:flutter/foundation.dart';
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
import '../../core/widgets/fit_text.dart';
import '../../core/widgets/preview_playback.dart';
import '../../core/widgets/surfaces.dart';
import '../../core/widgets/waveform.dart';
import '../../data/audio/local_audio.dart';
import '../../data/audio/picked_audio.dart';
import '../../data/audio/recording_bytes.dart';
import '../../data/audio/recording_format.dart';
import '../../data/backend/backend.dart';
import '../../data/family_store.dart';
import '../../data/stores.dart';
import '../../domain/library.dart';
import '../onboarding/onboarding_widgets.dart';
import '../recording/recorder_controller.dart';
import 'library_widgets.dart';

/// After "Record a memory": listen back, name it and save it to Memories.
class SaveMemoryScreen extends ConsumerStatefulWidget {
  const SaveMemoryScreen({super.key, required this.recording});

  /// Null when the screen was opened without a recording (e.g. a stale link).
  final RecordedAudio? recording;

  @override
  ConsumerState<SaveMemoryScreen> createState() => _SaveMemoryScreenState();
}

class _SaveMemoryScreenState extends ConsumerState<SaveMemoryScreen> with PreviewPlayback {
  final _form = GlobalKey<FormState>();
  final _title = TextEditingController();
  late final _speaker = TextEditingController(text: ref.read(currentMemberProvider).name);
  final _year = TextEditingController();
  final _description = TextEditingController();
  final _levels = Waveform.synthetic(40, seed: 5);

  bool _sendToBox = true;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    for (final c in [_title, _speaker, _year, _description]) {
      c.dispose();
    }
    super.dispose();
  }

  /// The recording as a library file. Sample data has no real microphone,
  /// so there is no file and nothing is read.
  Future<PickedAudio> _asFile(RecordedAudio r) async {
    final path = r.path;
    if (path == null) {
      if (ref.read(useSampleDataProvider)) {
        return PickedAudio(name: 'memory.m4a', sizeBytes: 0, readBytes: () async => Uint8List(0));
      }
      throw const BackendException('The recording was lost. Record it again.');
    }
    // A browser's WebM recording becomes Ogg, which the box plays; the file
    // name says what the bytes are.
    final PreparedRecording audio;
    try {
      audio = prepareRecording(await readRecording(path));
    } on RecordingFormatException catch (e) {
      throw BackendException(e.message);
    }
    final bytes = audio.bytes;
    final file = PickedAudio(
      name: 'memory.${audio.extension}',
      sizeBytes: bytes.length,
      readBytes: () async => bytes,
      localPath: kIsWeb ? null : path,
    );
    if (file.problem case final problem?) throw BackendException(problem);
    return file;
  }

  Future<void> _save() async {
    final r = widget.recording;
    if (r == null || !_form.currentState!.validate()) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    final local = ref.read(standaloneProvider);
    try {
      final item = await ref
          .read(libraryProvider.notifier)
          .upload(
            file: await _asFile(r),
            duration: r.duration,
            title: _title.text,
            artist: _speaker.text,
            year: int.tryParse(_year.text.trim()),
            category: LibraryCategory.memories,
            description: _description.text,
            sendToBox: _sendToBox && !local,
          );
      // The library keeps its own copy (cloud or app folder); drop the take.
      if (r.path case final path?) unawaited(deleteLocalAudio(path));
      if (!mounted) return;
      final where = libraryAddedNote(
        local: local,
        sentToBox: _sendToBox,
        boxOnline: ref.read(currentDeviceProvider).isOnline,
      );
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('“${item.title}” was saved to Memories. $where')));
      context.go(AppRoutes.category(LibraryCategory.memories));
    } on Object catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<bool> _confirm({required String title, required String content, required String action}) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title),
          content: Text(content),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Keep it')),
            TextButton(
              style: TextButton.styleFrom(foregroundColor: AppColors.danger),
              onPressed: () => Navigator.pop(context, true),
              child: Text(action),
            ),
          ],
        ),
      ) ==
      true;

  Future<void> _discard() async {
    if (_saving) return;
    final path = widget.recording?.path;
    if (widget.recording != null &&
        !await _confirm(
          title: 'Discard this memory?',
          content: 'The recording hasn’t been saved and will be lost.',
          action: 'Discard',
        )) {
      return;
    }
    if (path != null) unawaited(deleteLocalAudio(path));
    if (mounted) context.pop();
  }

  Future<void> _recordAgain() async {
    if (_saving) return;
    final path = widget.recording?.path;
    if (widget.recording != null &&
        !await _confirm(title: 'Record again?', content: 'This recording will be replaced.', action: 'Record again')) {
      return;
    }
    if (path != null) unawaited(deleteLocalAudio(path));
    if (mounted) context.pushReplacement(AppRoutes.recordMemory);
  }

  @override
  Widget build(BuildContext context) {
    final local = ref.watch(standaloneProvider);
    final device = ref.watch(currentDeviceProvider);
    final listener = ref.watch(currentProfileProvider).name;
    final r = widget.recording;

    return PopScope(
      // Back gestures must not throw away a recording without asking.
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _discard();
      },
      child: Scaffold(
        body: SafeArea(
          child: Form(
            key: _form,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(AppSpacing.page, AppSpacing.xl, AppSpacing.page, 0),
                  child: ScreenTopBar(
                    title: 'Save memory',
                    backIcon: Icons.close_rounded,
                    backTooltip: 'Discard',
                    onBack: _saving ? null : _discard,
                  ),
                ),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(AppSpacing.page, 18, AppSpacing.page, AppSpacing.xl),
                    children: [
                      if (r == null || r.duration == Duration.zero)
                        const Callout(
                          icon: Icons.mic_off_rounded,
                          child: Text('There is no recording yet. Record your memory first.'),
                        )
                      else
                        _PlaybackCard(
                          levels: _levels,
                          position: position,
                          length: r.duration,
                          isPlaying: isPlaying,
                          onToggle: () => togglePlayback(length: r.duration, filePath: r.path),
                        ),
                      if (_error != null) ...[
                        const SizedBox(height: AppSpacing.m),
                        Text(_error!, style: context.text.bodySmall?.copyWith(color: AppColors.danger)),
                      ],
                      const SizedBox(height: 18),
                      const FieldLabel('Title'),
                      TextFormField(
                        controller: _title,
                        textCapitalization: TextCapitalization.sentences,
                        textInputAction: TextInputAction.next,
                        decoration: InputDecoration(
                          hintText: listener.isEmpty ? 'e.g. The day we met' : 'What $listener will hear it called',
                        ),
                        validator: (v) => (v ?? '').trim().isEmpty ? 'Give the memory a title.' : null,
                      ),
                      const SizedBox(height: AppSpacing.l),
                      const FieldLabel('Who’s speaking', optional: true),
                      TextFormField(
                        controller: _speaker,
                        textCapitalization: TextCapitalization.words,
                        textInputAction: TextInputAction.next,
                        decoration: const InputDecoration(hintText: 'e.g. Grandad Luis and Anna'),
                      ),
                      const SizedBox(height: AppSpacing.l),
                      const FieldLabel('Year it happened', optional: true),
                      TextFormField(
                        controller: _year,
                        keyboardType: TextInputType.number,
                        inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(4)],
                        decoration: const InputDecoration(hintText: 'e.g. 1962'),
                        validator: validateOptionalYear,
                      ),
                      const SizedBox(height: AppSpacing.l),
                      const FieldLabel('Description', optional: true),
                      TextFormField(
                        controller: _description,
                        minLines: 2,
                        maxLines: 4,
                        textCapitalization: TextCapitalization.sentences,
                        decoration: const InputDecoration(hintText: 'Where it was, who was there…'),
                      ),
                      if (!local) ...[
                        const SizedBox(height: AppSpacing.l),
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
                Padding(
                  padding: const EdgeInsets.fromLTRB(AppSpacing.page, AppSpacing.s, AppSpacing.page, AppSpacing.xl),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (_saving) ...[
                        Text('Saving… keep the app open.', textAlign: TextAlign.center, style: context.text.bodySmall),
                        const SizedBox(height: AppSpacing.s),
                        const LinearProgressIndicator(),
                        const SizedBox(height: AppSpacing.m),
                      ],
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: _saving ? null : _recordAgain,
                              icon: const Icon(Icons.replay_rounded),
                              label: const FitText('Record again'),
                            ),
                          ),
                          const SizedBox(width: AppSpacing.m),
                          Expanded(
                            child: FilledButton.icon(
                              onPressed: !_saving && r != null && r.duration > Duration.zero ? _save : null,
                              icon: const Icon(Icons.check_rounded),
                              label: FitText(_saving ? 'Saving…' : 'Save memory'),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PlaybackCard extends StatelessWidget {
  const _PlaybackCard({
    required this.levels,
    required this.position,
    required this.length,
    required this.isPlaying,
    required this.onToggle,
  });

  final List<double> levels;
  final Duration position;
  final Duration length;
  final bool isPlaying;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final progress = length.inMilliseconds == 0 ? 0.0 : position.inMilliseconds / length.inMilliseconds;
    return AppCard(
      padding: const EdgeInsets.all(AppSpacing.cardInset),
      child: Row(
        children: [
          IconButton.filled(
            onPressed: onToggle,
            tooltip: isPlaying ? 'Pause' : 'Play your memory',
            style: IconButton.styleFrom(backgroundColor: AppColors.accent, fixedSize: const Size.square(52)),
            icon: Icon(isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded, color: Colors.white, size: 26),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              children: [
                Waveform(
                  levels: levels,
                  progress: progress.clamp(0.0, 1.0),
                  activeColor: AppColors.accent,
                  inactiveColor: AppColors.inputBorder,
                  height: 40,
                  barWidth: 3,
                  gap: 2,
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    Text(Fmt.duration(position), style: context.text.bodySmall?.copyWith(fontSize: 12)),
                    const Spacer(),
                    Text(Fmt.duration(length), style: context.text.bodySmall?.copyWith(fontSize: 12)),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

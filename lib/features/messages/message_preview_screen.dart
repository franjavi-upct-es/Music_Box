import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/router/app_router.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_tokens.dart';
import '../../core/theme/app_typography.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/controls.dart';
import '../../core/widgets/preview_playback.dart';
import '../../core/widgets/surfaces.dart';
import '../../core/widgets/waveform.dart';
import '../../data/backend/backend.dart';
import '../../data/stores.dart';
import '../../core/widgets/fit_text.dart';

/// Message preview (spec §2.4 screen 03): listen, title, description, recipient.
class MessagePreviewScreen extends ConsumerStatefulWidget {
  const MessagePreviewScreen({super.key});

  @override
  ConsumerState<MessagePreviewScreen> createState() => _MessagePreviewScreenState();
}

class _MessagePreviewScreenState extends ConsumerState<MessagePreviewScreen> with PreviewPlayback {
  final _form = GlobalKey<FormState>();
  late final TextEditingController _title;
  late final TextEditingController _description;
  final _levels = Waveform.synthetic(40, seed: 3);

  @override
  void initState() {
    super.initState();
    final draft = ref.read(messageDraftProvider);
    _title = TextEditingController(text: draft.title);
    _description = TextEditingController(text: draft.description);
  }

  @override
  void dispose() {
    _title.dispose();
    _description.dispose();
    super.dispose();
  }

  Future<void> _rerecord() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Record again?'),
        content: const Text('This recording will be replaced.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Record again')),
        ],
      ),
    );
    if (ok == true && mounted) context.pushReplacement(AppRoutes.record);
  }

  void _continue() {
    if (!_form.currentState!.validate()) return;
    context.push(AppRoutes.delivery);
  }

  @override
  Widget build(BuildContext context) {
    final local = ref.watch(standaloneProvider);
    final draft = ref.watch(messageDraftProvider);
    final draftCtrl = ref.read(messageDraftProvider.notifier);
    final profiles = ref.watch(profilesProvider);
    final devices = ref.watch(devicesProvider);
    final now = ref.watch(clockProvider)();
    final savedAudio = local
        ? null
        : ref.watch(messagesProvider).where((message) => message.id == draft.existingId).firstOrNull?.audioPath;
    final length = draft.duration;
    final progress = length.inMilliseconds == 0 ? 0.0 : position.inMilliseconds / length.inMilliseconds;

    return Scaffold(
      body: SafeArea(
        child: Form(
          key: _form,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(AppSpacing.page, AppSpacing.xl, AppSpacing.page, 0),
                child: ScreenTopBar(
                  title: 'Review message',
                  backTooltip: 'Back to recording',
                  onBack: _rerecord,
                  trailing: Text('Step 2 of 3', style: context.text.bodySmall),
                ),
              ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(AppSpacing.page, 18, AppSpacing.page, AppSpacing.xl),
                  children: [
                    if (!draft.hasRecording)
                      const Callout(
                        icon: Icons.mic_off_rounded,
                        child: Text('There is no recording yet. Go back and record your message.'),
                      )
                    else
                      AppCard(
                        padding: const EdgeInsets.all(AppSpacing.cardInset),
                        child: Row(
                          children: [
                            IconButton.filled(
                              onPressed: () => togglePlayback(
                                length: length,
                                filePath: draft.localAudioPath,
                                resolveUrl: savedAudio == null
                                    ? null
                                    : () => ref.read(backendProvider).audioUrl(savedAudio),
                              ),
                              tooltip: isPlaying ? 'Pause' : 'Play your message',
                              style: IconButton.styleFrom(
                                backgroundColor: AppColors.accent,
                                fixedSize: const Size.square(52),
                              ),
                              icon: Icon(
                                isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                                color: Colors.white,
                                size: 26,
                              ),
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Column(
                                children: [
                                  Waveform(
                                    levels: _levels,
                                    progress: progress,
                                    activeColor: AppColors.accent,
                                    inactiveColor: AppColors.inputBorder,
                                    height: 40,
                                    barWidth: 3,
                                    gap: 2,
                                  ),
                                  const SizedBox(height: 4),
                                  Row(
                                    children: [
                                      Text(
                                        Fmt.duration(position),
                                        style: context.text.bodySmall?.copyWith(fontSize: 12),
                                      ),
                                      const Spacer(),
                                      Text(Fmt.duration(length), style: context.text.bodySmall?.copyWith(fontSize: 12)),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    const SizedBox(height: 18),
                    const _Label('Title'),
                    TextFormField(
                      controller: _title,
                      onChanged: draftCtrl.setTitle,
                      textCapitalization: TextCapitalization.sentences,
                      decoration: const InputDecoration(hintText: 'e.g. Thinking of you today'),
                      validator: (v) => (v ?? '').trim().isEmpty ? 'Give the message a short title.' : null,
                    ),
                    const SizedBox(height: 18),
                    const _Label('Description', optional: true),
                    TextFormField(
                      controller: _description,
                      onChanged: draftCtrl.setDescription,
                      minLines: 3,
                      maxLines: 4,
                      textCapitalization: TextCapitalization.sentences,
                      decoration: const InputDecoration(hintText: 'What is the message about?'),
                    ),
                    if (!local) ...[
                      const SizedBox(height: 18),
                      const _Label('Send to'),
                      for (final p in profiles) ...[
                        Builder(
                          builder: (context) {
                            final d = devices.where((d) => d.id == p.deviceId).firstOrNull;
                            if (d == null) return const SizedBox.shrink();
                            return SelectableCard(
                              selected: draft.recipientDeviceId == d.id,
                              onTap: () => draftCtrl.setRecipient(d.id),
                              leading: InitialAvatar(
                                initial: p.initial,
                                color: profiles.indexOf(p).isEven ? AppColors.music : AppColors.wellbeing,
                              ),
                              title: p.boxName,
                              subtitle: d.isOnline
                                  ? 'Online · ${d.room}'
                                  : 'Offline · last seen ${Fmt.dayAndTime(d.lastSync, now)}',
                            );
                          },
                        ),
                        const SizedBox(height: AppSpacing.s),
                      ],
                    ],
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(AppSpacing.page, AppSpacing.s, AppSpacing.page, AppSpacing.xl),
                child: Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: _rerecord,
                        icon: const Icon(Icons.replay_rounded),
                        label: const FitText('Re-record'),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.m),
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: draft.hasRecording ? _continue : null,
                        icon: const Icon(Icons.chevron_right_rounded),
                        iconAlignment: IconAlignment.end,
                        label: const FitText('Continue'),
                      ),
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

class _Label extends StatelessWidget {
  const _Label(this.text, {this.optional = false});

  final String text;
  final bool optional;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Text.rich(
      TextSpan(
        text: text,
        style: context.text.labelMedium?.copyWith(fontSize: 14),
        children: [if (optional) TextSpan(text: ' (optional)', style: context.text.bodySmall?.copyWith(fontSize: 14))],
      ),
    ),
  );
}

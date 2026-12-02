import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_tokens.dart';
import '../../core/theme/app_typography.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/controls.dart';
import '../../core/widgets/fit_text.dart';
import '../../core/widgets/surfaces.dart';
import '../../core/widgets/waveform.dart';
import 'recorder_controller.dart';

/// Full-screen recorder shared by "Record message" and "Record a memory":
/// starts recording as soon as it opens; Start again · Pause/Resume · Finish.
class RecorderView extends ConsumerStatefulWidget {
  const RecorderView({
    super.key,
    required this.title,
    required this.subtitle,
    required this.tip,
    required this.limit,
    required this.onFinish,
  });

  final String title;
  final String subtitle;

  /// Advice shown above the controls.
  final String tip;

  /// Longest recording allowed.
  final Duration limit;

  /// Called with the finished recording (while this view is still mounted).
  final void Function(RecordedAudio recording) onFinish;

  @override
  ConsumerState<RecorderView> createState() => _RecorderViewState();
}

class _RecorderViewState extends ConsumerState<RecorderView> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => ref.read(recorderProvider.notifier).start(limit: widget.limit));
  }

  Future<void> _close() async {
    final rec = ref.read(recorderProvider);
    if (rec.elapsed > const Duration(seconds: 1)) {
      ref.read(recorderProvider.notifier).pause();
      final discard = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Discard this recording?'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Keep recording')),
            TextButton(
              style: TextButton.styleFrom(foregroundColor: AppColors.danger),
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Discard'),
            ),
          ],
        ),
      );
      if (discard != true) return;
    }
    if (mounted) context.pop();
  }

  Future<void> _finish() async {
    final r = await ref.read(recorderProvider.notifier).stop();
    if (mounted) widget.onFinish(r);
  }

  @override
  Widget build(BuildContext context) {
    final rec = ref.watch(recorderProvider);
    final ctrl = ref.read(recorderProvider.notifier);
    final recording = rec.status == RecorderStatus.recording;
    final atLimit = rec.atLimit;
    final statusColor = recording ? AppColors.accent : AppColors.muted;
    final statusLabel = atLimit ? 'Limit reached' : (recording ? 'Recording' : 'Paused');

    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(AppSpacing.page, AppSpacing.xl, AppSpacing.page, AppSpacing.xxxl),
          child: Column(
            children: [
              Row(
                children: [
                  CircleIconButton(icon: Icons.close_rounded, tooltip: 'Cancel and go back', onPressed: _close),
                  Expanded(
                    child: Column(
                      children: [
                        Semantics(header: true, child: Text(widget.title, style: context.text.titleMedium)),
                        const SizedBox(height: 2),
                        Text(widget.subtitle, textAlign: TextAlign.center, style: context.text.bodySmall),
                      ],
                    ),
                  ),
                  const SizedBox(width: AppSizes.minTouch),
                ],
              ),
              if (rec.permissionDenied)
                Expanded(
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Callout(
                          icon: Icons.mic_off_rounded,
                          child: Text(
                            'Music Box needs the microphone to record. Allow it in the phone’s settings, then try again.',
                          ),
                        ),
                        const SizedBox(height: AppSpacing.l),
                        FilledButton(onPressed: openAppSettings, child: const Text('Open settings')),
                        const SizedBox(height: AppSpacing.s),
                        OutlinedButton(onPressed: ctrl.start, child: const Text('Try again')),
                      ],
                    ),
                  ),
                )
              else
                Expanded(
                  // Short screens (iPhone SE, large text): shrink the timer
                  // and waveform together instead of overflowing.
                  child: LayoutBuilder(
                    builder: (context, area) => Center(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: SizedBox(
                          width: area.maxWidth,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Semantics(
                                liveRegion: true,
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Container(
                                      width: 10,
                                      height: 10,
                                      decoration: BoxDecoration(color: statusColor, shape: BoxShape.circle),
                                    ),
                                    const SizedBox(width: AppSpacing.s),
                                    Text(statusLabel, style: context.text.labelMedium?.copyWith(color: statusColor)),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 10),
                              FitText(
                                Fmt.duration(rec.elapsed),
                                alignment: Alignment.center,
                                style: context.text.displayLarge,
                              ),
                              const SizedBox(height: 10),
                              Text(
                                'Up to ${Fmt.duration(rec.limit)}',
                                style: context.text.bodyMedium?.copyWith(fontSize: 14, color: AppColors.muted),
                              ),
                              const SizedBox(height: 28),
                              Waveform(
                                levels: rec.levels,
                                activeColor: recording ? AppColors.accent : const Color(0xFFB8A999),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              Callout(icon: Icons.info_outline_rounded, child: Text(widget.tip)),
              SizedBox(height: MediaQuery.sizeOf(context).height < 700 ? AppSpacing.l : 28),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: _Control(
                      label: 'Start again',
                      child: _RoundButton(
                        size: 60,
                        icon: Icons.replay_rounded,
                        tooltip: 'Start again',
                        onPressed: ctrl.start,
                      ),
                    ),
                  ),
                  Expanded(
                    child: _Control(
                      label: recording ? 'Pause' : 'Resume',
                      child: _RoundButton(
                        size: 88,
                        filled: true,
                        icon: recording ? Icons.pause_rounded : Icons.mic_rounded,
                        tooltip: recording ? 'Pause' : 'Resume',
                        onPressed: atLimit ? null : (recording ? ctrl.pause : ctrl.resume),
                      ),
                    ),
                  ),
                  Expanded(
                    child: _Control(
                      label: 'Finish',
                      child: _RoundButton(
                        size: 60,
                        dark: true,
                        icon: Icons.check_rounded,
                        tooltip: 'Finish recording',
                        onPressed: rec.elapsed >= const Duration(seconds: 1) ? _finish : null,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Control extends StatelessWidget {
  const _Control({required this.label, required this.child});

  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      SizedBox(height: 96, child: Center(child: child)),
      const SizedBox(height: AppSpacing.s),
      ExcludeSemantics(
        child: Text(label, style: context.text.labelSmall?.copyWith(fontSize: 13, color: AppColors.inkSoft)),
      ),
    ],
  );
}

class _RoundButton extends StatelessWidget {
  const _RoundButton({
    required this.size,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.filled = false,
    this.dark = false,
  });

  final double size;
  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final bool filled;
  final bool dark;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;
    final bg = filled ? AppColors.accent : (dark ? AppColors.night : AppColors.surface);
    final fg = filled || dark ? Colors.white : AppColors.ink;
    return Tooltip(
      message: tooltip,
      child: Opacity(
        opacity: enabled ? 1 : 0.4,
        child: Container(
          decoration: filled
              ? const BoxDecoration(
                  shape: BoxShape.circle,
                  boxShadow: [BoxShadow(color: AppColors.accentSoft, spreadRadius: 8)],
                )
              : null,
          child: Material(
            color: bg,
            shape: CircleBorder(
              side: filled || dark ? BorderSide.none : const BorderSide(color: AppColors.inputBorder),
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onPressed,
              child: SizedBox.square(
                dimension: size,
                child: Icon(icon, color: fg, size: size * 0.4, semanticLabel: tooltip),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

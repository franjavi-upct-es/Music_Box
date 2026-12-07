import 'package:flutter/foundation.dart' show kIsWeb;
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
import '../../data/backend/backend.dart';
import '../../core/widgets/surfaces.dart';
import '../../data/stores.dart';
import '../../domain/library.dart';
import 'audio_actions.dart';
import 'library_widgets.dart';
import 'lan_music_box.dart';

/// Audio detail (spec §2.3 screen 03). The preview plays on the phone,
/// never on the box.
class AudioDetailScreen extends ConsumerStatefulWidget {
  const AudioDetailScreen({super.key, required this.audioId});

  final String audioId;

  @override
  ConsumerState<AudioDetailScreen> createState() => _AudioDetailScreenState();
}

class _AudioDetailScreenState extends ConsumerState<AudioDetailScreen> with PreviewPlayback {
  bool _boxBusy = false;

  Future<void> _boxAction(AudioItem item, {required bool stop}) async {
    if (_boxBusy) return;
    setState(() => _boxBusy = true);
    try {
      final target = await LanMusicBox.askTarget(context);
      if (target == null || !mounted) return;
      if (stop) {
        await LanMusicBox.stop(target);
      } else {
        final path = item.audioPath;
        if (path == null || !path.toLowerCase().endsWith('.mp3')) {
          throw Exception('This demo requires a real MP3 file in the library.');
        }
        final local = ref.read(standaloneProvider);
        final backend = ref.read(backendProvider);
        await LanMusicBox.play(target, path: path, local: local, resolveUrl: () => backend.audioUrl(path));
      }
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(stop ? 'Music stop requested.' : 'MP3 transferred; playback requested on Music Box.')));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Music Box: $e')));
    } finally {
      if (mounted) setState(() => _boxBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final local = ref.watch(standaloneProvider);
    final item = ref.watch(libraryProvider).where((a) => a.id == widget.audioId).firstOrNull;
    if (item == null) {
      return Scaffold(
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.page),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                BackLink(label: 'Library', onPressed: () => context.go(AppRoutes.library)),
                const SizedBox(height: AppSpacing.l),
                const InfoNote(text: 'This item is no longer in the library.'),
              ],
            ),
          ),
        ),
      );
    }

    final c = item.category;
    final progress = item.duration.inMilliseconds == 0 ? 0.0 : position.inMilliseconds / item.duration.inMilliseconds;
    final (sendTrailing, canSend) = switch (item.availability) {
      Availability.onDevice => ('Already on the box', false),
      Availability.downloading => ('Copying ${(item.downloadProgress * 100).round()}%', false),
      Availability.notOnDevice => (null, true),
    };

    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(AppSpacing.page, AppSpacing.l, AppSpacing.page, AppSpacing.xxl),
          children: [
            Row(
              children: [
                BackLink(label: c.label, onPressed: () => context.go(AppRoutes.category(c))),
                const Spacer(),
                CircleIconButton(
                  icon: Icons.more_horiz_rounded,
                  tooltip: 'More actions',
                  onPressed: () => AudioActions.showMenu(context, ref, item),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.m),
            _Vinyl(tint: c.tint),
            const SizedBox(height: AppSpacing.l),
            Semantics(header: true, child: Text(item.title, style: context.text.headlineMedium)),
            const SizedBox(height: 4),
            Text(
              item.year == null ? item.artist : '${item.artist} · ${item.year}',
              style: context.text.bodyMedium?.copyWith(color: AppColors.muted),
            ),
            const SizedBox(height: AppSpacing.m),
            Wrap(
              spacing: AppSpacing.s,
              runSpacing: AppSpacing.s,
              children: [
                Pill(label: c.label, fontSize: 13),
                Pill(label: Fmt.duration(item.duration), fontSize: 13),
                if (local)
                  const Pill(label: 'On this phone', icon: Icons.smartphone_rounded, fontSize: 13)
                else if (item.isOnDevice)
                  const Pill(
                    label: 'On the box',
                    icon: Icons.check_circle_outline_rounded,
                    background: AppColors.pineSoft,
                    foreground: AppColors.pineInk,
                    fontSize: 13,
                  )
                else
                  Pill(
                    label: item.availability == Availability.downloading ? 'Copying to the box' : 'Not on the box yet',
                    icon: Icons.cloud_outlined,
                    fontSize: 13,
                  ),
              ],
            ),
            const SizedBox(height: AppSpacing.l),
            AppCard(
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.cardInset, vertical: AppSpacing.m),
              child: Row(
                children: [
                  IconButton.filled(
                    onPressed: () => togglePlayback(
                      length: item.duration,
                      filePath: local ? item.audioPath : null,
                      resolveUrl: local || item.audioPath == null
                          ? null
                          : () => ref.read(backendProvider).audioUrl(item.audioPath!),
                    ),
                    tooltip: isPlaying ? 'Pause preview' : 'Play preview on this phone',
                    style: IconButton.styleFrom(backgroundColor: AppColors.accent, fixedSize: const Size.square(48)),
                    icon: Icon(isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded, color: Colors.white),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Preview on this phone', style: context.text.bodySmall),
                        const SizedBox(height: AppSpacing.s),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(2),
                          child: LinearProgressIndicator(
                            value: progress,
                            minHeight: 4,
                            backgroundColor: AppColors.border,
                            valueColor: const AlwaysStoppedAnimation(AppColors.accent),
                          ),
                        ),
                        const SizedBox(height: 6),
                        Row(
                          children: [
                            Text(
                              Fmt.duration(position),
                              style: context.text.labelSmall?.copyWith(
                                color: AppColors.muted,
                                fontWeight: FontWeight.w400,
                              ),
                            ),
                            const Spacer(),
                            Text(
                              Fmt.duration(item.duration),
                              style: context.text.labelSmall?.copyWith(
                                color: AppColors.muted,
                                fontWeight: FontWeight.w400,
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
            if (item.description.isNotEmpty) ...[
              const SizedBox(height: AppSpacing.l),
              Text(item.description, style: context.text.bodyMedium?.copyWith(fontSize: 14)),
            ],
            const SizedBox(height: AppSpacing.l),
            CardList(
              children: [
                if (!kIsWeb) ...[
                  ActionRow(
                    icon: Icons.play_arrow_rounded,
                    label: _boxBusy ? 'Communicating with Music Box…' : 'Play on Music Box (Wi-Fi)',
                    enabled: !_boxBusy,
                    onTap: () => _boxAction(item, stop: false),
                  ),
                  ActionRow(
                    icon: Icons.stop_rounded,
                    label: 'Stop Music Box',
                    enabled: !_boxBusy,
                    onTap: () => _boxAction(item, stop: true),
                  ),
                ],
                if (!local)
                  ActionRow(
                    icon: Icons.playlist_add_rounded,
                    label: 'Add to a playlist',
                    onTap: () => AudioActions.addToPlaylist(context, ref, item),
                  ),
                ActionRow(
                  icon: Icons.nfc_rounded,
                  label: 'Link to an NFC card',
                  onTap: () => AudioActions.linkToCard(context, ref, item),
                ),
                if (!local)
                  ActionRow(
                    icon: Icons.speaker_outlined,
                    label: 'Send to the box',
                    enabled: canSend,
                    onTap: () => AudioActions.sendToBox(context, ref, item),
                    trailing: sendTrailing == null ? null : Text(sendTrailing, style: context.text.bodySmall),
                  ),
                ActionRow(
                  icon: Icons.delete_outline_rounded,
                  label: 'Delete from library',
                  color: AppColors.danger,
                  trailing: const SizedBox.shrink(),
                  onTap: () async {
                    if (await AudioActions.delete(context, ref, item) && context.mounted) {
                      context.go(AppRoutes.category(c));
                    }
                  },
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Decorative record illustration from the canvas.
class _Vinyl extends StatelessWidget {
  const _Vinyl({required this.tint});

  final Color tint;

  @override
  Widget build(BuildContext context) {
    return ExcludeSemantics(
      child: Container(
        height: 168,
        decoration: BoxDecoration(color: tint, borderRadius: AppRadius.hero),
        alignment: Alignment.center,
        child: Container(
          width: 132,
          height: 132,
          decoration: BoxDecoration(
            color: AppColors.night,
            shape: BoxShape.circle,
            boxShadow: [BoxShadow(color: Color.alphaBlend(const Color(0x22000000), tint), spreadRadius: 10)],
          ),
          alignment: Alignment.center,
          child: Container(
            width: 100,
            height: 100,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: AppColors.nightLine),
            ),
            alignment: Alignment.center,
            child: Container(
              width: 46,
              height: 46,
              decoration: const BoxDecoration(color: AppColors.accent, shape: BoxShape.circle),
              alignment: Alignment.center,
              child: Container(
                width: 8,
                height: 8,
                decoration: const BoxDecoration(color: AppColors.ground, shape: BoxShape.circle),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

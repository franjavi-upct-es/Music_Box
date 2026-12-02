import 'package:material_ui/material_ui.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_tokens.dart';
import '../../core/theme/app_typography.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/surfaces.dart';
import '../../domain/library.dart';
import '../../core/widgets/fit_text.dart';

/// Visual identity of each library category.
extension CategoryStyle on LibraryCategory {
  IconData get icon => switch (this) {
    LibraryCategory.music => Icons.music_note_rounded,
    LibraryCategory.radio => Icons.radio_rounded,
    LibraryCategory.memories => Icons.favorite_border_rounded,
    LibraryCategory.wellbeing => Icons.spa_outlined,
  };
  Color get tint => switch (this) {
    LibraryCategory.music => AppColors.music,
    LibraryCategory.radio => AppColors.radio,
    LibraryCategory.memories => AppColors.memories,
    LibraryCategory.wellbeing => AppColors.wellbeing,
  };
  Color get ink => switch (this) {
    LibraryCategory.music => AppColors.musicInk,
    LibraryCategory.radio => AppColors.radioInk,
    LibraryCategory.memories => AppColors.memoriesInk,
    LibraryCategory.wellbeing => AppColors.wellbeingInk,
  };
  String get itemNoun => this == LibraryCategory.music || this == LibraryCategory.wellbeing ? 'tracks' : 'items';
}

/// Form validator for an optional year such as 1962.
String? validateOptionalYear(String? value) {
  final t = (value ?? '').trim();
  if (t.isEmpty) return null;
  final y = int.tryParse(t);
  return y == null || y < 1880 || y > DateTime.now().year ? 'Enter a year like 1962.' : null;
}

/// Second sentence of the "added to the library" confirmation.
String libraryAddedNote({required bool local, required bool sentToBox, required bool boxOnline}) => local
    ? 'Saved on this phone.'
    : !sentToBox
    ? 'It’s in the library; send it to the box when you like.'
    : boxOnline
    ? 'The box is downloading it now.'
    : 'The box will download it when it’s back online.';

const _rowTints = [AppColors.music, AppColors.radio, AppColors.memories, AppColors.wellbeing];

/// "128 tracks · 122 on box" / "24 items · all on box"
String availabilitySummary(List<AudioItem> items, String noun) {
  final onBox = items.where((i) => i.isOnDevice).length;
  return '${items.length} $noun · ${onBox == items.length ? 'all' : onBox} on box';
}

class CategoryTile extends StatelessWidget {
  const CategoryTile({super.key, required this.category, required this.items, required this.onTap});

  final LibraryCategory category;
  final List<AudioItem> items;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      child: Material(
        color: category.tint,
        borderRadius: AppRadius.hero,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 148),
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.cardInset),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  ExcludeSemantics(
                    child: Container(
                      width: 44,
                      height: 44,
                      decoration: const BoxDecoration(color: AppColors.surfaceWarm, shape: BoxShape.circle),
                      child: Icon(category.icon, size: 22, color: category.ink),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.m),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      FitText(category.label, style: context.text.titleLarge?.copyWith(fontSize: 19)),
                      const SizedBox(height: 3),
                      Text(
                        availabilitySummary(items, category.itemNoun),
                        style: context.text.bodySmall?.copyWith(color: AppColors.categoryText),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Shows whether a file is on the box. Icon + text label for screen readers.
class AvailabilityIndicator extends StatelessWidget {
  const AvailabilityIndicator({super.key, required this.item, this.compact = true});

  final AudioItem item;

  /// Compact = icon only (lists); otherwise icon + text.
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final (icon, color, label) = switch (item.availability) {
      Availability.onDevice => (Icons.check_circle_outline_rounded, AppColors.pine, 'On the box'),
      Availability.downloading => (
        Icons.downloading_rounded,
        AppColors.amberInk,
        '${(item.downloadProgress * 100).round()}%',
      ),
      Availability.notOnDevice => (Icons.cloud_outlined, AppColors.muted, 'Not on the box yet'),
    };
    final showText = !compact || item.availability == Availability.downloading;
    return Semantics(
      label: item.availability == Availability.downloading ? 'Copying to the box, $label' : label,
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 20, color: color),
          if (showText) ...[
            const SizedBox(width: 3),
            Text(label, style: context.text.labelSmall?.copyWith(color: color)),
          ],
        ],
      ),
    );
  }
}

class TrackTile extends StatelessWidget {
  const TrackTile({super.key, required this.item, required this.index, required this.onTap, this.onMore});

  final AudioItem item;
  final int index;
  final VoidCallback onTap;
  final VoidCallback? onMore;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.s),
        child: Row(
          children: [
            IconTile(
              icon: item.category.icon,
              background: _rowTints[index % _rowTints.length],
              foreground: const Color(0xFF3A2A20),
              iconSize: 18,
              radius: 10,
            ),
            const SizedBox(width: AppSpacing.m),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(item.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: context.text.labelMedium),
                  const SizedBox(height: 2),
                  Text(
                    '${item.artist} · ${Fmt.duration(item.duration)}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: context.text.bodySmall,
                  ),
                ],
              ),
            ),
            const SizedBox(width: AppSpacing.s),
            AvailabilityIndicator(item: item),
            if (onMore != null)
              IconButton(
                onPressed: onMore,
                tooltip: 'More actions for ${item.title}',
                icon: const Icon(Icons.more_horiz_rounded, color: AppColors.muted),
              ),
          ],
        ),
      ),
    );
  }
}

class PlaylistTile extends StatelessWidget {
  const PlaylistTile({super.key, required this.playlist, required this.totalDuration, this.onTap});

  final Playlist playlist;
  final Duration totalDuration;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final (icon, bg, fg) = switch (playlist.mood) {
      PlaylistMood.morning => (Icons.wb_sunny_outlined, AppColors.music, AppColors.musicInk),
      PlaylistMood.decades => (Icons.nfc_rounded, AppColors.radio, AppColors.radioInk),
      PlaylistMood.night => (Icons.bedtime_outlined, AppColors.wellbeing, AppColors.wellbeingInk),
    };
    final meta = playlist.linkedCardName != null
        ? '${playlist.itemCount} songs · Linked to a card'
        : '${playlist.itemCount} songs · ${Fmt.longDuration(totalDuration)}';
    final trailing = playlist.fullyOnDevice
        ? const _Status(icon: Icons.check_circle_outline_rounded, color: AppColors.pine, text: 'On box')
        : _Status(
            icon: Icons.downloading_rounded,
            color: AppColors.amberInk,
            text: '${playlist.onDeviceCount} of ${playlist.itemCount} on box',
          );
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.cardInset, vertical: AppSpacing.m),
        child: Row(
          children: [
            IconTile(icon: icon, background: bg, foreground: fg),
            const SizedBox(width: AppSpacing.m),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(playlist.name, style: context.text.labelMedium),
                  const SizedBox(height: 2),
                  Text(meta, maxLines: 3, overflow: TextOverflow.ellipsis, style: context.text.bodySmall),
                ],
              ),
            ),
            const SizedBox(width: AppSpacing.s),
            trailing,
          ],
        ),
      ),
    );
  }
}

class _Status extends StatelessWidget {
  const _Status({required this.icon, required this.color, required this.text});

  final IconData icon;
  final Color color;
  final String text;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(icon, size: 16, color: color),
      const SizedBox(width: 4),
      Text(text, style: context.text.labelSmall?.copyWith(fontSize: 13, color: color)),
    ],
  );
}

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_tokens.dart';
import '../../core/theme/app_typography.dart';
import '../../data/backend/backend.dart';
import '../../data/stores.dart';
import '../../domain/library.dart';
import '../device/nfc_cards_screen.dart';

/// Actions on an [AudioItem], shared by the list "more" menu and the detail screen.
abstract final class AudioActions {
  static void _toast(BuildContext context, String text) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));

  static Future<void> addToPlaylist(BuildContext context, WidgetRef ref, AudioItem item) async {
    final playlists = ref.read(playlistsProvider);
    final picked = await showModalBottomSheet<Playlist>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(AppSpacing.page, 0, AppSpacing.page, AppSpacing.s),
              child: Text('Add “${item.title}” to…', style: context.text.titleMedium),
            ),
            for (final p in playlists)
              ListTile(
                minTileHeight: 56,
                leading: const Icon(Icons.queue_music_rounded),
                title: Text(p.name, style: context.text.labelMedium),
                subtitle: Text('${p.itemCount} songs', style: context.text.bodySmall),
                trailing: p.itemIds.contains(item.id) ? const Icon(Icons.check_rounded, color: AppColors.pine) : null,
                onTap: () => Navigator.pop(context, p),
              ),
            const SizedBox(height: AppSpacing.s),
          ],
        ),
      ),
    );
    if (picked == null || !context.mounted) return;
    final added = ref.read(playlistsProvider.notifier).addItem(picked.id, item.id);
    _toast(context, added ? 'Added to “${picked.name}”.' : 'Already in “${picked.name}”.');
  }

  static void sendToBox(BuildContext context, WidgetRef ref, AudioItem item) {
    final started = ref.read(libraryProvider.notifier).sendToDevice(item.id);
    _toast(
      context,
      started
          ? 'Copying “${item.title}” to the box. It plays offline once it’s there.'
          : 'The box is offline. “${item.title}” will be copied when it reconnects.',
    );
  }

  static Future<void> linkToCard(BuildContext context, WidgetRef ref, AudioItem item) =>
      CardActions.linkItem(context, ref, item.title);

  /// Returns true if the item was deleted.
  static Future<bool> delete(BuildContext context, WidgetRef ref, AudioItem item) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Delete “${item.title}”?', style: context.text.titleMedium),
        content: Text(
          ref.read(standaloneProvider)
              ? 'This removes the saved copy from this phone.'
              : 'It will be removed from the library and from the box. Playlists and cards that use it will skip it.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          TextButton(
            style: TextButton.styleFrom(foregroundColor: AppColors.danger),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok != true || !context.mounted) return false;
    ref.read(libraryProvider.notifier).delete(item.id);
    _toast(context, '“${item.title}” was deleted.');
    return true;
  }

  static Future<void> showMenu(BuildContext context, WidgetRef ref, AudioItem item) {
    final local = ref.read(standaloneProvider);
    return showModalBottomSheet<void>(
      context: context,
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!local)
              ListTile(
                minTileHeight: 56,
                leading: const Icon(Icons.playlist_add_rounded),
                title: const Text('Add to a playlist'),
                onTap: () {
                  Navigator.pop(sheet);
                  addToPlaylist(context, ref, item);
                },
              ),
            if (!local && item.availability == Availability.notOnDevice)
              ListTile(
                minTileHeight: 56,
                leading: const Icon(Icons.download_rounded),
                title: const Text('Send to the box'),
                onTap: () {
                  Navigator.pop(sheet);
                  sendToBox(context, ref, item);
                },
              ),
            ListTile(
              minTileHeight: 56,
              leading: const Icon(Icons.delete_outline_rounded, color: AppColors.danger),
              title: const Text('Delete from library', style: TextStyle(color: AppColors.danger)),
              onTap: () {
                Navigator.pop(sheet);
                delete(context, ref, item);
              },
            ),
            const SizedBox(height: AppSpacing.s),
          ],
        ),
      ),
    );
  }
}

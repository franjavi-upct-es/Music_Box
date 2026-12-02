import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/router/app_router.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_tokens.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/controls.dart';
import '../../core/widgets/surfaces.dart';
import '../../data/stores.dart';
import '../../domain/library.dart';
import 'audio_actions.dart';
import 'library_widgets.dart';

/// Library overview (spec §2.3 screen 01): four categories and playlists.
class LibraryScreen extends ConsumerStatefulWidget {
  const LibraryScreen({super.key});

  @override
  ConsumerState<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends ConsumerState<LibraryScreen> {
  final _search = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _comingSoon(String what) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text('$what is planned for a later phase.')));

  Future<void> _showAddSheet() => showModalBottomSheet<void>(
    context: context,
    builder: (sheet) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            minTileHeight: 56,
            leading: const Icon(Icons.mic_rounded),
            title: const Text('Record a memory'),
            subtitle: const Text('A story or a voice, recorded on this phone'),
            onTap: () {
              Navigator.pop(sheet);
              context.push(AppRoutes.recordMemory);
            },
          ),
          for (final (icon, label, subtitle, category) in const [
            (Icons.upload_file_rounded, 'Upload an audio file', 'Songs or recordings saved on this phone', null),
            (
              Icons.radio_rounded,
              'Add a radio recording',
              'A programme or broadcast saved as a file',
              LibraryCategory.radio,
            ),
          ])
            ListTile(
              minTileHeight: 56,
              leading: Icon(icon),
              title: Text(label),
              subtitle: Text(subtitle),
              onTap: () {
                Navigator.pop(sheet);
                context.push(AppRoutes.uploadAudio(category));
              },
            ),
          const SizedBox(height: AppSpacing.s),
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final items = ref.watch(libraryProvider);
    final playlists = ref.watch(playlistsProvider);
    final q = _query.trim().toLowerCase();
    final results = q.isEmpty
        ? const <AudioItem>[]
        : items.where((i) => i.title.toLowerCase().contains(q) || i.artist.toLowerCase().contains(q)).toList();

    Duration total(Playlist p) =>
        items.where((i) => p.itemIds.contains(i.id)).fold(Duration.zero, (a, i) => a + i.duration);

    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(AppSpacing.page, AppSpacing.xl, AppSpacing.page, AppSpacing.xxl),
          children: [
            Row(
              children: [
                Expanded(
                  child: Semantics(header: true, child: Text('Library', style: context.text.headlineLarge)),
                ),
                CircleIconButton(
                  icon: Icons.add_rounded,
                  tooltip: 'Add content',
                  filled: true,
                  onPressed: _showAddSheet,
                ),
              ],
            ),
            const SizedBox(height: 18),
            TextField(
              controller: _search,
              onChanged: (v) => setState(() => _query = v),
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: 'Songs, artists, memories…',
                prefixIcon: const Icon(Icons.search_rounded, color: AppColors.muted),
                suffixIcon: _query.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'Clear search',
                        icon: const Icon(Icons.close_rounded),
                        onPressed: () => setState(() {
                          _search.clear();
                          _query = '';
                        }),
                      ),
                border: const OutlineInputBorder(borderRadius: BorderRadius.all(Radius.circular(14))),
              ),
            ),
            const SizedBox(height: 18),
            if (q.isNotEmpty) ...[
              SectionHeader(
                title: results.isEmpty
                    ? 'No results'
                    : '${results.length} ${results.length == 1 ? 'result' : 'results'}',
              ),
              if (results.isEmpty)
                InfoNote(text: 'Nothing matches “${_query.trim()}”. Try a song title or an artist.')
              else
                for (final (i, item) in results.indexed)
                  TrackTile(
                    item: item,
                    index: i,
                    onTap: () => context.go(AppRoutes.audio(item.category, item.id)),
                    onMore: () => AudioActions.showMenu(context, ref, item),
                  ),
            ] else ...[
              const SectionHeader(title: 'Categories'),
              const SizedBox(height: AppSpacing.xs),
              // Two rows of two tiles. IntrinsicHeight lets tiles grow with the
              // user's text size instead of clipping (large-text accessibility).
              for (final row in const [
                [LibraryCategory.music, LibraryCategory.radio],
                [LibraryCategory.memories, LibraryCategory.wellbeing],
              ]) ...[
                IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final (i, c) in row.indexed) ...[
                        if (i > 0) const SizedBox(width: AppSpacing.m),
                        Expanded(
                          child: CategoryTile(
                            category: c,
                            items: items.where((it) => it.category == c).toList(),
                            onTap: () => context.go(AppRoutes.category(c)),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: AppSpacing.m),
              ],
              const SizedBox(height: AppSpacing.xl),
              SectionHeader(
                title: 'Playlists',
                actionLabel: 'New playlist',
                onAction: () => _comingSoon('Creating playlists'),
              ),
              const SizedBox(height: AppSpacing.xs),
              CardList(
                children: [for (final p in playlists) PlaylistTile(playlist: p, totalDuration: total(p))],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

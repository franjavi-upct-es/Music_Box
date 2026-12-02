import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/router/app_router.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_tokens.dart';
import '../../core/theme/app_typography.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/controls.dart';
import '../../core/widgets/device_status_card.dart';
import '../../core/widgets/fit_text.dart';
import '../../core/widgets/surfaces.dart';
import '../../data/stores.dart';
import '../../domain/library.dart';
import 'audio_actions.dart';
import 'library_widgets.dart';

enum _Filter { all, onBox, notOnBox }

/// Category detail (spec §2.3 screen 02).
class CategoryScreen extends ConsumerStatefulWidget {
  const CategoryScreen({super.key, required this.category});

  final LibraryCategory category;

  @override
  ConsumerState<CategoryScreen> createState() => _CategoryScreenState();
}

class _CategoryScreenState extends ConsumerState<CategoryScreen> {
  _Filter _filter = _Filter.all;

  @override
  Widget build(BuildContext context) {
    final c = widget.category;
    final all = ref.watch(libraryProvider).where((i) => i.category == c).toList();
    final onBox = all.where((i) => i.isOnDevice).length;
    final total = all.fold(Duration.zero, (a, i) => a + i.duration);
    final shown = switch (_filter) {
      _Filter.all => all,
      _Filter.onBox => all.where((i) => i.isOnDevice).toList(),
      _Filter.notOnBox => all.where((i) => !i.isOnDevice).toList(),
    };

    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(AppSpacing.page, AppSpacing.l, AppSpacing.page, AppSpacing.xxl),
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: BackLink(label: 'Library', onPressed: () => context.go(AppRoutes.library)),
            ),
            const SizedBox(height: AppSpacing.s),
            Container(
              padding: const EdgeInsets.all(AppSpacing.l),
              decoration: BoxDecoration(color: c.tint, borderRadius: AppRadius.hero),
              child: Row(
                children: [
                  IconTile(
                    icon: c.icon,
                    background: c == LibraryCategory.music ? AppColors.accent : c.ink,
                    foreground: Colors.white,
                    size: 84,
                    iconSize: 40,
                    radius: 18,
                  ),
                  const SizedBox(width: AppSpacing.l),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Semantics(
                          header: true,
                          // Multi-word names wrap; a single word ("Memories")
                          // shrinks instead of breaking on narrow phones.
                          child: c.label.contains(' ')
                              ? Text(c.label, style: context.text.headlineMedium)
                              : FitText(c.label, style: context.text.headlineMedium),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          '${all.length} ${c.itemNoun} · ${Fmt.longDuration(total)}',
                          style: context.text.bodyMedium?.copyWith(fontSize: 14, color: AppColors.categoryText),
                        ),
                        const SizedBox(height: 10),
                        StorageBar(
                          ratio: all.isEmpty ? 0 : onBox / all.length,
                          track: AppColors.surfaceWarm,
                          fill: AppColors.pine,
                        ),
                        const SizedBox(height: 6),
                        Text(
                          onBox == all.length ? 'All on the box' : '$onBox on the box · ${all.length - onBox} waiting',
                          style: context.text.bodySmall?.copyWith(color: AppColors.categoryText),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            if (c == LibraryCategory.memories) ...[
              const SizedBox(height: AppSpacing.l),
              FilledButton.icon(
                onPressed: () => context.push(AppRoutes.recordMemory),
                icon: const Icon(Icons.mic_rounded),
                label: const Text('Record a memory'),
              ),
            ],
            const SizedBox(height: AppSpacing.l),
            FilterPills<_Filter>(
              semanticLabel: 'Filter ${c.label}',
              options: const [
                (_Filter.all, 'All'),
                (_Filter.onBox, 'On the box'),
                (_Filter.notOnBox, 'Not on box yet'),
              ],
              selected: _filter,
              onSelected: (f) => setState(() => _filter = f),
            ),
            const SizedBox(height: AppSpacing.s),
            if (shown.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: AppSpacing.l),
                child: InfoNote(
                  text: _filter == _Filter.notOnBox
                      ? 'Everything in ${c.label} is already on the box.'
                      : c == LibraryCategory.memories && all.isEmpty
                      ? 'No memories yet. Record a story, a song or a voice they love.'
                      : 'Nothing here yet.',
                  icon: Icons.check_circle_outline_rounded,
                ),
              )
            else
              for (final (i, item) in shown.indexed) ...[
                TrackTile(
                  item: item,
                  index: all.indexOf(item),
                  onTap: () => context.go(AppRoutes.audio(c, item.id)),
                  onMore: () => AudioActions.showMenu(context, ref, item),
                ),
                if (i < shown.length - 1) const Divider(color: AppColors.border),
              ],
          ],
        ),
      ),
    );
  }
}

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/router/app_router.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_tokens.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/controls.dart';
import '../../core/widgets/surfaces.dart';
import '../../data/backend/backend.dart';
import '../../data/box_store.dart';
import '../../data/nfc/phone_nfc.dart';
import '../../data/stores.dart';
import '../../domain/box.dart';
import '../../domain/library.dart';
import '../../domain/message.dart';

/// NFC card management (spec §2.7 screen 02 + flow B).
class NfcCardsScreen extends ConsumerWidget {
  const NfcCardsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cards = ref.watch(nfcCardsProvider);
    final local = ref.watch(standaloneProvider);
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(AppSpacing.page, AppSpacing.l, AppSpacing.page, AppSpacing.xxl),
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: BackLink(label: 'Device', onPressed: () => context.go(AppRoutes.device)),
            ),
            const SizedBox(height: AppSpacing.s),
            Semantics(header: true, child: Text('NFC cards', style: context.text.headlineMedium)),
            const SizedBox(height: AppSpacing.l),
            Material(
              color: AppColors.surfaceWarm,
              shape: const RoundedRectangleBorder(
                borderRadius: AppRadius.card,
                side: BorderSide(color: AppColors.dashed, width: 1.5),
              ),
              child: InkWell(
                borderRadius: AppRadius.card,
                onTap: () => CardActions.register(context, ref),
                child: Padding(
                  padding: const EdgeInsets.all(AppSpacing.l),
                  child: Row(
                    children: [
                      const IconTile(
                        icon: Icons.add_rounded,
                        background: AppColors.accent,
                        foreground: Colors.white,
                        iconSize: 22,
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Register a new card', style: context.text.labelMedium),
                            const SizedBox(height: 2),
                            Text(
                              local ? 'Read the card with this phone.' : 'Read it with this phone or with the box.',
                              style: context.text.bodySmall,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: AppSpacing.m),
            InfoNote(
              icon: Icons.nfc_rounded,
              text: local
                  ? 'Cards and their assignments are saved on this phone. Box playback requires cloud sync.'
                  : 'Direct cards play one thing. Category cards open a list that is browsed with the dial.',
            ),
            const SizedBox(height: AppSpacing.m),
            CardList(children: [for (final c in cards) _CardRow(card: c)]),
          ],
        ),
      ),
    );
  }
}

class _CardRow extends ConsumerWidget {
  const _CardRow({required this.card});

  final NfcCard card;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = card;
    final (chip, chipBg, chipFg) = !c.isLinked
        ? ('Not linked', AppColors.amberSoft, AppColors.amberInk)
        : (
            c.mode.label,
            c.mode == CardMode.category ? AppColors.accentSoft : AppColors.neutralChip,
            c.mode == CardMode.category ? AppColors.accentPressed : AppColors.inkSoft,
          );
    final meta = !c.isActive
        ? 'Turned off · the box ignores it'
        : (c.isLinked ? c.contentSummary : 'No content yet · tap to assign');
    return Padding(
      padding: const EdgeInsets.only(right: AppSpacing.s),
      child: Row(
        children: [
          Expanded(
            child: InkWell(
              onTap: () => CardActions.manage(context, ref, c),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(AppSpacing.cardInset, AppSpacing.m, AppSpacing.s, AppSpacing.m),
                child: Row(
                  children: [
                    ExcludeSemantics(
                      child: Opacity(
                        opacity: c.isActive ? 1 : 0.45,
                        child: Container(
                          width: 50,
                          height: 34,
                          decoration: BoxDecoration(
                            color: Color(c.colorValue),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(color: const Color(0x242A211C)),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.m),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Wrap(
                            spacing: 6,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(c.name, style: context.text.labelMedium),
                              Pill(label: chip, background: chipBg, foreground: chipFg, fontSize: 11),
                            ],
                          ),
                          const SizedBox(height: 2),
                          Text(
                            meta,
                            maxLines: 4,
                            overflow: TextOverflow.ellipsis,
                            style: context.text.bodySmall?.copyWith(
                              color: c.isLinked || !c.isActive ? AppColors.muted : AppColors.amberInk,
                              fontWeight: c.isLinked || !c.isActive ? FontWeight.w400 : FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Semantics(
            label: '${c.name} active',
            child: Switch(value: c.isActive, onChanged: (_) => ref.read(nfcCardsProvider.notifier).toggle(c.id)),
          ),
        ],
      ),
    );
  }
}

/// Card flows shared with other screens (e.g. "Link to an NFC card" in Library).
abstract final class CardActions {
  static void _toast(BuildContext context, String t) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(t)));

  /// Flow B: read the card's UID (with the phone or the box), then link content.
  static Future<void> register(BuildContext context, WidgetRef ref) async {
    final phone = await ref.read(phoneNfcReaderProvider).state();
    if (!context.mounted) return;
    if (ref.read(standaloneProvider)) {
      if (phone.message case final message?) {
        _toast(context, message);
      } else {
        await _registerOnPhone(context, ref);
      }
      return;
    }
    if (phone == PhoneNfcState.unsupported) return _registerOnBox(context, ref);
    final boxOnline = ref.read(currentDeviceProvider).isOnline;
    final usePhone = await showModalBottomSheet<bool>(
      context: context,
      builder: (sheet) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(AppSpacing.page, AppSpacing.m, AppSpacing.page, AppSpacing.xxl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Semantics(header: true, child: Text('How do you want to read it?', style: sheet.text.titleLarge)),
              const SizedBox(height: AppSpacing.l),
              SelectableCard(
                selected: false,
                leading: const Icon(Icons.smartphone_rounded),
                title: 'Tap it on this phone',
                subtitle: phone.message ?? 'Quickest. Works even when the box is offline.',
                onTap: phone == PhoneNfcState.ready ? () => Navigator.pop(sheet, true) : () {},
              ),
              const SizedBox(height: AppSpacing.m),
              SelectableCard(
                selected: false,
                leading: const Icon(Icons.nfc_rounded),
                title: 'Place it on the box',
                subtitle: boxOnline
                    ? 'The box beeps when it reads the card.'
                    : 'The box is offline, so it can’t report the card right now.',
                onTap: () => Navigator.pop(sheet, false),
              ),
            ],
          ),
        ),
      ),
    );
    if (usePhone == null || !context.mounted) return;
    return usePhone ? _registerOnPhone(context, ref) : _registerOnBox(context, ref);
  }

  /// Reads the UID with the phone's own NFC reader.
  static Future<void> _registerOnPhone(BuildContext context, WidgetRef ref) async {
    final reader = ref.read(phoneNfcReaderProvider);
    final isIos = Theme.of(context).platform == TargetPlatform.iOS;
    final result = await showModalBottomSheet<({String? value, Object? error})>(
      context: context,
      isDismissible: false,
      enableDrag: false,
      builder: (_) => _CardScanSheet<String>(
        read: reader.readUid,
        cancel: reader.cancel,
        title: isIos ? 'Hold the card near the top of your iPhone' : 'Hold the card against the back of your phone',
        description: 'Keep the card still until it’s read.',
        icon: Icons.contactless_rounded,
      ),
    );
    if (!context.mounted || result == null) return;
    if (result.error case final error?) {
      _toast(context, error.toString());
      return;
    }
    if (result.value case final uid?) {
      try {
        final card = await ref.read(nfcCardsProvider.notifier).registerFromPhone(uid);
        if (context.mounted) await assign(context, ref, card, justRegistered: true);
      } on Object catch (error) {
        if (context.mounted) _toast(context, error.toString());
      }
    }
  }

  /// Puts the box in registration mode and waits for it to report the card.
  static Future<void> _registerOnBox(BuildContext context, WidgetRef ref) async {
    if (!ref.read(currentDeviceProvider).isOnline) {
      _toast(context, 'Connect the box to Wi-Fi to register a card on it.');
      return;
    }
    final result = await showModalBottomSheet<({NfcCard? value, Object? error})>(
      context: context,
      isDismissible: false,
      enableDrag: false,
      builder: (_) => _CardScanSheet<NfcCard>(
        read: ref.read(nfcCardsProvider.notifier).registerNext,
        title: 'Place the card on top of the box',
        description: 'The box beeps when it reads the card.',
      ),
    );
    if (!context.mounted || result == null) return;
    if (result.error case final error?) _toast(context, error.toString());
    if (result.value case final card?) await assign(context, ref, card, justRegistered: true);
  }

  /// Chooses what a card plays: one item (direct) or a category (dial).
  static Future<void> assign(BuildContext context, WidgetRef ref, NfcCard card, {bool justRegistered = false}) async {
    final local = ref.read(standaloneProvider);
    final audio = local ? ref.read(libraryProvider) : const <AudioItem>[];
    final playlists = ref.read(playlistsProvider);
    final messages = ref
        .read(currentMessagesProvider)
        .where((m) => m.status == DeliveryStatus.delivered || m.status == DeliveryStatus.played)
        .take(3);
    final picked = await showModalBottomSheet<(CardMode, String?, LibraryCategory?)>(
      context: context,
      isScrollControlled: true,
      builder: (sheet) {
        Widget head(String t) => Padding(
          padding: const EdgeInsets.fromLTRB(AppSpacing.page, AppSpacing.m, AppSpacing.page, AppSpacing.xs),
          child: GroupLabel(t),
        );
        Widget item(IconData icon, String label, String sub, (CardMode, String?, LibraryCategory?) value) => ListTile(
          minTileHeight: 56,
          leading: Icon(icon),
          title: Text(label, style: sheet.text.labelMedium),
          subtitle: Text(sub, style: sheet.text.bodySmall),
          onTap: () => Navigator.pop(sheet, value),
        );
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(sheet).height * 0.8),
            child: ListView(
              shrinkWrap: true,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: AppSpacing.page),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (justRegistered) ...[
                        Row(
                          children: [
                            const Icon(Icons.check_circle_rounded, color: AppColors.pine, size: 18),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                'Card ${card.uid} read',
                                style: sheet.text.labelMedium?.copyWith(color: AppColors.pine),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                      ],
                      Text('What should “${card.name}” play?', style: sheet.text.titleMedium),
                    ],
                  ),
                ),
                head('Direct · plays one thing'),
                for (final track in audio)
                  item(Icons.music_note_rounded, track.title, track.artist, (CardMode.direct, track.title, null)),
                item(Icons.mic_rounded, 'Family messages', 'Newest first', (
                  CardMode.direct,
                  'Family messages, newest first',
                  null,
                )),
                for (final p in playlists)
                  item(Icons.queue_music_rounded, p.name, 'Playlist · ${p.itemCount} songs', (
                    CardMode.direct,
                    p.name,
                    null,
                  )),
                for (final m in messages)
                  item(Icons.record_voice_over_outlined, m.title, 'Message from ${m.senderName}', (
                    CardMode.direct,
                    m.title,
                    null,
                  )),
                head('Category · browse with the dial'),
                for (final c in LibraryCategory.values)
                  item(Icons.tune_rounded, c.label, 'Turn the dial to choose', (CardMode.category, null, c)),
                const SizedBox(height: AppSpacing.l),
              ],
            ),
          ),
        );
      },
    );
    if (picked == null || !context.mounted) return;
    final store = ref.read(nfcCardsProvider.notifier);
    if (picked.$1 == CardMode.direct) {
      store.linkDirect(card.id, picked.$2!);
    } else {
      store.linkCategory(card.id, picked.$3!);
    }
    _toast(
      context,
      local ? 'Card assignment saved on this phone.' : '“${card.name}” is ready. It syncs to the box automatically.',
    );
  }

  /// Links a library item or message to an existing card.
  static Future<void> linkItem(BuildContext context, WidgetRef ref, String label) async {
    final cards = ref.read(nfcCardsProvider).where((c) => c.isActive).toList();
    if (cards.isEmpty) {
      _toast(context, 'Register an NFC card first.');
      return;
    }
    final picked = await showModalBottomSheet<NfcCard>(
      context: context,
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(AppSpacing.page, 0, AppSpacing.page, AppSpacing.s),
              child: Text('Link “$label” to…', style: sheet.text.titleMedium),
            ),
            for (final c in cards)
              ListTile(
                minTileHeight: 56,
                leading: Container(
                  width: 36,
                  height: 24,
                  decoration: BoxDecoration(color: Color(c.colorValue), borderRadius: BorderRadius.circular(4)),
                ),
                title: Text(c.name, style: sheet.text.labelMedium),
                subtitle: Text(
                  c.isLinked ? 'Replaces: ${c.contentSummary}' : 'No content yet',
                  style: sheet.text.bodySmall,
                ),
                onTap: () => Navigator.pop(sheet, c),
              ),
            const SizedBox(height: AppSpacing.s),
          ],
        ),
      ),
    );
    if (picked == null || !context.mounted) return;
    ref.read(nfcCardsProvider.notifier).linkDirect(picked.id, label);
    _toast(
      context,
      ref.read(standaloneProvider)
          ? 'Card assignment saved on this phone.'
          : '“$label” now plays with the “${picked.name}” card.',
    );
  }

  static Future<void> manage(BuildContext context, WidgetRef ref, NfcCard card) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(AppSpacing.page, 0, AppSpacing.page, AppSpacing.s),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(card.name, style: sheet.text.titleLarge),
                  Text('Card ${card.uid} · ${card.contentSummary}', style: sheet.text.bodySmall),
                ],
              ),
            ),
            ListTile(
              minTileHeight: 56,
              leading: const Icon(Icons.library_music_outlined),
              title: const Text('Change what it plays'),
              onTap: () => Navigator.pop(sheet, 'assign'),
            ),
            ListTile(
              minTileHeight: 56,
              leading: const Icon(Icons.edit_outlined),
              title: const Text('Rename'),
              onTap: () => Navigator.pop(sheet, 'rename'),
            ),
            if (card.isLinked)
              ListTile(
                minTileHeight: 56,
                leading: const Icon(Icons.link_off_rounded),
                title: const Text('Remove its content'),
                onTap: () => Navigator.pop(sheet, 'unlink'),
              ),
            ListTile(
              minTileHeight: 56,
              leading: const Icon(Icons.delete_outline_rounded, color: AppColors.danger),
              title: const Text('Forget this card', style: TextStyle(color: AppColors.danger)),
              onTap: () => Navigator.pop(sheet, 'remove'),
            ),
            const SizedBox(height: AppSpacing.s),
          ],
        ),
      ),
    );
    if (!context.mounted) return;
    final store = ref.read(nfcCardsProvider.notifier);
    switch (action) {
      case 'assign':
        await assign(context, ref, card);
      case 'rename':
        final name = await _askName(context, card.name);
        if (name != null && name.trim().isNotEmpty) store.rename(card.id, name);
      case 'unlink':
        store.unlink(card.id);
        _toast(context, '“${card.name}” has no content now.');
      case 'remove':
        store.remove(card.id);
        _toast(context, '“${card.name}” was forgotten. The box will ignore it.');
    }
  }

  static Future<String?> _askName(BuildContext context, String current) {
    final ctrl = TextEditingController(text: current);
    return showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('Rename card'),
        content: TextField(controller: ctrl, autofocus: true, textCapitalization: TextCapitalization.sentences),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(d, ctrl.text), child: const Text('Save')),
        ],
      ),
    ).whenComplete(ctrl.dispose);
  }
}

class _CardScanSheet<T> extends StatefulWidget {
  const _CardScanSheet({required this.read, required this.title, required this.description, this.cancel, this.icon});

  final Future<T?> Function() read;
  final Future<void> Function()? cancel;
  final String title;
  final String description;
  final IconData? icon;

  @override
  State<_CardScanSheet<T>> createState() => _CardScanSheetState<T>();
}

class _CardScanSheetState<T> extends State<_CardScanSheet<T>> {
  bool _reading = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_read());
    });
  }

  Future<void> _read() async {
    _reading = true;
    T? value;
    Object? error;
    try {
      value = await widget.read();
    } on Object catch (failure) {
      error = failure;
    }
    _reading = false;
    if (mounted && ModalRoute.of(context)?.isCurrent == true) {
      Navigator.pop(context, (value: value, error: error));
    }
  }

  @override
  void dispose() {
    if (_reading) unawaited(widget.cancel?.call());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SafeArea(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(AppSpacing.page, AppSpacing.m, AppSpacing.page, AppSpacing.xl),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: switch (widget.icon) {
              final icon? => Icon(icon, size: 48, color: AppColors.accent),
              null => const SizedBox.square(dimension: 40, child: CircularProgressIndicator()),
            },
          ),
          const SizedBox(height: AppSpacing.l),
          Text(widget.title, textAlign: TextAlign.center, style: context.text.titleLarge),
          const SizedBox(height: AppSpacing.s),
          Text(widget.description, textAlign: TextAlign.center, style: context.text.bodyMedium),
          if (widget.cancel case final cancel?) ...[
            const SizedBox(height: AppSpacing.l),
            TextButton(onPressed: cancel, child: const Text('Cancel')),
          ],
        ],
      ),
    ),
  );
}

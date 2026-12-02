import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/audio/preview_player.dart';

/// Adds phone playback to a screen: [position], [isPlaying] and
/// [togglePlayback]. The source is resolved on the first play.
mixin PreviewPlayback<T extends ConsumerStatefulWidget> on ConsumerState<T> {
  PreviewPlayer? _player;
  final _subs = <StreamSubscription<Object>>[];
  Duration position = Duration.zero;
  bool isPlaying = false;
  bool _loaded = false;

  Future<void> togglePlayback({
    required Duration length,
    String? filePath,
    Future<String?> Function()? resolveUrl,
  }) async {
    final player = _player ??= _create();
    try {
      if (isPlaying) {
        await player.pause();
        return;
      }
      if (!_loaded) {
        final url = filePath == null ? await resolveUrl?.call() : null;
        if (!mounted) return;
        await player.load(filePath: filePath, url: url, fallbackLength: length);
        _loaded = true;
      }
      if (mounted) await player.play();
    } on Object {
      _loaded = false;
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('This recording couldn’t be played.')));
      }
    }
  }

  PreviewPlayer _create() {
    final p = ref.read(previewPlayerFactoryProvider)();
    _subs
      ..add(p.position.listen((d) => mounted ? setState(() => position = d) : null))
      ..add(p.playing.listen((v) => mounted ? setState(() => isPlaying = v) : null));
    return p;
  }

  @override
  void dispose() {
    for (final s in _subs) {
      s.cancel();
    }
    _player?.dispose();
    super.dispose();
  }
}

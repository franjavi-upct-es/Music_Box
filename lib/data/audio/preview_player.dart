// Playback on the phone (never on the box): the message you just recorded,
// or a library item streamed from Storage with a signed URL.

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:just_audio/just_audio.dart';

import 'audio_capture.dart';
import '../backend/backend.dart';

abstract class PreviewPlayer {
  /// Loads a local recording or a URL.
  Future<void> load({String? filePath, String? url, required Duration fallbackLength});
  Future<void> play();
  Future<void> pause();
  Stream<Duration> get position;
  Stream<bool> get playing;
  Duration get length;
  Future<void> dispose();
}

class JustAudioPreviewPlayer implements PreviewPlayer {
  final _player = AudioPlayer();
  Duration _length = Duration.zero;

  @override
  Future<void> load({String? filePath, String? url, required Duration fallbackLength}) async {
    _length = fallbackLength;
    if (filePath == null && url == null) {
      throw const BackendException('This recording is unavailable.');
    }
    final d = filePath != null && !filePath.startsWith('blob:')
        ? await _player.setFilePath(filePath)
        : await _player.setUrl(filePath ?? url!);
    _length = d ?? fallbackLength;
  }

  @override
  Future<void> play() async {
    if (_player.processingState == ProcessingState.completed) await _player.seek(Duration.zero);
    await _player.play();
  }

  @override
  Future<void> pause() => _player.pause();

  @override
  Stream<Duration> get position => _player.positionStream;

  @override
  Stream<bool> get playing =>
      _player.playerStateStream.map((s) => s.playing && s.processingState != ProcessingState.completed);

  @override
  Duration get length => _length;

  @override
  Future<void> dispose() => _player.dispose();
}

/// Timer-based stand-in with the same behaviour (tests).
class FakePreviewPlayer implements PreviewPlayer {
  final _position = StreamController<Duration>.broadcast();
  final _playing = StreamController<bool>.broadcast();
  Duration _length = Duration.zero;
  Duration _at = Duration.zero;
  Timer? _timer;

  @override
  Future<void> load({String? filePath, String? url, required Duration fallbackLength}) async =>
      _length = fallbackLength;

  @override
  Future<void> play() async {
    if (_at >= _length) _at = Duration.zero;
    _playing.add(true);
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(milliseconds: 250), (t) {
      _at += const Duration(milliseconds: 250);
      if (_at >= _length) {
        _at = _length;
        t.cancel();
        _playing.add(false);
      }
      _position.add(_at);
    });
  }

  @override
  Future<void> pause() async {
    _timer?.cancel();
    _playing.add(false);
  }

  @override
  Stream<Duration> get position => _position.stream;
  @override
  Stream<bool> get playing => _playing.stream;
  @override
  Duration get length => _length;

  @override
  Future<void> dispose() async {
    _timer?.cancel();
    await _position.close();
    await _playing.close();
  }
}

final previewPlayerFactoryProvider = Provider<PreviewPlayer Function()>(
  (ref) => ref.watch(useRealHardwareProvider) ? JustAudioPreviewPlayer.new : FakePreviewPlayer.new,
);

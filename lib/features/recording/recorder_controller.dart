import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/audio/audio_capture.dart';

enum RecorderStatus { idle, recording, paused }

/// A finished recording: its length and where the audio was saved
/// (null when the capture produces no file, e.g. the simulated microphone).
typedef RecordedAudio = ({Duration duration, String? path});

@immutable
class RecorderState {
  const RecorderState({
    this.status = RecorderStatus.idle,
    this.elapsed = Duration.zero,
    this.levels = const [],
    this.permissionDenied = false,
    this.limit = RecorderController.messageLimit,
  });

  final RecorderStatus status;
  final Duration elapsed;

  /// The most recent input levels (0–1), one every [RecorderController.tick].
  final List<double> levels;

  /// The person refused microphone access.
  final bool permissionDenied;

  /// Longest recording allowed; recording pauses when it is reached.
  final Duration limit;

  bool get atLimit => elapsed >= limit;

  RecorderState copyWith({RecorderStatus? status, Duration? elapsed, List<double>? levels}) => RecorderState(
    status: status ?? this.status,
    elapsed: elapsed ?? this.elapsed,
    levels: levels ?? this.levels,
    permissionDenied: permissionDenied,
    limit: limit,
  );
}

/// Drives the recording screens (messages and memories). The microphone
/// itself is an [AudioCapture] (simulated by widget tests).
class RecorderController extends Notifier<RecorderState> {
  /// Family messages are short notes.
  static const messageLimit = Duration(minutes: 5);

  /// Memories are stories told in full (about 14 MB at the capture bitrate,
  /// well under the library's 50 MB limit).
  static const memoryLimit = Duration(minutes: 30);

  static const tick = Duration(milliseconds: 100);

  /// Only the newest levels are drawn; older ones are dropped so long
  /// recordings don't grow the state without bound.
  static const _keptLevels = 400;

  AudioCapture? _capture;
  StreamSubscription<double>? _levels;
  Timer? _timer;
  double _level = 0.1;
  Duration _limit = messageLimit;

  @override
  RecorderState build() {
    ref.onDispose(_teardown);
    return const RecorderState();
  }

  /// Starts (or restarts) a recording from zero. [limit] defaults to the
  /// one of the previous start.
  Future<void> start({Duration? limit}) async {
    _limit = limit ?? _limit;
    await _teardown();
    final capture = _capture = ref.read(audioCaptureFactoryProvider)();
    if (!await capture.ensurePermission()) {
      if (ref.mounted) state = RecorderState(permissionDenied: true, limit: _limit);
      return;
    }
    if (!ref.mounted) return;
    await capture.start();
    _levels = capture.levels.listen((l) => _level = l);
    if (!ref.mounted) return;
    state = RecorderState(status: RecorderStatus.recording, limit: _limit);
    _run();
  }

  Future<void> pause() async {
    if (state.status != RecorderStatus.recording) return;
    _timer?.cancel();
    state = state.copyWith(status: RecorderStatus.paused);
    await _capture?.pause();
  }

  Future<void> resume() async {
    if (state.status != RecorderStatus.paused || state.atLimit) return;
    await _capture?.resume();
    if (!ref.mounted) return;
    state = state.copyWith(status: RecorderStatus.recording);
    _run();
  }

  /// Stops and returns the length and where the audio was saved.
  Future<RecordedAudio> stop() async {
    _timer?.cancel();
    final duration = state.elapsed;
    final path = await _capture?.stop();
    if (ref.mounted) state = state.copyWith(status: RecorderStatus.idle);
    return (duration: duration, path: path);
  }

  void _run() {
    _timer?.cancel();
    _timer = Timer.periodic(tick, (_) {
      final elapsed = state.elapsed + tick;
      final levels = [...state.levels, _level];
      state = state.copyWith(
        elapsed: elapsed,
        levels: levels.length > _keptLevels ? levels.sublist(levels.length - _keptLevels) : levels,
      );
      if (state.atLimit) pause();
    });
  }

  Future<void> _teardown() async {
    _timer?.cancel();
    await _levels?.cancel();
    final c = _capture;
    _capture = null;
    await c?.dispose();
  }
}

final recorderProvider = NotifierProvider.autoDispose<RecorderController, RecorderState>(RecorderController.new);

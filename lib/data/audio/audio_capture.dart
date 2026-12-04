// Microphone access for recording messages and memories. The real
// implementation uses the `record` package (AAC in .m4a on phones, Opus on
// the web, repackaged as Ogg before upload: recording_format.dart); the fake
// one simulates input levels for tests.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

import '../backend/backend.dart';

abstract class AudioCapture {
  /// Asks for microphone permission if needed. False when refused.
  Future<bool> ensurePermission();
  Future<void> start();
  Future<void> pause();
  Future<void> resume();

  /// Stops and returns where the recording is (file path or blob URL).
  Future<String?> stop();

  /// Input level 0–1, about ten times per second while recording.
  Stream<double> get levels;
  Future<void> dispose();
}

class MicAudioCapture implements AudioCapture {
  MicAudioCapture({this.keepOnDevice = false});

  final bool keepOnDevice;
  final _recorder = AudioRecorder();

  @override
  Future<bool> ensurePermission() => _recorder.hasPermission();

  @override
  Future<void> start() async {
    final config = RecordConfig(
      encoder: kIsWeb ? AudioEncoder.opus : AudioEncoder.aacLc,
      bitRate: 64000, // voice: small files, still clear on the box speaker
      sampleRate: 44100,
      numChannels: 1,
    );
    var path = '';
    if (!kIsWeb) {
      final dir = await (keepOnDevice ? getApplicationSupportDirectory() : getTemporaryDirectory());
      path = '${dir.path}/recording_${DateTime.now().millisecondsSinceEpoch}.m4a';
    }
    await _recorder.start(config, path: path);
  }

  @override
  Future<void> pause() => _recorder.pause();
  @override
  Future<void> resume() => _recorder.resume();
  @override
  Future<String?> stop() => _recorder.stop();

  /// dBFS (−160…0) mapped so normal speech (~−30…−5 dB) fills the waveform.
  @override
  Stream<double> get levels => _recorder
      .onAmplitudeChanged(const Duration(milliseconds: 100))
      .map((a) => ((a.current + 50) / 50).clamp(0.0, 1.0).toDouble());

  @override
  Future<void> dispose() => _recorder.dispose();
}

class FakeAudioCapture implements AudioCapture {
  final _rng = math.Random(7);
  final _out = StreamController<double>.broadcast();
  Timer? _timer;
  double _last = 0.3;

  @override
  Future<bool> ensurePermission() async => true;

  @override
  Future<void> start() async => _run();
  @override
  Future<void> pause() async => _timer?.cancel();
  @override
  Future<void> resume() async => _run();

  @override
  Future<String?> stop() async {
    _timer?.cancel();
    return null;
  }

  @override
  Stream<double> get levels => _out.stream;

  void _run() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(milliseconds: 100), (_) {
      _last = _last * 0.45 + (0.2 + _rng.nextDouble() * 0.8) * 0.55;
      _out.add(_last);
    });
  }

  @override
  Future<void> dispose() async {
    _timer?.cancel();
    await _out.close();
  }
}

final useRealHardwareProvider = Provider<bool>((ref) => !ref.watch(useSampleDataProvider));

final audioCaptureFactoryProvider = Provider<AudioCapture Function()>((ref) {
  final keepOnDevice = ref.watch(standaloneProvider);
  return ref.watch(useRealHardwareProvider) ? () => MicAudioCapture(keepOnDevice: keepOnDevice) : FakeAudioCapture.new;
});

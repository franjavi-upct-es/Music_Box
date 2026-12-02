// Choosing an audio file on the phone and reading how long it is.

import 'dart:async';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:just_audio/just_audio.dart';

import 'audio_capture.dart' show useRealHardwareProvider;
import 'picked_audio.dart';

abstract class AudioFilePicker {
  /// Opens the system file picker. Returns null if nothing was chosen.
  Future<PickedAudio?> pick();
}

class SystemAudioFilePicker implements AudioFilePicker {
  @override
  Future<PickedAudio?> pick() async {
    // `custom` uses the document picker everywhere (Files on iOS, the storage
    // picker on Android): no media-library permission is needed.
    final f = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: supportedAudioTypes.keys.toList(),
      dialogTitle: 'Choose an audio file',
    );
    if (f == null) return null;
    final size = f.lengthSync() ?? await f.length() ?? 0;
    return PickedAudio(name: f.name, sizeBytes: size, readBytes: f.readAsBytes, localPath: f.path, uri: f.uri);
  }
}

/// Demo mode and tests: "chooses" a family recording.
class FakeAudioFilePicker implements AudioFilePicker {
  FakeAudioFilePicker({this.next});

  /// What the next pick returns; a sample recording when null.
  PickedAudio? next;
  bool cancel = false;

  static final sample = PickedAudio(
    name: 'Grandad Luis - Accordion at the fiesta (1978).m4a',
    sizeBytes: 3 * 1024 * 1024 + 420 * 1024,
    readBytes: () async => Uint8List(16),
  );

  @override
  Future<PickedAudio?> pick() async {
    await Future<void>.delayed(const Duration(milliseconds: 150));
    return cancel ? null : (next ?? sample);
  }
}

abstract class AudioProbe {
  /// How long the file plays, or null if it can't be decoded.
  Future<Duration?> duration(PickedAudio file);
}

class JustAudioProbe implements AudioProbe {
  @override
  Future<Duration?> duration(PickedAudio file) async {
    final player = AudioPlayer();
    try {
      final load = file.localPath != null
          ? player.setFilePath(file.localPath!)
          : file.uri != null
          ? player.setUrl(file.uri.toString())
          : Future<Duration?>.value();
      final d = await load.timeout(const Duration(seconds: 15));
      return d == null || d <= Duration.zero ? null : d;
    } on Object {
      return null;
    } finally {
      unawaited(player.dispose());
    }
  }
}

class FakeAudioProbe implements AudioProbe {
  FakeAudioProbe([this.result = const Duration(minutes: 3, seconds: 12)]);
  Duration? result;

  @override
  Future<Duration?> duration(PickedAudio file) async => result;
}

final audioFilePickerProvider = Provider<AudioFilePicker>(
  (ref) => ref.watch(useRealHardwareProvider) ? SystemAudioFilePicker() : FakeAudioFilePicker(),
);

final audioProbeProvider = Provider<AudioProbe>(
  (ref) => ref.watch(useRealHardwareProvider) ? JustAudioProbe() : FakeAudioProbe(),
);

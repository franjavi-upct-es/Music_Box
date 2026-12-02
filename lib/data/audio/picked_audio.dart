// An audio file chosen on the phone, before it is uploaded to the library.

import 'package:flutter/foundation.dart';

/// Formats the box can decode. Keys are file extensions (lower case).
const supportedAudioTypes = <String, String>{
  'mp3': 'audio/mpeg',
  'm4a': 'audio/mp4',
  'aac': 'audio/aac',
  'wav': 'audio/wav',
  'ogg': 'audio/ogg',
  'oga': 'audio/ogg',
  'opus': 'audio/ogg',
  'flac': 'audio/flac',
};

/// Same limit as the Storage bucket (supabase/migrations/…05).
const maxUploadBytes = 50 * 1024 * 1024;

/// Longest file accepted (long radio programmes or audiobook chapters).
const maxUploadDuration = Duration(hours: 2);

@immutable
class PickedAudio {
  const PickedAudio({required this.name, required this.sizeBytes, required this.readBytes, this.localPath, this.uri});

  /// File name including the extension, e.g. `Moon River.mp3`.
  final String name;
  final int sizeBytes;

  /// Reads the whole file (done once, right before uploading).
  final Future<Uint8List> Function() readBytes;

  /// Local path when the platform gives one (used to read the duration).
  final String? localPath;

  /// Where the platform keeps the file (a blob URL on the web).
  final Uri? uri;

  String get extension {
    final dot = name.lastIndexOf('.');
    return dot < 0 ? '' : name.substring(dot + 1).toLowerCase();
  }

  String? get contentType => supportedAudioTypes[extension];

  String get sizeLabel {
    final mb = sizeBytes / (1024 * 1024);
    return mb >= 1 ? '${mb.toStringAsFixed(mb >= 10 ? 0 : 1)} MB' : '${(sizeBytes / 1024).ceil()} KB';
  }

  /// Why this file can't be uploaded, or null if it's fine.
  String? get problem {
    if (contentType == null) return 'This type of file can’t be played on the box. Use MP3, M4A, WAV, OGG or FLAC.';
    if (sizeBytes <= 0) return 'This file is empty.';
    if (sizeBytes > maxUploadBytes) return 'This file is $sizeLabel. The limit is 50 MB.';
    return null;
  }

  /// A starting title and artist from the file name:
  /// "Andy Williams - Moon River (1962).mp3" → ("Moon River", "Andy Williams", 1962).
  ({String title, String artist, int? year}) guessTags() {
    var base = name.contains('.') ? name.substring(0, name.lastIndexOf('.')) : name;
    base = base.replaceAll('_', ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
    base = base.replaceFirst(RegExp(r'^\d{1,3}\s*[-.]\s*'), ''); // track number "01 - "
    int? year;
    final y = RegExp(r'[\(\[]((?:18|19|20)\d{2})[\)\]]').firstMatch(base);
    if (y != null) {
      year = int.parse(y.group(1)!);
      base = base.replaceFirst(y.group(0)!, '').trim();
    }
    final parts = base.split(RegExp(r'\s+[-–—]\s+'));
    if (parts.length >= 2) {
      return (title: parts.sublist(1).join(' - ').trim(), artist: parts.first.trim(), year: year);
    }
    return (title: base, artist: '', year: year);
  }
}

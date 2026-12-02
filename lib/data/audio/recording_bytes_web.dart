import 'dart:typed_data';

import 'package:http/http.dart' as http;

/// `record` returns a blob: URL on the web; fetching it yields the audio.
Future<Uint8List> readRecording(String path) async => (await http.get(Uri.parse(path))).bodyBytes;

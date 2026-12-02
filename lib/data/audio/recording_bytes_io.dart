import 'dart:io';
import 'dart:typed_data';

Future<Uint8List> readRecording(String path) => File(path).readAsBytes();

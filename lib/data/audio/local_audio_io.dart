import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'picked_audio.dart';

Future<String> saveLocalAudio(String id, PickedAudio audio) async {
  final directory = await getApplicationSupportDirectory();
  final file = File('${directory.path}/$id.${audio.extension}');
  if (audio.localPath case final path?) {
    await File(path).copy(file.path);
  } else {
    await file.writeAsBytes(await audio.readBytes(), flush: true);
  }
  return file.path;
}

Future<void> deleteLocalAudio(String path) async {
  final file = File(path);
  if (await file.exists()) await file.delete();
}

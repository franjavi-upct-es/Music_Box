import '../backend/backend.dart';
import 'picked_audio.dart';

Future<String> saveLocalAudio(String id, PickedAudio audio) async =>
    throw const BackendException('Open the mobile app to save audio to your library.');

Future<void> deleteLocalAudio(String path) async {}

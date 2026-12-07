// A TEDS box on the LAN (arduino/TEDS_MusicBox, Wi-Fi firmware) for tests:
// the same endpoints, X-Box-Key check, status fields, busy rule, size limits
// and Box terminal replies, in memory. Use it through [withBox].

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:music_box/features/library/lan_music_box.dart';

const key = 'demo-key-123456';
const target = BoxTarget('192.168.1.105', key);

/// The firmware's LAN API (handleRemote* in TEDS_MusicBox.ino), in memory.
class FakeTedsBox {
  bool fsReady = true, audioReady = true, remoteBusy = false;
  int freeBytes = 1900 * 1024;
  static const maxUploadBytes = 2 * 1024 * 1024;

  /// The audio task clears remote_busy a little after a stop, not at once.
  int busyPollsAfterStop = 0;
  int _stopping = -1;

  Uint8List? stored;
  String? storedName;
  final requests = <String>[];
  final keys = <String?>[];

  /// Box terminal lines received (POST /api/command); false = firmware without the terminal (404).
  final commands = <String>[];
  bool hasTerminal = true;

  /// Extra URLs the phone may download from (cloud library files).
  final downloads = <String, List<int>>{};

  Future<http.Response> handle(http.Request r) async {
    final url = r.url.toString();
    if (downloads.containsKey(url)) return http.Response.bytes(downloads[url]!, 200);
    expect(r.url.scheme, 'http');
    expect(r.url.host, target.ip);
    expect(r.url.hasPort, isFalse, reason: 'the box serves on port 80');
    requests.add('${r.method} ${r.url.path}');
    keys.add(r.headers['X-Box-Key']);
    if (r.headers['X-Box-Key'] != key) {
      return http.Response('Set/check X-Box-Key in firmware (minimum 12 characters)', 401);
    }
    switch ('${r.method} ${r.url.path}') {
      case 'GET /api/music/status':
        if (_stopping >= 0 && _stopping-- == 0) remoteBusy = false;
        return http.Response(
          jsonEncode({
            'remote_busy': remoteBusy,
            'playing_id': remoteBusy ? 6 : 0,
            'voice_active': false,
            'decode_error': false,
            'fs_ready': fsReady,
            'audio_ready': audioReady,
            'free_bytes': freeBytes,
            'max_upload_bytes': maxUploadBytes,
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      case 'POST /api/music/stop':
        if (busyPollsAfterStop == 0) {
          remoteBusy = false;
        } else {
          _stopping = busyPollsAfterStop;
        }
        return http.Response('Music stop queued; voice reminder unaffected', 202);
      case 'POST /api/music/upload':
        if (!fsReady || !audioReady) return http.Response('Upload incomplete or audio unavailable', 503);
        if (remoteBusy) return http.Response('Stop the current MP3 first', 409);
        final (field, name, bytes) = _multipartFile(r);
        if (field != 'file') return http.Response('Upload incomplete or audio unavailable', 400);
        if (!name.toLowerCase().endsWith('.mp3')) return http.Response('MP3 only', 415);
        if (bytes.length > maxUploadBytes || bytes.length + 64 * 1024 > freeBytes) {
          return http.Response('Not enough flash space / file too large', 507);
        }
        stored = bytes;
        storedName = name;
        remoteBusy = true;
        return http.Response('MP3 saved; playback queued', 202);
      case 'POST /api/command' when hasTerminal:
        expect(r.headers['content-type'], startsWith('application/x-www-form-urlencoded'));
        final line = Uri.splitQueryString(r.body)['cmd'] ?? '';
        commands.add(line);
        return switch (line) {
          'led 1 2' => http.Response('LED1 + LED2 on, LED3 off (the mood knob waits until: led auto)', 200),
          'status' => http.Response(
            'Song: None | Reminder: no\nMotor: stopped | NFC cards: on\nLEDs: mood knob | Mood: NEUTRAL | Volume: 40%',
            200,
          ),
          _ => http.Response('Unknown command: type help for the list', 400),
        };
    }
    return http.Response('Not found', 404);
  }

  /// The one file part of a multipart/form-data body: (field, filename, bytes).
  static (String, String, Uint8List) _multipartFile(http.Request r) {
    final type = r.headers['content-type'] ?? '';
    expect(type, startsWith('multipart/form-data'));
    final boundary = '--${RegExp(r'boundary=(.+)$').firstMatch(type)!.group(1)!}';
    final body = latin1.decode(r.bodyBytes);
    final part = body.split(boundary)[1];
    final split = part.indexOf('\r\n\r\n');
    final head = part.substring(0, split);
    final content = part.substring(split + 4, part.length - 2); // drop the trailing \r\n
    final field = RegExp(r'name="([^"]*)"').firstMatch(head)!.group(1)!;
    final name = RegExp(r'filename="([^"]*)"').firstMatch(head)!.group(1)!;
    return (field, name, Uint8List.fromList(latin1.encode(content)));
  }
}

Future<T> withBox<T>(FakeTedsBox box, Future<T> Function() body) =>
    http.runWithClient(body, () => MockClient(box.handle));

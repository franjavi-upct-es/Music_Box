// Local Wi-Fi demo for TEDS V13. Existing cloud sync stays unchanged.
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';

import '../../data/audio/recording_bytes.dart';

class BoxTarget {
  const BoxTarget(this.ip, this.key);
  final String ip;
  final String key;
  Uri uri(String path) => Uri(scheme: 'http', host: ip, path: path);
  Map<String, String> get headers => {'X-Box-Key': key};
}

abstract final class LanMusicBox {
  // In-memory only. Do not write the demo key into app preferences or logs.
  static String _lastIp = '';
  static String _lastKey = '';
  static const int _cap = 2 * 1024 * 1024;
  static const int _reserve = 64 * 1024;

  /// The box connected to in this session (IP + key), or null before the first connect.
  static BoxTarget? get current => _lastIp.isEmpty ? null : BoxTarget(_lastIp, _lastKey);

  @visibleForTesting
  static void forgetTarget() {
    _lastIp = '';
    _lastKey = '';
  }

  /// Runs one Box terminal line on the box (POST /api/command, form `cmd`).
  /// The box answers in plain text; [ok] is false when it refused the command
  /// (unknown command, wrong key…). Network failures and timeouts throw.
  static Future<({bool ok, String text})> command(BoxTarget t, String line) async {
    final r = await http
        .post(t.uri('/api/command'), headers: t.headers, body: {'cmd': line})
        .timeout(const Duration(seconds: 5));
    if (r.statusCode == 404) {
      return (ok: false, text: 'This box has no terminal yet: flash the latest TEDS_MusicBox firmware.');
    }
    final text = r.body.trim();
    return (ok: r.statusCode >= 200 && r.statusCode < 300, text: text.isEmpty ? 'HTTP ${r.statusCode}' : text);
  }

  static bool _privateIp(String value) {
    final p = value.split('.');
    if (p.length != 4 || p.any((s) => !RegExp(r'^(0|[1-9][0-9]{0,2})$').hasMatch(s))) return false;
    final n = p.map(int.parse).toList();
    if (n.any((v) => v > 255)) return false;
    return n[0] == 10 || (n[0] == 172 && n[1] >= 16 && n[1] <= 31) || (n[0] == 192 && n[1] == 168);
  }

  static Future<BoxTarget?> askTarget(BuildContext context) async {
    var ip = _lastIp;
    var key = _lastKey;
    String? error;
    final target = await showDialog<BoxTarget>(
      context: context,
      builder: (dialog) => StatefulBuilder(builder: (dialog, setLocalState) => AlertDialog(
        title: const Text('Connect to Music Box'),
        content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text('Phone and ESP32 must be on the same trusted Wi-Fi. Read the box IP from Serial Monitor.'),
          TextFormField(initialValue: ip, decoration: const InputDecoration(labelText: 'ESP32 IP address', hintText: '192.168.1.105'), onChanged: (v) => ip = v.trim()),
          TextFormField(initialValue: key, obscureText: true, decoration: const InputDecoration(labelText: 'Box API key'), onChanged: (v) => key = v),
          if (error != null) Text(error!),
        ])),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('Cancel')),
          TextButton(onPressed: () {
            if (!_privateIp(ip) || key.length < 12) {
              setLocalState(() => error = 'Enter a private IPv4 address and a key of at least 12 characters.');
              return;
            }
            Navigator.pop(dialog, BoxTarget(ip, key));
          }, child: const Text('Connect')),
        ],
      )),
    );
    if (target != null) { _lastIp = target.ip; _lastKey = target.key; }
    return target;
  }

  static void _check(http.Response r) {
    if (r.statusCode < 200 || r.statusCode >= 300) {
      // Do not surface signed URLs, keys or transport exceptions in the UI.
      final message = r.body.length <= 160 ? r.body : 'Request rejected';
      throw Exception('HTTP ${r.statusCode}: $message');
    }
  }

  static Future<Map<String, dynamic>> _status(BoxTarget t) async {
    final r = await http.get(t.uri('/api/music/status'), headers: t.headers).timeout(const Duration(seconds: 5));
    _check(r);
    return jsonDecode(r.body) as Map<String, dynamic>;
  }

  static Future<void> stop(BoxTarget t) async {
    final r = await http.post(t.uri('/api/music/stop'), headers: t.headers).timeout(const Duration(seconds: 5));
    _check(r);
  }

  static Future<Uint8List> _cloudBytes(String url, int limit) async {
    final uri = Uri.parse(url);
    // Existing backend may return HTTP for its local development server.
    if (uri.scheme != 'https' && !(uri.scheme == 'http' && _privateIp(uri.host))) {
      throw Exception('Unsupported audio download address.');
    }
    final client = http.Client();
    try {
      final response = await client.send(http.Request('GET', uri)).timeout(const Duration(seconds: 20));
      if (response.statusCode != 200) throw Exception('Audio download failed (${response.statusCode}).');
      if ((response.contentLength ?? 0) > limit) throw Exception('MP3 is too large for the box.');
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response.stream.timeout(const Duration(seconds: 15))) {
        if (bytes.length + chunk.length > limit) throw Exception('MP3 is too large for the box.');
        bytes.add(chunk);
      }
      return bytes.takeBytes();
    } on http.ClientException {
      throw Exception('Audio download network error.');
    } finally { client.close(); }
  }

  static Future<void> play(BoxTarget t, {required String path, required bool local, required Future<String?> Function() resolveUrl}) async {
    var status = await _status(t);
    if (status['fs_ready'] != true || status['audio_ready'] != true) throw Exception('ESP32 audio storage/engine is not ready.');
    final free = (status['free_bytes'] as num).toInt() - _reserve;
    final max = (status['max_upload_bytes'] as num).toInt();
    final limit = [_cap, free, max].reduce((a, b) => a < b ? a : b);
    if (limit <= 0) throw Exception('No space for another MP3.');
    final Uint8List bytes;
    if (local) {
      bytes = await readRecording(path);
    } else {
      final url = await resolveUrl();
      if (url == null) throw Exception('Audio file not available.');
      bytes = await _cloudBytes(url, limit);
    }
    if (bytes.isEmpty || bytes.length > limit) throw Exception('Choose a smaller MP3 (available: ${limit ~/ 1024} KiB).');
    // Switching tracks stops the existing MP3 and waits for its decoder to release flash.
    if (status['remote_busy'] == true) {
      await stop(t);
      for (var i = 0; i < 30; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        status = await _status(t);
        if (status['remote_busy'] != true) break;
      }
      if (status['remote_busy'] == true) throw Exception('The decoder is still busy.');
    }
    final client = http.Client();
    try {
      final request = http.MultipartRequest('POST', t.uri('/api/music/upload'))
        ..headers.addAll(t.headers)
        ..files.add(http.MultipartFile.fromBytes('file', bytes, filename: 'track.mp3'));
      final streamed = await client.send(request).timeout(const Duration(seconds: 90));
      final response = await http.Response.fromStream(streamed).timeout(const Duration(seconds: 10));
      _check(response); // 202: queued, not proof of audible playback
    } finally { client.close(); }
  }
}

// "Play on Music Box (Wi-Fi)" against a fake box that answers like the TEDS
// Wi-Fi firmware (arduino/TEDS_MusicBox, TEDS_BLUETOOTH 0): the same
// endpoints, X-Box-Key check, status fields, busy rule and size limits.
// If either side changes its half of the LAN API, this test should fail
// before a real box and phone test does.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_box/features/library/lan_music_box.dart';

import 'support/fake_teds_box.dart';

void main() {
  late Directory dir;
  late String mp3Path;
  // An ID3 tag, then every byte value: catches any text re-encoding of the file.
  final mp3 = Uint8List.fromList([...'ID3'.codeUnits, 4, 0, 0, 0, 0, 0, 0, for (var i = 0; i < 4096; i++) i % 256]);

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('lan_box_test');
    mp3Path = '${dir.path}/song.mp3';
    await File(mp3Path).writeAsBytes(mp3);
  });
  tearDown(() => dir.delete(recursive: true));

  Future<String?> noCloud() async => fail('a local track never asks for a cloud URL');

  test('a local MP3 is uploaded byte for byte, with the box key, as field "file"', () async {
    final box = FakeTedsBox();
    await withBox(box, () => LanMusicBox.play(target, path: mp3Path, local: true, resolveUrl: noCloud));
    expect(box.requests, ['GET /api/music/status', 'POST /api/music/upload']);
    expect(box.keys, everyElement(key));
    expect(box.storedName, 'track.mp3');
    expect(box.stored, mp3);
    expect(box.remoteBusy, isTrue, reason: 'the box is now playing the upload');
  });

  test('a second track stops the first and waits for the decoder before uploading', () async {
    final box = FakeTedsBox()
      ..remoteBusy = true
      ..busyPollsAfterStop = 2;
    await withBox(box, () => LanMusicBox.play(target, path: mp3Path, local: true, resolveUrl: noCloud));
    expect(box.requests.first, 'GET /api/music/status');
    expect(box.requests[1], 'POST /api/music/stop');
    expect(box.requests.last, 'POST /api/music/upload');
    expect(box.requests.where((r) => r == 'GET /api/music/status').length, greaterThanOrEqualTo(3));
    expect(box.stored, mp3);
  });

  test('nothing is uploaded when the box storage or audio engine is not ready', () async {
    final box = FakeTedsBox()..fsReady = false;
    await expectLater(
      withBox(box, () => LanMusicBox.play(target, path: mp3Path, local: true, resolveUrl: noCloud)),
      throwsA(predicate((e) => '$e'.contains('not ready'))),
    );
    expect(box.requests, ['GET /api/music/status']);
  });

  test('an MP3 bigger than the free flash is refused before uploading', () async {
    final box = FakeTedsBox()..freeBytes = 64 * 1024 + 1024; // 1 KiB usable after the reserve
    await expectLater(
      withBox(box, () => LanMusicBox.play(target, path: mp3Path, local: true, resolveUrl: noCloud)),
      throwsA(predicate((e) => '$e'.contains('Choose a smaller MP3'))),
    );
    expect(box.stored, isNull);
  });

  test('a wrong key shows the box answer (HTTP 401)', () async {
    final box = FakeTedsBox();
    await expectLater(
      withBox(box, () => LanMusicBox.stop(const BoxTarget('192.168.1.105', 'wrong-key-0000'))),
      throwsA(predicate((e) => '$e'.contains('HTTP 401'))),
    );
  });

  test('Stop Music Box posts /api/music/stop with the key', () async {
    final box = FakeTedsBox()..remoteBusy = true;
    await withBox(box, () => LanMusicBox.stop(target));
    expect(box.requests, ['POST /api/music/stop']);
    expect(box.keys, [key]);
    expect(box.remoteBusy, isFalse);
  });

  test('a cloud track is downloaded from its signed https URL, then uploaded', () async {
    const url = 'https://storage.example.com/family/library/abc.mp3?token=t';
    final box = FakeTedsBox()..downloads[url] = mp3;
    await withBox(
      box,
      () => LanMusicBox.play(target, path: 'family/library/abc.mp3', local: false, resolveUrl: () async => url),
    );
    expect(box.stored, mp3);
  });

  test('a cloud download over plain http from a public host is refused', () async {
    const url = 'http://storage.example.com/abc.mp3';
    final box = FakeTedsBox()..downloads[url] = mp3;
    await expectLater(
      withBox(box, () => LanMusicBox.play(target, path: 'abc.mp3', local: false, resolveUrl: () async => url)),
      throwsA(predicate((e) => '$e'.contains('Unsupported audio download address'))),
    );
    expect(box.stored, isNull);
  });

  group('Box terminal', () {
    test('a command is posted as form field "cmd" with the key, and the box reply comes back', () async {
      final box = FakeTedsBox();
      final reply = await withBox(box, () => LanMusicBox.command(target, 'led 1 2'));
      expect(box.requests, ['POST /api/command']);
      expect(box.keys, [key]);
      expect(box.commands, ['led 1 2']);
      expect(reply.ok, isTrue);
      expect(reply.text, 'LED1 + LED2 on, LED3 off (the mood knob waits until: led auto)');
    });

    test('a refused command is not ok and keeps the box explanation', () async {
      final reply = await withBox(FakeTedsBox(), () => LanMusicBox.command(target, 'dance'));
      expect(reply.ok, isFalse);
      expect(reply.text, 'Unknown command: type help for the list');
    });

    test('a wrong key is not ok and shows the box answer', () async {
      final reply = await withBox(
        FakeTedsBox(),
        () => LanMusicBox.command(const BoxTarget('192.168.1.105', 'wrong-key-0000'), 'status'),
      );
      expect(reply.ok, isFalse);
      expect(reply.text, contains('X-Box-Key'));
    });

    test('firmware without the terminal says to flash the new one', () async {
      final reply = await withBox(FakeTedsBox()..hasTerminal = false, () => LanMusicBox.command(target, 'status'));
      expect(reply.ok, isFalse);
      expect(reply.text, contains('flash the latest TEDS_MusicBox firmware'));
    });
  });
}

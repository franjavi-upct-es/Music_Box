// The app's own code (PairingController, SimBoxProvisioningService,
// SupabaseBackend, RemoteSync with realtime, the stores) against a real
// server and a running box: the Deno virtual box or the ESP32 firmware
// simulator. Skipped unless asked for; sandbox/qa/run.sh test app runs it
// against both boxes on the QA server:
//
//   flutter test --run-skipped --tags qa test/app_box_server_test.dart \
//     --dart-define-from-file=sandbox/qa/.state/app.json \
//     --dart-define=BOX_URL=http://127.0.0.1:19080 --dart-define=BOX_KIND=deno --dart-define=SERIAL=MB-QA10
//
// It resets the box and deletes the box's row on the server first
// (DB_CONTAINER, psql through docker), so only point it at a test server.
@Tags(['qa'])
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:music_box/core/config.dart';
import 'package:music_box/data/audio/picked_audio.dart';
import 'package:music_box/data/backend/backend.dart';
import 'package:music_box/data/backend/supabase_backend.dart';
import 'package:music_box/data/box_store.dart';
import 'package:music_box/data/provisioning.dart';
import 'package:music_box/data/remote_sync.dart';
import 'package:music_box/data/sim_box_provisioning.dart';
import 'package:music_box/data/stores.dart';
import 'package:music_box/domain/library.dart';
import 'package:music_box/domain/message.dart';
import 'package:music_box/features/onboarding/pairing_controller.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show SupabaseClient, AuthClientOptions, AuthFlowType;

import 'support/webm.dart';

const boxUrl = String.fromEnvironment('BOX_URL');
const boxKind = String.fromEnvironment('BOX_KIND', defaultValue: 'deno');
const serial = String.fromEnvironment('SERIAL');
const dbContainer = String.fromEnvironment('DB_CONTAINER', defaultValue: 'supabase_db_music-box-qa');

final _http = http.Client();
Future<Map<String, dynamic>> box(String path, {String method = 'GET', Object? body}) async {
  final uri = Uri.parse('$boxUrl$path');
  final res = method == 'GET' ? await _http.get(uri) : await _http.post(uri, body: body == null ? null : jsonEncode(body));
  final decoded = res.body.isEmpty ? null : jsonDecode(res.body);
  return decoded is Map<String, dynamic> ? decoded : {'value': decoded};
}

/// The physical gestures: BT1 + BT3 held 3 s and any button on the ESP32;
/// Stop held 3 s and Play on the Deno box.
Future<void> pairMode() => box(boxKind == 'firmware' ? '/buttons/pair-combo' : '/buttons/stop-hold', method: 'POST');
Future<void> pressButton() => box(boxKind == 'firmware' ? '/buttons/mood/2' : '/buttons/play', method: 'POST');
Future<List<Map<String, dynamic>>> onBox(String list) async => ((await box('/state'))[list] as List).cast<Map<String, dynamic>>();

Future<T> until<T>(String what, Duration limit, FutureOr<T?> Function() probe) async {
  final end = DateTime.now().add(limit);
  while (DateTime.now().isBefore(end)) {
    final v = await probe();
    if (v != null && v != false) return v;
    await Future<void>.delayed(const Duration(milliseconds: 300));
  }
  fail('timed out after ${limit.inSeconds} s: $what');
}

void main() {
  if (!AppConfig.hasBackend || boxUrl.isEmpty || serial.isEmpty) {
    test('app ↔ box ↔ server', () {}, skip: 'Run sandbox/qa/run.sh test app (needs a server config, BOX_URL and SERIAL)');
    return;
  }
  final stamp = DateTime.now().millisecondsSinceEpoch;
  final tmp = Directory.systemTemp.createTempSync('music_box_qa');
  final backend = SupabaseBackend(
    SupabaseClient(
      AppConfig.supabaseUrl,
      AppConfig.supabaseKey,
      // No PKCE: that needs the app's secure storage, which plain tests lack.
      authOptions: const AuthClientOptions(autoRefreshToken: false, authFlowType: AuthFlowType.implicit),
    ),
  );
  late ProviderContainer c;
  late ProviderSubscription<PairingState> keepPairing;
  // Leaving the screen and opening it again, as the app does (autoDispose).
  Future<void> reopenPairing() async {
    keepPairing.close();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    keepPairing = c.listen(pairingProvider, (_, _) {});
  }

  Future<FamilyMessage> sendAndDeliver(String title, String file, Uint8List bytes) async {
    File('${tmp.path}/$file').writeAsBytesSync(bytes);
    final local = c.read(messagesProvider.notifier).submit(
      MessageDraft(title: title, recipientDeviceId: c.read(currentDeviceProvider).id, duration: const Duration(seconds: 3), localAudioPath: '${tmp.path}/$file'),
      senderName: 'Anna',
    );
    expect(local.status, DeliveryStatus.uploaded);
    return until('“$title” Delivered in the store', const Duration(seconds: 40), () {
      final m = c.read(messagesProvider).where((m) => m.id == local.id).firstOrNull;
      expect(m?.status, isNot(DeliveryStatus.draft), reason: 'the server refused the message: ${c.read(syncIssuesProvider)}');
      return m?.status == DeliveryStatus.delivered ? m : null;
    });
  }

  setUpAll(() async {
    // Start from a box that belongs to nobody.
    final del = await Process.run('docker', ['exec', dbContainer, 'psql', '-U', 'postgres', '-tAc', "delete from public.devices where serial = '$serial'"]);
    expect(del.exitCode, 0, reason: '${del.stderr}');
    await box('/reset', method: 'POST');
    c = ProviderContainer(
      overrides: [
        backendProvider.overrideWithValue(backend),
        provisioningServiceProvider.overrideWithValue(SimBoxProvisioningService(boxUrl)),
      ],
    );
    keepPairing = c.listen(pairingProvider, (_, _) {});
  });
  tearDownAll(() {
    keepPairing.close();
    c.dispose();
    tmp.deleteSync(recursive: true);
  });

  test('1 · sign up and create the family with the app backend; RemoteSync loads it', () async {
    await backend.signUp(email: 'app.$stamp@musicbox.test', password: 'qa-password-1', name: 'Anna');
    expect(await c.read(remoteSyncProvider.notifier).load(), isFalse, reason: 'no family yet');
    await backend.createFamily(displayName: 'Anna', profileName: 'Maria', language: 'Español', genres: const ['Boleros']);
    expect(await c.read(remoteSyncProvider.notifier).load(), isTrue);
    expect(c.read(sessionProvider).familyId, isNotNull);
    expect(c.read(devicesProvider), isEmpty);
  });

  test('2 · "Connect a box": scan → select → confirm on the box → claim → wrong password → right password → done', () async {
    await pairMode();
    final pairing = c.read(pairingProvider.notifier);
    await pairing.allowBluetoothAndScan();
    final found = await until('box in the scan list', const Duration(seconds: 10), () => c.read(pairingProvider).boxes.where((b) => b.serial == serial).firstOrNull);
    expect(found.claimed, isFalse);
    await pairing.select(found);
    expect(c.read(pairingProvider).phase, PairingPhase.confirm);

    // The person presses a button on the box while the app waits.
    unawaited(Future<void>.delayed(const Duration(milliseconds: 1500), pressButton));
    await pairing.confirmPressed();
    final s = c.read(pairingProvider);
    expect(s.error, isNull);
    expect(s.phase, PairingPhase.wifi);
    expect(s.networks.map((n) => n.ssid), contains('Casa_Maria'));
    expect(s.networks.first.ssid, 'Casa_Maria', reason: 'strongest first');

    pairing.connectWifi(ssid: 'Casa_Maria', password: 'short');
    final err = await until('wrong password reported', const Duration(seconds: 30), () {
      final p = c.read(pairingProvider);
      return p.phase == PairingPhase.wifi && p.error != null ? p.error : null;
    });
    expect(err, contains('couldn’t join “Casa_Maria”'));

    pairing.connectWifi(ssid: 'Casa_Maria', password: 'long-enough');
    await until('setup done', const Duration(seconds: 60), () => c.read(pairingProvider).phase == PairingPhase.done ? true : null);
    final st = await box('/state');
    final cloud = st['cloud'] as Map<String, dynamic>;
    expect(cloud['from_app'], '${AppConfig.boxServerUrl}/functions/v1/device-sync', reason: 'the app sends BOX_SERVER_URL');
    expect(st['provision_status'], 5);
  });

  test('3 · the box shows up online in the app (heartbeat → realtime DeviceChanged)', () async {
    final device = await until('device online', const Duration(seconds: 40), () {
      final d = c.read(devicesProvider).where((d) => d.serial == serial).firstOrNull;
      return d != null && d.isOnline ? d : null;
    });
    expect(device.softwareVersion, isNotEmpty);
    expect(device.wifiName, 'Casa_Maria');
    expect(c.read(currentDeviceProvider).id, device.id);
  });

  test('4 · a phone recording (AAC/.m4a): uploaded → Delivered → a press on the box → Played, all seen live', () async {
    final m4a = Uint8List.fromList([0, 0, 0, 0x20, ...'ftypM4A '.codeUnits, ...List.filled(20000, 7)]);
    final sent = await sendAndDeliver('Hola mamá', 'voice.m4a', m4a);
    expect(sent.audioPath, endsWith('.m4a'));
    final stored = (await onBox('messages')).firstWhere((m) => m['id'] == sent.id);
    expect(stored['title'], 'Hola mamá');
    expect(stored['file'], endsWith('.m4a'), reason: 'the box stored the audio');

    await pressButton();
    await until('Played in the store', const Duration(seconds: 40), () {
      final m = c.read(messagesProvider).where((m) => m.id == sent.id).firstOrNull;
      return m?.status == DeliveryStatus.played ? m : null;
    });
  });

  test('5 · a browser recording (WebM/Opus) is stored as Ogg/Opus, the format the ESP32 plays', () async {
    final sent = await sendAndDeliver('From the browser', 'web.webm', webm(frames: celtFrames(50)));
    expect(sent.audioPath, endsWith('.ogg'));
    final stored = (await onBox('messages')).firstWhere((m) => m['id'] == sent.id);
    expect(stored['file'], endsWith('.ogg'), reason: 'the ESP32 picks its decoder from the extension');
  });

  test('6 · a message deleted on the server leaves the store live (MessageRemoved) and the box', () async {
    final sent = await sendAndDeliver('Sent by mistake', 'mistake.m4a', Uint8List.fromList([0, 0, 0, 0x20, ...'ftypM4A '.codeUnits, 1, 2, 3]));
    await backend.deleteMessage(sent.id);
    await until('gone from the store', const Duration(seconds: 20), () => c.read(messagesProvider).every((m) => m.id != sent.id) ? true : null);
    await until('gone from the box', const Duration(seconds: 30), () async => (await onBox('messages')).every((m) => m['id'] != sent.id) ? true : null);
  });

  late AudioItem song;
  test('7 · a song uploaded with "Send to the box": upload → on the box (realtime); Delete removes it from the box', () async {
    final bytes = Uint8List.fromList(List.generate(80000, (i) => i % 251));
    final file = PickedAudio(name: 'Andy Williams - Moon River (1962).mp3', sizeBytes: bytes.length, readBytes: () async => bytes);
    final tags = file.guessTags();
    expect((tags.title, tags.artist, tags.year), ('Moon River', 'Andy Williams', 1962));
    song = await c.read(libraryProvider.notifier).upload(
      file: file,
      duration: const Duration(seconds: 5),
      title: tags.title,
      artist: tags.artist,
      year: tags.year,
      category: LibraryCategory.music,
      sendToBox: true,
    );
    expect(song.audioPath, endsWith('.mp3'));
    await until('on the box in the store', const Duration(seconds: 40), () => c.read(libraryProvider.notifier).byId(song.id)?.availability == Availability.onDevice ? true : null);
    expect((await onBox('library')).map((a) => a['audio_id']), contains(song.id));

    final other = await c.read(libraryProvider.notifier).upload(
      file: PickedAudio(name: 'Bésame mucho.mp3', sizeBytes: bytes.length, readBytes: () async => bytes),
      duration: const Duration(seconds: 5),
      title: 'Bésame mucho',
      artist: 'Los Panchos',
      category: LibraryCategory.music,
      sendToBox: true,
    );
    await until('second song on the box', const Duration(seconds: 40), () async => (await onBox('library')).any((a) => a['audio_id'] == other.id) ? true : null);
    c.read(libraryProvider.notifier).delete(other.id);
    await until('deleted song gone from the box', const Duration(seconds: 30), () async => (await onBox('library')).every((a) => a['audio_id'] != other.id) ? true : null);
  });

  test('8 · errors from the real Storage become the app\'s sentences', () async {
    final familyId = c.read(sessionProvider).familyId!;
    final big = PickedAudio(name: 'big.mp3', sizeBytes: maxUploadBytes + 1024, readBytes: () async => Uint8List(maxUploadBytes + 1024));
    expect(big.problem, contains('limit is 50 MB'), reason: 'the app refuses it before uploading');
    Object? error;
    try {
      await backend.uploadAudio(
        familyId: familyId,
        item: const AudioItem(id: 'x', title: 'Big', artist: '', duration: Duration(seconds: 1), category: LibraryCategory.music, availability: Availability.notOnDevice),
        file: big,
      );
    } on Object catch (e) {
      error = e;
    }
    expect(error, isA<BackendException>());
    expect(error.toString(), 'This file is too big. The limit is 50 MB.');
  });

  test('9 · NFC "add card": the app waits, a card is placed on the box, the new card arrives in the store', () async {
    if (boxKind != 'firmware') return markTestSkipped('the Deno virtual box has no NFC reader');
    unawaited(Future<void>.delayed(const Duration(seconds: 2), () => box('/nfc/tap', method: 'POST', body: {'uid': '04:51:52:53'})));
    final card = await c.read(nfcCardsProvider.notifier).registerNext();
    expect(card.uid, '04:51:52:53');
    expect(c.read(nfcCardsProvider).map((x) => x.uid), contains('04:51:52:53'));
  });

  test('10 · "Pair again" on a box that still has its credentials only changes the Wi-Fi', () async {
    await pairMode();
    await reopenPairing();
    final pairing = c.read(pairingProvider.notifier);
    await pairing.rescan();
    final found = await until('box in the scan list', const Duration(seconds: 10), () => c.read(pairingProvider).boxes.where((b) => b.serial == serial).firstOrNull);
    expect(found.claimed, isTrue);
    expect(pairing.canSelect(found), isFalse, reason: 'a linked box can only be picked from its own Connection screen');
    await pairing.select(found, reconfigure: true);
    unawaited(Future<void>.delayed(const Duration(milliseconds: 1500), pressButton));
    await pairing.confirmPressed();
    expect(c.read(pairingProvider).phase, PairingPhase.wifi, reason: '${c.read(pairingProvider).error}');
    pairing.connectWifi(ssid: 'Casa_Maria_5G', password: 'long-enough');
    await until('done', const Duration(seconds: 60), () => c.read(pairingProvider).phase == PairingPhase.done ? true : null);
    expect((await box('/state'))['wifi'], 'Casa_Maria_5G');
    expect((await box('/sync', method: 'POST'))['ok'], isTrue, reason: 'still linked with the same secret');
  });

  test('11 · after a factory reset, "Pair again" links the same box again (relinked, new secret) and content comes back', () async {
    final before = c.read(currentDeviceProvider);
    await box('/reset', method: 'POST');
    await pairMode();
    await reopenPairing();
    final pairing = c.read(pairingProvider.notifier);
    await pairing.rescan();
    final found = await until('box in the scan list', const Duration(seconds: 10), () => c.read(pairingProvider).boxes.where((b) => b.serial == serial).firstOrNull);
    expect(found.claimed, isFalse);
    await pairing.select(found, reconfigure: true);
    unawaited(Future<void>.delayed(const Duration(milliseconds: 1500), pressButton));
    await pairing.confirmPressed();
    expect(c.read(pairingProvider).phase, PairingPhase.wifi, reason: '${c.read(pairingProvider).error}');
    pairing.connectWifi(ssid: 'Casa_Maria', password: 'long-enough');
    await until('done', const Duration(seconds: 60), () => c.read(pairingProvider).phase == PairingPhase.done ? true : null);
    expect(c.read(currentDeviceProvider).id, before.id, reason: 'same box, same id');
    await until('the song downloaded again', const Duration(seconds: 40), () async => (await onBox('library')).any((a) => a['audio_id'] == song.id) ? true : null);
  });

  test('12 · "Remove this box from the family": gone from the app; the box forgets the family and waits to be set up', () async {
    final device = c.read(currentDeviceProvider);
    await c.read(devicesProvider.notifier).remove(device.id);
    expect(c.read(devicesProvider).where((d) => d.id == device.id), isEmpty);
    await box('/sync', method: 'POST');
    final st = await until('box unlinked', const Duration(seconds: 30), () async {
      final s = await box('/state');
      return s['cloud'] == null ? s : null;
    });
    expect((st['pairing'] as Map)['active'], isTrue, reason: 'waits in pairing mode to be set up again');
  });
}

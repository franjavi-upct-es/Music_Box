// Real Bluetooth Low Energy provisioning with `flutter_blue_plus`.
//
// GATT contract implemented by the box firmware (full spec in docs/BOX_API.md):
//
//   Service   6d750001-6d62-4f78-8000-00805f9b34fb   "Music Box setup"
//   ├─ 0002  identity   read     JSON {"serial","claim_code","fw"}  (only after a button is pressed)
//   ├─ 0003  confirm    notify   [0x01] when a button is pressed on the box
//   ├─ 0004  wifi_scan  read     JSON [{"ssid","rssi","secure"}]
//   ├─ 0005  provision  write    JSON {"ssid","password","api_url","serial","secret"} (chunked, 0x04 = end)
//   └─ 0006  status     notify   [step]: 1 sending · 2 joining · 3 registering · 4 downloading · 5 done
//                                 errors: 0xE1 Wi-Fi password · 0xE2 no Internet · 0xE3 server refused
//
// The link must be encrypted: the box requires LE Secure Connections bonding
// before exposing identity/provision, so credentials never travel in clear.
//
// Licence: flutter_blue_plus is free for personal, educational and nonprofit
// use (License.nonprofit). Commercial use needs a paid licence — see HANDOFF.

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import 'provisioning.dart';

abstract final class BoxGatt {
  static final service = Guid('6d750001-6d62-4f78-8000-00805f9b34fb');
  static final identity = Guid('6d750002-6d62-4f78-8000-00805f9b34fb');
  static final confirm = Guid('6d750003-6d62-4f78-8000-00805f9b34fb');
  static final wifiScan = Guid('6d750004-6d62-4f78-8000-00805f9b34fb');
  static final provision = Guid('6d750005-6d62-4f78-8000-00805f9b34fb');
  static final status = Guid('6d750006-6d62-4f78-8000-00805f9b34fb');

  /// Manufacturer data id in adverts; byte 0 bit 0 = already claimed.
  static const manufacturerId = 0xFFFF;
  static const endOfMessage = 0x04;
}

class BleProvisioningService implements ProvisioningService {
  BluetoothDevice? _device;
  StreamIterator<List<int>>? _confirmation;
  StreamIterator<int>? _statusUpdates;
  final _chars = <Guid, BluetoothCharacteristic>{};

  @override
  Stream<List<FoundBox>> scan() async* {
    final platform = defaultTargetPlatform;
    if (kIsWeb || (platform != TargetPlatform.android && platform != TargetPlatform.iOS)) {
      throw const ProvisioningException('Setting up a box needs the Android or iPhone app.');
    }
    if (!await FlutterBluePlus.isSupported) {
      throw const ProvisioningException('This phone does not support Bluetooth Low Energy.');
    }
    // On Android the plugin requests Nearby Devices (12+) or Location itself.
    // Checking the adapter before that request can return "unknown".
    if (platform == TargetPlatform.iOS) {
      final adapter = await FlutterBluePlus.adapterState
          .firstWhere((state) => state != BluetoothAdapterState.unknown)
          .timeout(const Duration(seconds: 15));
      if (adapter == BluetoothAdapterState.unauthorized) {
        throw const ProvisioningException('Allow Bluetooth for Music Box in Settings, then search again.');
      }
      if (adapter != BluetoothAdapterState.on) {
        throw const ProvisioningException('Turn on Bluetooth and search again.');
      }
    }

    final results = StreamController<List<ScanResult>>();
    StreamSubscription<List<ScanResult>>? advertisements;
    StreamSubscription<bool>? scanning;
    try {
      await FlutterBluePlus.startScan(
        withServices: [BoxGatt.service],
        timeout: const Duration(seconds: 20),
        androidCheckLocationServices: false,
      );
      advertisements = FlutterBluePlus.scanResults.listen(
        (found) {
          if (!results.isClosed) results.add(found);
        },
        onError: (Object error) {
          if (!results.isClosed) results.addError(error);
        },
      );
      scanning = FlutterBluePlus.isScanning.where((active) => !active).take(1).listen((_) => results.close());
      yield* results.stream.map(
        (found) => [
          for (final result in found)
            FoundBox(
              id: result.device.remoteId.str,
              serial: _serial(result),
              signal: ((result.rssi + 100) / 60).clamp(0.0, 1.0),
              claimed: ((result.advertisementData.manufacturerData[BoxGatt.manufacturerId]?.firstOrNull ?? 0) & 1) == 1,
            ),
        ],
      );
    } on FlutterBluePlusException catch (error) {
      final detail = error.description ?? '';
      if (detail.contains('Permission')) {
        throw const ProvisioningException('Allow Bluetooth permissions in Settings, then search again.');
      }
      if (detail.contains('Bluetooth must be turned on')) {
        throw const ProvisioningException('Turn on Bluetooth and search again.');
      }
      throw const ProvisioningException('Bluetooth search failed. Check Bluetooth and try again.');
    } finally {
      await advertisements?.cancel();
      await scanning?.cancel();
      unawaited(results.close());
      if (FlutterBluePlus.isScanningNow) await FlutterBluePlus.stopScan();
    }
  }

  String _serial(ScanResult result) {
    final name = result.advertisementData.advName.replaceFirst('Music Box ', '').trim();
    return name.isEmpty ? result.device.remoteId.str : name;
  }

  @override
  Future<void> connect(FoundBox box) async {
    final device = _device = BluetoothDevice.fromId(box.id);
    await device.connect(license: License.nonprofit, timeout: const Duration(seconds: 20));
    if (defaultTargetPlatform == TargetPlatform.android) await device.createBond();
    final services = await device.discoverServices();
    final setup = services.where((s) => s.uuid == BoxGatt.service).firstOrNull;
    if (setup == null) throw const ProvisioningException('This doesn’t look like a Music Box. Try another one.');
    _chars
      ..clear()
      ..addEntries(setup.characteristics.map((c) => MapEntry(c.uuid, c)));
  }

  BluetoothCharacteristic _char(Guid id) =>
      _chars[id] ?? (throw const ProvisioningException('The box stopped responding. Search again.'));

  @override
  Future<void> waitForPhysicalConfirmation() async {
    final c = _char(BoxGatt.confirm);
    final confirmation = _confirmation = StreamIterator(c.onValueReceived.where((v) => v.isNotEmpty && v.first == 1));
    final confirmed = confirmation.moveNext();
    try {
      await c.setNotifyValue(true);
      final received = await confirmed.timeout(
        const Duration(minutes: 2),
        onTimeout: () => throw const ProvisioningException('No button press detected. Start confirmation and try again.'),
      );
      if (!received) throw const ProvisioningException('Bluetooth disconnected before confirmation.');
    } finally {
      if (identical(_confirmation, confirmation)) _confirmation = null;
      await confirmation.cancel();
    }
  }

  @override
  Future<BoxIdentity> readIdentity() async {
    final json = jsonDecode(utf8.decode(await _char(BoxGatt.identity).read())) as Map<String, dynamic>;
    return BoxIdentity(
      serial: json['serial'] as String,
      claimCode: json['claim_code'] as String,
      firmware: (json['fw'] as String?) ?? '',
    );
  }

  @override
  Future<List<WifiNetwork>> wifiNetworks() async {
    final list = jsonDecode(utf8.decode(await _char(BoxGatt.wifiScan).read())) as List<dynamic>;
    return [
      for (final n in list.cast<Map<String, dynamic>>())
        WifiNetwork(
          n['ssid'] as String,
          secure: (n['secure'] as bool?) ?? true,
          signal: (((n['rssi'] as num?) ?? -70) + 100) / 60,
        ),
    ]..sort((a, b) => b.signal.compareTo(a.signal));
  }

  @override
  Stream<ProvisioningStep> provision({required String ssid, required String password, CloudCredentials? cloud}) async* {
    final status = _char(BoxGatt.status);
    final updates = _statusUpdates = StreamIterator(
      status.onValueReceived.where((v) => v.isNotEmpty).map((v) => v.first),
    );
    var next = updates.moveNext();
    try {
      await status.setNotifyValue(true);
      final payload = utf8.encode(
        jsonEncode({
          'ssid': ssid,
          'password': password,
          if (cloud != null) ...{'api_url': cloud.apiUrl, 'serial': cloud.serial, 'secret': cloud.deviceSecret},
        }),
      );
      yield ProvisioningStep.sendingCredentials;
      final target = _char(BoxGatt.provision);
      final chunk = math.min(512, math.max(20, (_device?.mtuNow ?? 23) - 3));
      for (var i = 0; i < payload.length; i += chunk) {
        await target.write(payload.sublist(i, math.min(i + chunk, payload.length)));
      }
      await target.write(const [BoxGatt.endOfMessage]);

      while (await next.timeout(
        const Duration(seconds: 90),
        onTimeout: () =>
            throw const ProvisioningException('The box stopped responding while joining Wi-Fi. Try again.'),
      )) {
        switch (updates.current) {
          case 2:
            yield ProvisioningStep.joiningWifi;
          case 3:
            yield ProvisioningStep.registering;
          case 4:
            yield ProvisioningStep.downloadingSetup;
          case 5:
            yield ProvisioningStep.done;
            return;
          case 0xE1:
            throw ProvisioningException('The box couldn’t join “$ssid”. Check the password and try again.');
          case 0xE2:
            throw ProvisioningException('The box joined “$ssid” but has no Internet. Check the router.');
          case 0xE3:
            throw const ProvisioningException('The server didn’t accept the box. Try again in a moment.');
        }
        next = updates.moveNext();
      }
      throw const ProvisioningException('Bluetooth disconnected during Wi-Fi setup.');
    } finally {
      if (identical(_statusUpdates, updates)) _statusUpdates = null;
      await updates.cancel();
    }
  }

  @override
  Future<void> disconnect() async {
    final device = _device;
    _device = null;
    _chars.clear();
    await _confirmation?.cancel();
    await _statusUpdates?.cancel();
    await device?.disconnect();
  }
}

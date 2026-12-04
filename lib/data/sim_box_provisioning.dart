// Box setup against the virtual box in sandbox/ (docker compose), over HTTP
// instead of Bluetooth. Same steps and status codes as BleProvisioningService
// (docs/BOX_API.md §2), so the onboarding flow runs unchanged.
//
// Enabled with --dart-define=BOX_SIM_URL=http://<host>:8080

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'provisioning.dart';

class SimBoxProvisioningService implements ProvisioningService {
  SimBoxProvisioningService(String baseUrl, {http.Client? client})
    : _base = Uri.parse(baseUrl.endsWith('/') ? baseUrl : '$baseUrl/'),
      _http = client ?? http.Client();

  final Uri _base;
  final http.Client _http;
  static const _poll = Duration(milliseconds: 400);

  Future<(int, dynamic)> _get(String path) async {
    final res = await _http.get(_base.resolve(path)).timeout(const Duration(seconds: 5));
    return (res.statusCode, res.body.isEmpty ? null : jsonDecode(res.body));
  }

  @override
  Stream<List<FoundBox>> scan() async* {
    while (true) {
      List<FoundBox> found = const [];
      try {
        final (code, body) = await _get('ble/advert');
        if (code == 200 && body is Map<String, dynamic>) {
          found = [
            FoundBox(
              id: body['serial'] as String,
              serial: body['serial'] as String,
              signal: (((body['rssi'] as num?) ?? -60) + 100) / 60,
              claimed: (body['claimed'] as bool?) ?? false,
            ),
          ];
        }
      } on Object {
        // The virtual box isn't running yet: keep scanning.
      }
      yield found;
      await Future<void>.delayed(const Duration(seconds: 1));
    }
  }

  @override
  Future<void> connect(FoundBox box) async {
    final (code, _) = await _get('ble/advert');
    if (code != 200) throw const ProvisioningException('The box left pairing mode. Hold its two outer buttons for 3 seconds.');
  }

  @override
  Future<void> waitForPhysicalConfirmation() async {
    while (true) {
      final (_, body) = await _get('ble/confirm');
      if (body is Map && body['confirmed'] == true) return;
      await Future<void>.delayed(_poll);
    }
  }

  @override
  Future<BoxIdentity> readIdentity() async {
    final (code, body) = await _get('ble/identity');
    if (code != 200) throw const ProvisioningException('Press a button on the box first.');
    final json = body as Map<String, dynamic>;
    return BoxIdentity(
      serial: json['serial'] as String,
      claimCode: json['claim_code'] as String,
      firmware: (json['fw'] as String?) ?? '',
    );
  }

  @override
  Future<List<WifiNetwork>> wifiNetworks() async {
    final (_, body) = await _get('ble/wifi_scan');
    return [
      for (final n in (body as List<dynamic>).cast<Map<String, dynamic>>())
        WifiNetwork(
          n['ssid'] as String,
          secure: (n['secure'] as bool?) ?? true,
          signal: (((n['rssi'] as num?) ?? -70) + 100) / 60,
        ),
    ]..sort((a, b) => b.signal.compareTo(a.signal));
  }

  @override
  Stream<ProvisioningStep> provision({required String ssid, required String password, CloudCredentials? cloud}) async* {
    yield ProvisioningStep.sendingCredentials;
    final res = await _http.post(
      _base.resolve('ble/provision'),
      headers: {'content-type': 'application/json'},
      body: jsonEncode({
        'ssid': ssid,
        'password': password,
        if (cloud != null) ...{'api_url': cloud.apiUrl, 'serial': cloud.serial, 'secret': cloud.deviceSecret},
      }),
    );
    if (res.statusCode != 200) throw const ProvisioningException('The box isn’t in pairing mode any more.');
    final deadline = DateTime.now().add(const Duration(seconds: 90));
    int? last;
    while (DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(_poll);
      final (_, body) = await _get('ble/status');
      final code = (body as Map<String, dynamic>)['code'] as int;
      if (code == last) continue;
      last = code;
      switch (code) {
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
          throw ProvisioningException('The box joined “$ssid” but couldn’t reach the server. Check the sandbox.');
        case 0xE3:
          throw const ProvisioningException('The server didn’t accept the box. Try again in a moment.');
      }
    }
    throw const ProvisioningException('The box stopped responding while joining Wi-Fi. Try again.');
  }

  @override
  Future<void> disconnect() async {}
}

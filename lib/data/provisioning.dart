// Box setup over Bluetooth Low Energy (spec §2.1 screen 04 and flow D).
//
// [ProvisioningService] is the contract the real implementation must meet
// (e.g. with `flutter_blue_plus`). [FakeProvisioningService] simulates it so
// the onboarding flow is fully usable without hardware.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'audio/audio_capture.dart' show useRealHardwareProvider;
import 'ble_provisioning.dart';
import 'sim_box_provisioning.dart';

@immutable
class FoundBox {
  const FoundBox({required this.id, required this.serial, required this.signal, this.claimed = false});

  final String id;
  final String serial;

  /// 0–1 received signal strength (mapped from RSSI).
  final double signal;

  /// Already linked to another family: cannot be set up from here.
  final bool claimed;

  String get signalLabel => signal > 0.66 ? 'Strong signal' : (signal > 0.33 ? 'Good signal' : 'Weak signal');
}

@immutable
class WifiNetwork {
  const WifiNetwork(this.ssid, {this.secure = true, this.signal = 1});
  final String ssid;
  final bool secure;
  final double signal;
}

/// What the box reveals after the physical confirmation: its serial and a
/// one-time claim code printed in the factory registry (hash only).
@immutable
class BoxIdentity {
  const BoxIdentity({required this.serial, required this.claimCode, this.firmware = ''});
  final String serial;
  final String claimCode;
  final String firmware;
}

/// Where the box should sync from, sent together with the Wi-Fi details.
@immutable
class CloudCredentials {
  const CloudCredentials({required this.apiUrl, required this.serial, required this.deviceSecret});
  final String apiUrl;
  final String serial;

  /// Issued once by claim_device(); lives only on the box afterwards.
  final String deviceSecret;
}

/// Steps reported while the box joins Wi-Fi and registers (spec flow D).
enum ProvisioningStep {
  sendingCredentials('Sending Wi-Fi details over an encrypted link'),
  joiningWifi('The box is joining the Wi-Fi'),
  registering('Linking the box to your account'),
  downloadingSetup('Downloading the first settings'),
  done('Ready');

  const ProvisioningStep(this.label);
  final String label;
}

class ProvisioningException implements Exception {
  const ProvisioningException(this.message);
  final String message;
  @override
  String toString() => message;
}

abstract class ProvisioningService {
  /// Emits the boxes in pairing mode (two outer buttons held 3 s) as they are discovered.
  Stream<List<FoundBox>> scan();

  /// Opens the encrypted BLE session with [box].
  Future<void> connect(FoundBox box);

  /// Completes when the person presses a button on the box (physical confirmation).
  Future<void> waitForPhysicalConfirmation();

  /// Serial and claim code, readable only after the physical confirmation.
  Future<BoxIdentity> readIdentity();

  /// Networks the box can see.
  Future<List<WifiNetwork>> wifiNetworks();

  /// Sends Wi-Fi (and, with a backend, cloud) credentials and reports
  /// progress; throws [ProvisioningException].
  Stream<ProvisioningStep> provision({required String ssid, required String password, CloudCredentials? cloud});

  /// Closes the Bluetooth session.
  Future<void> disconnect();
}

class FakeProvisioningService implements ProvisioningService {
  FakeProvisioningService({this.step = const Duration(milliseconds: 700)});

  /// Base delay used for every simulated operation.
  final Duration step;

  static const boxes = [
    FoundBox(id: 'box-maria', serial: 'MB-4F21', signal: 0.9),
    FoundBox(id: 'box-0a77', serial: 'MB-0A77', signal: 0.3, claimed: true),
  ];

  @override
  Stream<List<FoundBox>> scan() async* {
    yield const [];
    await Future<void>.delayed(step);
    yield boxes.sublist(0, 1);
    await Future<void>.delayed(step);
    yield boxes;
  }

  FoundBox? _selected;

  @override
  Future<void> connect(FoundBox box) {
    _selected = box;
    return Future<void>.delayed(step);
  }

  @override
  Future<void> waitForPhysicalConfirmation() => Future<void>.delayed(step);

  @override
  Future<BoxIdentity> readIdentity() async =>
      BoxIdentity(serial: _selected?.serial ?? 'MB-4F21', claimCode: 'CLAIM-1234', firmware: '1.4.2');

  @override
  Future<void> disconnect() async {}

  @override
  Future<List<WifiNetwork>> wifiNetworks() async {
    await Future<void>.delayed(step);
    return const [
      WifiNetwork('Casa_Maria'),
      WifiNetwork('Casa_Maria_5G', signal: 0.7),
      WifiNetwork('Vecinos_2G', signal: 0.3),
    ];
  }

  @override
  Stream<ProvisioningStep> provision({required String ssid, required String password, CloudCredentials? cloud}) async* {
    yield ProvisioningStep.sendingCredentials;
    await Future<void>.delayed(step);
    yield ProvisioningStep.joiningWifi;
    await Future<void>.delayed(step);
    // WPA2 passwords are at least 8 characters: simulate the box failing to join.
    if (password.length < 8) {
      throw ProvisioningException('The box couldn’t join “$ssid”. Check the password and try again.');
    }
    yield ProvisioningStep.registering;
    await Future<void>.delayed(step);
    yield ProvisioningStep.downloadingSetup;
    await Future<void>.delayed(step);
    yield ProvisioningStep.done;
  }
}

/// The virtual box from sandbox/ (`--dart-define=BOX_SIM_URL=http://…:8080`)
/// replaces Bluetooth setup when set.
const boxSimUrl = String.fromEnvironment('BOX_SIM_URL');

final provisioningServiceProvider = Provider<ProvisioningService>(
  (ref) => boxSimUrl.isNotEmpty
      ? SimBoxProvisioningService(boxSimUrl)
      : ref.watch(useRealHardwareProvider)
      ? BleProvisioningService()
      : FakeProvisioningService(),
);

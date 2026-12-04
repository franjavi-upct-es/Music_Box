import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/config.dart';
import '../../data/backend/backend.dart';
import '../../data/provisioning.dart';
import '../../data/remote_sync.dart';
import '../../data/stores.dart';
import '../../domain/device.dart';

/// Phases of "Connect the box" (spec §2.1 screen 04, steps 1–8).
enum PairingPhase {
  permission, // 1. ask for Bluetooth
  scanning, // 2–3. box in pairing mode, app searches
  connecting, // 4–5. user picked a box, BLE session
  confirm, // physical confirmation: press a button on the box
  confirming,
  wifi, // 6. choose network + password
  provisioning, // 6–8. send credentials, join Wi-Fi, register
  done,
}

@immutable
class PairingState {
  const PairingState({
    this.phase = PairingPhase.permission,
    this.boxes = const [],
    this.selected,
    this.networks = const [],
    this.step,
    this.error,
    this.ssid,
    this.searching = false,
  });

  final PairingPhase phase;
  final List<FoundBox> boxes;
  final FoundBox? selected;
  final List<WifiNetwork> networks;
  final ProvisioningStep? step;
  final String? error;
  final String? ssid;
  final bool searching;

  /// 0 Find · 1 Confirm · 2 Wi-Fi (for the progress bar).
  int get stage => switch (phase) {
    PairingPhase.permission || PairingPhase.scanning || PairingPhase.connecting => 0,
    PairingPhase.confirm || PairingPhase.confirming => 1,
    _ => 2,
  };

  PairingState copyWith({
    PairingPhase? phase,
    List<FoundBox>? boxes,
    FoundBox? selected,
    List<WifiNetwork>? networks,
    ProvisioningStep? step,
    String? error,
    bool clearError = false,
    String? ssid,
    bool? searching,
  }) => PairingState(
    phase: phase ?? this.phase,
    boxes: boxes ?? this.boxes,
    selected: selected ?? this.selected,
    networks: networks ?? this.networks,
    step: step ?? this.step,
    error: clearError ? null : (error ?? this.error),
    ssid: ssid ?? this.ssid,
    searching: searching ?? this.searching,
  );
}

class PairingController extends Notifier<PairingState> {
  StreamSubscription<List<FoundBox>>? _scan;
  StreamSubscription<ProvisioningStep>? _provision;

  late ProvisioningService _service;
  BoxIdentity? _identity;
  CloudCredentials? _cloud;
  MusicBoxDevice? _existing;

  /// The box has no server credentials: a new box, or one of this family's
  /// boxes after a factory reset. It is claimed (again) and gets a secret;
  /// a box that still has its credentials only gets new Wi-Fi details.
  bool get _needsLink => !(state.selected?.claimed ?? false);

  @override
  PairingState build() {
    _service = ref.read(provisioningServiceProvider);
    final service = _service;
    ref.onDispose(() {
      unawaited(_scan?.cancel());
      unawaited(_provision?.cancel());
      unawaited(_disconnect(service));
    });
    return const PairingState();
  }

  Future<void> allowBluetoothAndScan() => rescan();

  Future<void> rescan() async {
    if (state.searching || state.phase == PairingPhase.connecting || state.phase == PairingPhase.confirming) return;
    state = const PairingState(phase: PairingPhase.scanning, searching: true);
    _identity = null;
    _existing = null;
    try {
      await _scan?.cancel();
      await _service.disconnect();
      if (!ref.mounted) return;
      _scan = _service.scan().listen(
        (boxes) => state = state.copyWith(boxes: boxes),
        onError: (Object error) {
          _scan = null;
          state = state.copyWith(searching: false, error: _message(error, 'Bluetooth search failed. Try again.'));
        },
        onDone: () {
          _scan = null;
          state = state.copyWith(searching: false);
        },
        cancelOnError: true,
      );
    } on Object catch (error) {
      if (ref.mounted) {
        state = state.copyWith(searching: false, error: _message(error, 'Bluetooth search failed. Try again.'));
      }
    }
  }

  bool canSelect(FoundBox box, {bool reconfigure = false}) {
    final existing = ref.read(currentDeviceProvider);
    return !box.claimed || (reconfigure && existing.serial == box.serial);
  }

  Future<void> select(FoundBox box, {bool reconfigure = false}) async {
    if (state.phase != PairingPhase.scanning || !canSelect(box, reconfigure: reconfigure)) return;
    final existing = ref.read(currentDeviceProvider);
    _existing = reconfigure && existing.id.isNotEmpty ? existing : null;
    state = state.copyWith(phase: PairingPhase.connecting, selected: box, searching: false, clearError: true);
    try {
      await _scan?.cancel();
      _scan = null;
      if (!ref.mounted) return;
      await _service.connect(box);
      if (ref.mounted) state = state.copyWith(phase: PairingPhase.confirm);
    } on Object catch (error) {
      await _disconnect(_service);
      if (ref.mounted) {
        state = state.copyWith(
          phase: PairingPhase.scanning,
          error: _message(error, 'Couldn’t connect to the box. Put it in pairing mode and try again.'),
        );
      }
    }
  }

  Future<void> confirmPressed() async {
    if (state.phase != PairingPhase.confirm) return;
    state = state.copyWith(phase: PairingPhase.confirming, clearError: true);
    try {
      await _service.waitForPhysicalConfirmation();
      final identity = await _service.readIdentity();
      if (!ref.mounted) return;
      if (_existing case final existing? when existing.serial != identity.serial) {
        throw ProvisioningException('Select the box with serial number ${existing.serial}.');
      }
      final networks = await _service.wifiNetworks();
      if (!ref.mounted) return;
      final uniqueNetworks = <String, WifiNetwork>{};
      for (final network in networks) {
        if (network.ssid.isNotEmpty) uniqueNetworks.putIfAbsent(network.ssid, () => network);
      }
      if (uniqueNetworks.isEmpty) {
        throw const ProvisioningException(
          'The box couldn’t find any Wi-Fi networks. Move it closer to the router and try again.',
        );
      }
      if (_needsLink && _cloud?.serial != identity.serial) await _claim(identity);
      if (!ref.mounted) return;
      _identity = identity;
      state = state.copyWith(phase: PairingPhase.wifi, networks: uniqueNetworks.values.toList());
    } on Object catch (error) {
      if (ref.mounted) {
        state = state.copyWith(
          phase: PairingPhase.confirm,
          error: _message(error, 'The box stopped responding. Search again and reconnect.'),
        );
      }
    }
  }

  static String _message(Object error, String fallback) => switch (error) {
    ProvisioningException(:final message) || BackendException(:final message) => message,
    _ => fallback,
  };

  static Future<void> _disconnect(ProvisioningService service) async {
    try {
      await service.disconnect();
    } on Object catch (error) {
      debugPrint('Could not close the Bluetooth connection: ${error.runtimeType}');
    }
  }

  /// With a backend, links the box to the family now (claim code from the
  /// box, checked by the server) and keeps the secret to hand it to the box.
  Future<void> _claim(BoxIdentity identity) async {
    final backend = ref.read(backendProvider);
    if (!backend.isRemote) return;
    final familyId = ref.read(sessionProvider).familyId;
    final profile = ref.read(currentProfileProvider);
    if (familyId == null) throw const BackendException('Create the profile first.');
    final claim = await backend.claimDevice(
      familyId: familyId,
      profileId: profile.id,
      serial: identity.serial,
      claimCode: identity.claimCode,
      name: profile.boxName,
    );
    _cloud = CloudCredentials(
      apiUrl: '${AppConfig.boxServerUrl}/functions/v1/device-sync',
      serial: identity.serial,
      deviceSecret: claim.deviceSecret,
    );
  }

  void connectWifi({required String ssid, required String password}) {
    if (state.phase != PairingPhase.wifi) return;
    state = state.copyWith(
      phase: PairingPhase.provisioning,
      ssid: ssid,
      step: ProvisioningStep.sendingCredentials,
      clearError: true,
    );
    final credentials = _needsLink && _identity?.serial == _cloud?.serial ? _cloud : null;
    _provision = _service
        .provision(ssid: ssid, password: password, cloud: credentials)
        .listen(
          (step) {
            if (step == ProvisioningStep.done) {
              unawaited(_finish(ssid));
            } else {
              state = state.copyWith(step: step);
            }
          },
          onError: (Object error) => state = state.copyWith(
            phase: PairingPhase.wifi,
            error: _message(error, 'Wi-Fi setup was interrupted. Try again or reconnect to the box.'),
          ),
          cancelOnError: true,
        );
  }

  Future<void> _finish(String ssid) async {
    await _disconnect(_service);
    if (!ref.mounted) return;
    if (ref.read(backendProvider).isRemote) {
      try {
        await ref.read(remoteSyncProvider.notifier).load();
      } on Object catch (error) {
        if (ref.mounted) ref.read(syncIssuesProvider.notifier).report(error);
      }
    } else if (ref.read(standaloneProvider) && _identity != null) {
      final identity = _identity!;
      final existing = _existing;
      ref.read(devicesProvider.notifier).hydrate([
        MusicBoxDevice(
          id: identity.serial,
          name: existing?.name ?? 'Music Box',
          room: '',
          serial: identity.serial,
          isOnline: false,
          lastSync: ref.read(clockProvider)(),
          storageUsedGb: 0,
          storageTotalGb: 0,
          softwareVersion: identity.firmware,
          wifiName: ssid,
        ),
      ]);
    }
    if (ref.mounted) state = state.copyWith(step: ProvisioningStep.done, phase: PairingPhase.done);
  }
}

final pairingProvider = NotifierProvider.autoDispose<PairingController, PairingState>(PairingController.new);

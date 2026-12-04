import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/router/app_router.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_tokens.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/surfaces.dart';
import '../../data/backend/backend.dart';
import '../../data/provisioning.dart';
import 'onboarding_widgets.dart';
import 'pairing_controller.dart';

/// Onboarding 04 — Connect the box over Bluetooth, then Wi-Fi.
class ConnectDeviceScreen extends ConsumerStatefulWidget {
  const ConnectDeviceScreen({super.key, this.fromDevice = false});

  final bool fromDevice;

  @override
  ConsumerState<ConnectDeviceScreen> createState() => _ConnectDeviceScreenState();
}

class _ConnectDeviceScreenState extends ConsumerState<ConnectDeviceScreen> {
  final _form = GlobalKey<FormState>();
  final _password = TextEditingController();
  String? _ssid;
  bool _showPassword = false;

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(pairingProvider);
    final ctrl = ref.read(pairingProvider.notifier);
    final local = ref.watch(standaloneProvider);
    final samples = ref.watch(useSampleDataProvider);
    ref.listen(pairingProvider.select((s) => s.phase), (_, phase) {
      if (phase != PairingPhase.done) return;
      if (widget.fromDevice) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('The box joined Wi-Fi.')));
        if (context.canPop()) {
          context.pop();
        } else {
          context.go(AppRoutes.connection);
        }
      } else {
        context.pushReplacement(AppRoutes.onboardingDone, extra: s.ssid);
      }
    });

    final network = s.networks.where((n) => n.ssid == (_ssid ?? s.ssid)).firstOrNull ?? s.networks.firstOrNull;

    final (body, bottom) = switch (s.phase) {
      PairingPhase.permission => (
        [
          const Callout(
            icon: Icons.speaker_outlined,
            child: Text('Plug in the box, then hold its two outer buttons together for 3 seconds, until the lights chase red.'),
          ),
          const SizedBox(height: AppSpacing.l),
          const InfoNote(
            icon: Icons.bluetooth_rounded,
            text: 'We use Bluetooth only to set up the box when you are next to it. Music and messages travel over Wi-Fi.',
          ),
        ],
        FilledButton.icon(
          onPressed: ctrl.allowBluetoothAndScan,
          icon: const Icon(Icons.bluetooth_searching_rounded),
          label: const Text('Allow Bluetooth and search'),
        ),
      ),
      PairingPhase.scanning || PairingPhase.connecting => (
        [
          Row(
            children: [
              Expanded(
                child: Semantics(header: true, child: Text('Nearby music boxes', style: context.text.titleSmall)),
              ),
              if (s.searching) ...[
                const SizedBox.square(dimension: 14, child: CircularProgressIndicator(strokeWidth: 2)),
                const SizedBox(width: 6),
                Text('Searching…', style: context.text.bodySmall),
              ],
            ],
          ),
          const SizedBox(height: AppSpacing.s),
          if (s.boxes.isEmpty)
            InfoNote(
              text: s.searching
                  ? 'Looking for boxes in pairing mode…'
                  : 'No boxes found. Put the box in pairing mode and search again.',
              icon: Icons.bluetooth_searching_rounded,
            )
          else
            CardList(
              children: [
                for (final b in s.boxes)
                  _BoxRow(
                    box: b,
                    connecting: s.phase == PairingPhase.connecting && s.selected?.id == b.id,
                    enabled: s.phase == PairingPhase.scanning,
                    available: ctrl.canSelect(b, reconfigure: widget.fromDevice),
                    onConnect: () => ctrl.select(b, reconfigure: widget.fromDevice),
                  ),
              ],
            ),
          const SizedBox(height: AppSpacing.l),
          const InfoNote(text: 'Not showing up? Turn on Bluetooth and stay within 3 metres of the box.'),
        ],
        s.phase == PairingPhase.scanning && !s.searching
            ? OutlinedButton(onPressed: ctrl.rescan, child: const Text('Search again'))
            : null,
      ),
      PairingPhase.confirm || PairingPhase.confirming => (
        [
          const SizedBox(height: AppSpacing.xxl),
          Center(
            child: ExcludeSemantics(
              child: Container(
                width: 148,
                height: 148,
                decoration: const BoxDecoration(
                  color: AppColors.night,
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(color: AppColors.accentSoft, spreadRadius: 14),
                    BoxShadow(color: AppColors.accentTint, spreadRadius: 28),
                  ],
                ),
                child: const Icon(Icons.play_arrow_rounded, color: AppColors.accent, size: 72),
              ),
            ),
          ),
          const SizedBox(height: 52),
          Semantics(
            header: true,
            child: Text(
              'Press a button on the box',
              textAlign: TextAlign.center,
              style: context.text.headlineSmall?.copyWith(fontSize: 26),
            ),
          ),
          const SizedBox(height: AppSpacing.m),
          Text(
            s.phase == PairingPhase.confirm && !samples
                ? 'Tap Start confirmation, then press any button on the box.'
                : 'This confirms you’re next to the box (${s.selected?.serial ?? ''}).',
            textAlign: TextAlign.center,
            style: context.text.bodyMedium,
          ),
          if (s.error != null) ...[
            const SizedBox(height: AppSpacing.l),
            Callout(
              icon: Icons.error_outline_rounded,
              background: const Color(0xFFF6DADA),
              foreground: const Color(0xFF6B1D1D),
              iconColor: AppColors.danger,
              bordered: false,
              child: Text(s.error!),
            ),
          ],
        ],
        Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            FilledButton(
              onPressed: s.phase == PairingPhase.confirm ? ctrl.confirmPressed : null,
              child: s.phase == PairingPhase.confirm
                  ? Text(samples ? 'I pressed it' : 'Start confirmation')
                  : const SizedBox.square(
                      dimension: 22,
                      child: CircularProgressIndicator(strokeWidth: 2.5, color: AppColors.muted),
                    ),
            ),
            const SizedBox(height: AppSpacing.m),
            OutlinedButton(
              onPressed: s.phase == PairingPhase.confirm ? ctrl.rescan : null,
              child: const Text('Search again'),
            ),
          ],
        ),
      ),
      PairingPhase.wifi => (
        [
          Text(
            local ? 'Choose a network for the box. The phone sends the Wi-Fi details over Bluetooth.' : 'The box needs Wi-Fi to receive messages sent from anywhere. These details travel over an encrypted Bluetooth link.',
            style: context.text.bodyMedium,
          ),
          if (s.error != null) ...[
            const SizedBox(height: AppSpacing.l),
            Callout(
              icon: Icons.error_outline_rounded,
              background: const Color(0xFFF6DADA),
              foreground: const Color(0xFF6B1D1D),
              iconColor: AppColors.danger,
              bordered: false,
              child: Text(s.error!),
            ),
          ],
          const SizedBox(height: AppSpacing.l),
          const FieldLabel('Wi-Fi network'),
          DropdownButtonFormField<String>(
            initialValue: network?.ssid,
            isExpanded: true, // long network names shrink with "…" instead of overflowing
            items: [
              for (final n in s.networks)
                DropdownMenuItem(
                  value: n.ssid,
                  child: Row(
                    children: [
                      Icon(
                        n.signal > 0.66
                            ? Icons.wifi_rounded
                            : (n.signal > 0.33 ? Icons.wifi_2_bar_rounded : Icons.wifi_1_bar_rounded),
                        size: 18,
                        color: AppColors.muted,
                      ),
                      const SizedBox(width: AppSpacing.s),
                      Expanded(child: Text(n.ssid, maxLines: 1, overflow: TextOverflow.ellipsis)),
                    ],
                  ),
                ),
            ],
            onChanged: (v) => setState(() => _ssid = v),
          ),
          const SizedBox(height: AppSpacing.l),
          const FieldLabel('Wi-Fi password'),
          TextFormField(
            controller: _password,
            obscureText: !_showPassword,
            decoration: InputDecoration(
              hintText: 'Network password',
              suffixIcon: IconButton(
                tooltip: _showPassword ? 'Hide password' : 'Show password',
                onPressed: () => setState(() => _showPassword = !_showPassword),
                icon: Icon(
                  _showPassword ? Icons.visibility_off_outlined : Icons.visibility_outlined,
                  color: AppColors.muted,
                ),
              ),
            ),
            validator: (v) => (network?.secure ?? true) && (v ?? '').isEmpty ? 'Enter the Wi-Fi password.' : null,
          ),
          const SizedBox(height: AppSpacing.l),
          const InfoNote(icon: Icons.lock_outline_rounded, text: 'The password is stored only on the box.'),
        ],
        FilledButton(
          onPressed: network == null
              ? null
              : () {
                  if (!_form.currentState!.validate()) return;
                  ctrl.connectWifi(ssid: network.ssid, password: network.secure ? _password.text : '');
                },
          child: const Text('Connect the box'),
        ),
      ),
      PairingPhase.provisioning || PairingPhase.done => (
        [
          Semantics(header: true, child: Text('Setting up the box', style: context.text.titleSmall)),
          const SizedBox(height: AppSpacing.m),
          CardList(
            children: [
              for (final step in ProvisioningStep.values.where(
                (x) => x != ProvisioningStep.done && (!local || x.index <= ProvisioningStep.joiningWifi.index),
              ))
                _StepRow(step: step, current: s.step ?? ProvisioningStep.sendingCredentials),
            ],
          ),
          const SizedBox(height: AppSpacing.l),
          const InfoNote(text: 'Keep the phone close to the box until this finishes.'),
        ],
        null,
      ),
    };

    return Form(
      key: _form,
      child: OnboardingScaffold(
        title: 'Connect the box',
        step: widget.fromDevice ? null : 3,
        onBack: widget.fromDevice
            ? () {
                if (context.canPop()) {
                  context.pop();
                } else {
                  context.go(AppRoutes.connection);
                }
              }
            : null,
        bottom: bottom,
        children: [
          _StageBar(stage: s.stage),
          const SizedBox(height: AppSpacing.xl),
          if (s.phase == PairingPhase.scanning && s.error != null) ...[
            InfoNote(text: s.error!, icon: Icons.error_outline_rounded),
            const SizedBox(height: AppSpacing.m),
          ],
          ...body,
        ],
      ),
    );
  }
}

class _StageBar extends StatelessWidget {
  const _StageBar({required this.stage});

  final int stage;

  @override
  Widget build(BuildContext context) {
    const labels = ['Find', 'Confirm', 'Wi-Fi'];
    return Semantics(
      label: 'Setup progress: ${labels[stage]}, step ${stage + 1} of 3',
      excludeSemantics: true,
      child: Row(
        children: [
          for (final (i, label) in labels.indexed) ...[
            if (i > 0) const SizedBox(width: AppSpacing.s),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    height: 4,
                    decoration: BoxDecoration(
                      color: i <= stage ? AppColors.accent : AppColors.inputBorder,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    label,
                    style: context.text.labelSmall?.copyWith(
                      color: i == stage ? AppColors.ink : AppColors.muted,
                      fontWeight: i == stage ? FontWeight.w700 : FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _BoxRow extends StatelessWidget {
  const _BoxRow({
    required this.box,
    required this.connecting,
    required this.enabled,
    required this.available,
    required this.onConnect,
  });

  final FoundBox box;
  final bool connecting;
  final bool enabled;
  final bool available;
  final VoidCallback onConnect;

  @override
  Widget build(BuildContext context) {
    final muted = !available;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.cardInset, vertical: AppSpacing.m),
      child: Row(
        children: [
          IconTile(
            icon: Icons.speaker_outlined,
            size: 40,
            background: muted ? AppColors.neutralChip : AppColors.night,
            foreground: muted ? AppColors.muted : AppColors.ground,
          ),
          const SizedBox(width: AppSpacing.m),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Music Box ${box.serial}',
                  style: context.text.labelMedium?.copyWith(color: muted ? AppColors.muted : AppColors.ink),
                ),
                const SizedBox(height: 2),
                Text(
                  muted
                      ? 'Already linked to another family'
                      : (connecting ? 'Connecting…' : '${box.signalLabel} · ready to set up'),
                  style: context.text.bodySmall,
                ),
              ],
            ),
          ),
          if (!muted)
            connecting
                ? const SizedBox.square(dimension: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
                : FilledButton(
                    onPressed: enabled ? onConnect : null,
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(0, AppSizes.minTouch),
                      shape: const RoundedRectangleBorder(borderRadius: AppRadius.tile),
                    ),
                    child: Text(
                      'Connect',
                      style: context.text.labelMedium?.copyWith(
                        fontSize: 14,
                        color: Colors.white,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
        ],
      ),
    );
  }
}

class _StepRow extends StatelessWidget {
  const _StepRow({required this.step, required this.current});

  final ProvisioningStep step;
  final ProvisioningStep current;

  @override
  Widget build(BuildContext context) {
    final done = step.index < current.index;
    final active = step == current;
    return Semantics(
      label: '${step.label}: ${done ? 'done' : (active ? 'in progress' : 'waiting')}',
      excludeSemantics: true,
      child: SizedBox(
        height: 52,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.cardInset),
          child: Row(
            children: [
              SizedBox.square(
                dimension: 22,
                child: done
                    ? const Icon(Icons.check_circle_rounded, color: AppColors.pine, size: 22)
                    : active
                    ? const Padding(padding: EdgeInsets.all(2), child: CircularProgressIndicator(strokeWidth: 2.5))
                    : const Icon(Icons.radio_button_unchecked_rounded, color: AppColors.inputBorder, size: 22),
              ),
              const SizedBox(width: AppSpacing.m),
              Expanded(
                child: Text(
                  step.label,
                  style: context.text.bodyMedium?.copyWith(color: done || active ? AppColors.ink : AppColors.muted),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

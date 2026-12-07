import 'dart:async';

import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/router/app_router.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_tokens.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/controls.dart';
import '../../core/widgets/surfaces.dart';
import '../library/lan_music_box.dart';

/// One line of the command reference: what to type, and what the box does.
class BoxCommandHelp {
  const BoxCommandHelp(this.command, this.meaning);
  final String command;
  final String meaning;
}

/// The commands the TEDS Wi-Fi firmware understands (arduino/TEDS_MusicBox/box_command.h).
/// `clear` and `help` are answered by the app itself.
const boxCommandGroups = <(String, List<BoxCommandHelp>)>[
  ('Lights', [
    BoxCommandHelp('led 1', 'LED1 on (green), the others off'),
    BoxCommandHelp('led 1 2', 'LED1 and LED2 on, LED3 off'),
    BoxCommandHelp('led 2', 'LED2 on (yellow), the others off'),
    BoxCommandHelp('led 2 3', 'LED2 and LED3 on, LED1 off'),
    BoxCommandHelp('led 3', 'LED3 on (red), the others off'),
    BoxCommandHelp('led off', 'All LEDs off'),
    BoxCommandHelp('led auto', 'The LEDs show the mood knob again'),
  ]),
  ('Motor', [
    BoxCommandHelp('motor cw', 'Turn clockwise for 3 seconds'),
    BoxCommandHelp('motor ccw', 'Turn counterclockwise for 3 seconds'),
    BoxCommandHelp('motor cw 10', 'Clockwise for 10 seconds (1 to 300)'),
    BoxCommandHelp('motor ccw 10', 'Counterclockwise for 10 seconds (1 to 300)'),
    BoxCommandHelp('motor stop', 'Stop the motor now'),
    BoxCommandHelp('nfc on', 'Let NFC cards start the motor again'),
  ]),
  ('Sound', [
    BoxCommandHelp('play reminder', 'Play the voice reminder now'),
    BoxCommandHelp('play song 1', 'Mozart · Eine kleine Nachtmusik'),
    BoxCommandHelp('play song 2', 'Beethoven · Ode to Joy'),
    BoxCommandHelp('play song 3', 'Petzold · Minuet in G major'),
    BoxCommandHelp('play song 4', 'Bach · Prelude in C major'),
    BoxCommandHelp('play song 5', 'Traditional · Greensleeves'),
    BoxCommandHelp('play mp3', 'Play the MP3 last sent from the app'),
    BoxCommandHelp('stop', 'Stop the music (not the reminder)'),
  ]),
  ('Box', [
    BoxCommandHelp('status', 'What the box is doing right now'),
    BoxCommandHelp('help', 'Print this list in the terminal'),
    BoxCommandHelp('clear', 'Clear the terminal'),
  ]),
];

const _mono = TextStyle(
  fontFamily: 'monospace',
  fontFamilyFallback: ['Menlo', 'Courier New', 'Courier'],
  fontSize: 14,
  height: 1.35,
);

enum _LineKind { input, ok, error, info }

typedef _Line = ({_LineKind kind, String text});

/// Box terminal: type a command, the TEDS box (Wi-Fi firmware) runs it at once,
/// over whatever it is doing, and answers in the log. The command list below
/// shows what can be typed; tapping a command puts it in the line.
class BoxTerminalScreen extends StatefulWidget {
  const BoxTerminalScreen({super.key});

  @override
  State<BoxTerminalScreen> createState() => _BoxTerminalScreenState();
}

class _BoxTerminalScreenState extends State<BoxTerminalScreen> {
  final _input = TextEditingController();
  final _focus = FocusNode();
  final _scroll = ScrollController();
  final _lines = <_Line>[
    (kind: _LineKind.info, text: 'Commands run on the box at once, over whatever it is doing.'),
    (kind: _LineKind.info, text: 'Type help, or tap a command in the list.'),
  ];
  bool _sending = false;

  @override
  void dispose() {
    _input.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _print(_LineKind kind, String text) {
    if (!mounted) return;
    setState(() {
      _lines.add((kind: kind, text: text));
      if (_lines.length > 300) _lines.removeRange(0, _lines.length - 300);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  Future<BoxTarget?> _connect() async {
    final target = await LanMusicBox.askTarget(context);
    if (mounted) setState(() {});
    return target;
  }

  void _pick(String command) => _input.value = TextEditingValue(
    text: command,
    selection: TextSelection.collapsed(offset: command.length),
  );

  Future<void> _send() async {
    final line = _input.text.trim();
    if (line.isEmpty || _sending) return;
    _input.clear();
    _print(_LineKind.input, line);
    switch (line.toLowerCase()) {
      case 'clear':
        setState(_lines.clear);
        return;
      case 'help':
        for (final (_, entries) in boxCommandGroups) {
          for (final e in entries) {
            _print(_LineKind.info, '${e.command}  ·  ${e.meaning}');
          }
        }
        return;
    }
    final target = LanMusicBox.current ?? await _connect();
    if (!mounted) return;
    if (target == null) {
      _print(_LineKind.error, 'Not sent: connect to the box first.');
      return;
    }
    setState(() => _sending = true);
    try {
      final reply = await LanMusicBox.command(target, line);
      for (final text in reply.text.split('\n')) {
        _print(reply.ok ? _LineKind.ok : _LineKind.error, text);
      }
    } on TimeoutException {
      _print(_LineKind.error, 'No answer from ${target.ip}. Is the box on, and on this Wi-Fi?');
    } on Exception {
      _print(_LineKind.error, 'Couldn’t reach ${target.ip}. Check the address and the Wi-Fi.');
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final target = LanMusicBox.current;
    // While the keyboard is up the log gets the room; the list comes back after.
    final typing = MediaQuery.viewInsetsOf(context).bottom > 0;
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(AppSpacing.page, AppSpacing.s, AppSpacing.page, AppSpacing.s),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: BackLink(label: 'Device', onPressed: () => context.go(AppRoutes.device)),
              ),
              Semantics(header: true, child: Text('Box terminal', style: context.text.headlineMedium)),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      target == null ? 'Not connected · needs the Wi-Fi firmware' : 'Box at ${target.ip}',
                      style: context.text.bodySmall,
                    ),
                  ),
                  TextButton(onPressed: _sending ? null : _connect, child: Text(target == null ? 'Connect' : 'Change')),
                ],
              ),
              const SizedBox(height: AppSpacing.s),
              Expanded(flex: 2, child: _Log(lines: _lines, controller: _scroll)),
              const SizedBox(height: AppSpacing.s),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _input,
                      focusNode: _focus,
                      style: _mono.copyWith(color: AppColors.ink),
                      decoration: const InputDecoration(hintText: 'e.g. led 1 2', prefixText: '> ', isDense: true),
                      autocorrect: false,
                      enableSuggestions: false,
                      smartDashesType: SmartDashesType.disabled,
                      smartQuotesType: SmartQuotesType.disabled,
                      textInputAction: TextInputAction.send,
                      inputFormatters: [LengthLimitingTextInputFormatter(96)],
                      onEditingComplete: () {}, // keep the keyboard up between commands
                      onSubmitted: (_) => _send(),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.s),
                  IconButton.filled(
                    tooltip: 'Send',
                    onPressed: _sending ? null : _send,
                    icon: _sending
                        ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.send_rounded),
                  ),
                ],
              ),
              if (!typing) ...[
                const SizedBox(height: AppSpacing.m),
                Expanded(flex: 3, child: _CommandList(onPick: _pick)),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _Log extends StatelessWidget {
  const _Log({required this.lines, required this.controller});

  final List<_Line> lines;
  final ScrollController controller;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: const BoxDecoration(color: AppColors.night, borderRadius: AppRadius.card),
      child: Semantics(
        container: true,
        label: 'Terminal output',
        child: ListView.builder(
          controller: controller,
          padding: const EdgeInsets.all(AppSpacing.m),
          itemCount: lines.length,
          itemBuilder: (_, i) {
            final line = lines[i];
            final (color, prefix) = switch (line.kind) {
              _LineKind.input => (AppColors.surface, '> '),
              _LineKind.ok => (AppColors.nightOk, ''),
              _LineKind.error => (AppColors.nightWarn, ''),
              _LineKind.info => (AppColors.nightMuted, ''),
            };
            return Padding(
              padding: EdgeInsets.only(top: line.kind == _LineKind.input && i > 0 ? AppSpacing.s : 0),
              child: Text('$prefix${line.text}', style: _mono.copyWith(color: color)),
            );
          },
        ),
      ),
    );
  }
}

class _CommandList extends StatelessWidget {
  const _CommandList({required this.onPick});

  final ValueChanged<String> onPick;

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: EdgeInsets.zero,
      children: [
        Semantics(header: true, child: Text('Commands', style: context.text.titleSmall)),
        const SizedBox(height: 2),
        Text(
          'One per line, upper or lower case. Tap one to put it in the line, then Send.',
          style: context.text.bodySmall,
        ),
        for (final (title, entries) in boxCommandGroups) ...[
          const SizedBox(height: AppSpacing.m),
          GroupLabel(title),
          const SizedBox(height: AppSpacing.xs),
          CardList(
            children: [
              for (final e in entries)
                Semantics(
                  button: true,
                  onTapHint: 'put it in the command line',
                  child: InkWell(
                    onTap: () => onPick(e.command),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.cardInset, vertical: AppSpacing.s),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(e.command, style: _mono.copyWith(color: AppColors.accent, fontWeight: FontWeight.w600)),
                          const SizedBox(height: 2),
                          Text(e.meaning, style: context.text.bodySmall),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ],
    );
  }
}

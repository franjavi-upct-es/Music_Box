import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// Bar waveform for recording and playback.
///
/// [levels] are 0–1 amplitudes. Bars before [progress] (0–1) use [activeColor],
/// the rest [inactiveColor]. Decorative: excluded from semantics.
class Waveform extends StatelessWidget {
  const Waveform({
    super.key,
    required this.levels,
    required this.activeColor,
    this.inactiveColor,
    this.progress = 1,
    this.height = 120,
    this.barWidth = 4,
    this.gap = 3,
    this.minBar = 0.1,
  });

  final List<double> levels;
  final Color activeColor;
  final Color? inactiveColor;
  final double progress;
  final double height;
  final double barWidth;
  final double gap;
  final double minBar;

  /// Deterministic pseudo-waveform for recordings without real level data.
  static List<double> synthetic(int count, {int seed = 0}) => List.generate(count, (i) {
    final x = i + seed;
    return (math.sin(x * 1.7) * 0.6 + math.sin(x * 0.45) * 0.4).abs().clamp(0.0, 1.0);
  });

  @override
  Widget build(BuildContext context) {
    return ExcludeSemantics(
      child: SizedBox(
        height: height,
        width: double.infinity,
        child: CustomPaint(
          painter: _WaveformPainter(
            levels: levels,
            active: activeColor,
            inactive: inactiveColor ?? activeColor,
            progress: progress,
            barWidth: barWidth,
            gap: gap,
            minBar: minBar,
          ),
        ),
      ),
    );
  }
}

class _WaveformPainter extends CustomPainter {
  _WaveformPainter({
    required this.levels,
    required this.active,
    required this.inactive,
    required this.progress,
    required this.barWidth,
    required this.gap,
    required this.minBar,
  });

  final List<double> levels;
  final Color active;
  final Color inactive;
  final double progress;
  final double barWidth;
  final double gap;
  final double minBar;

  @override
  void paint(Canvas canvas, Size size) {
    final maxBars = ((size.width + gap) / (barWidth + gap)).floor();
    // Show the most recent bars that fit, centred horizontally.
    final shown = levels.length > maxBars ? levels.sublist(levels.length - maxBars) : levels;
    final total = shown.length * barWidth + math.max(0, shown.length - 1) * gap;
    var x = (size.width - total) / 2;
    final paint = Paint()..strokeCap = StrokeCap.round;
    for (var i = 0; i < shown.length; i++) {
      final h = math.max(minBar, shown[i]) * size.height;
      paint.color = (shown.isEmpty || i / shown.length < progress) ? active : inactive;
      canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(x, (size.height - h) / 2, barWidth, h), Radius.circular(barWidth / 2)),
        paint,
      );
      x += barWidth + gap;
    }
  }

  @override
  bool shouldRepaint(_WaveformPainter old) =>
      old.levels != levels || old.progress != progress || old.active != active || old.inactive != inactive;
}

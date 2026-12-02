import 'package:material_ui/material_ui.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_tokens.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/controls.dart';

/// Scaffold shared by the onboarding steps: top bar with "Step n of 4",
/// scrollable body and a primary action pinned at the bottom.
class OnboardingScaffold extends StatelessWidget {
  const OnboardingScaffold({
    super.key,
    required this.title,
    this.step,
    required this.children,
    this.bottom,
    this.onBack,
  });

  final String title;
  final int? step;
  final List<Widget> children;
  final Widget? bottom;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(AppSpacing.page, AppSpacing.xl, AppSpacing.page, 0),
              child: ScreenTopBar(
                title: title,
                onBack: onBack,
                trailing: step == null ? null : Text('Step $step of 4', style: context.text.bodySmall),
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(AppSpacing.page, 18, AppSpacing.page, AppSpacing.xl),
                children: children,
              ),
            ),
            if (bottom != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(AppSpacing.page, AppSpacing.s, AppSpacing.page, AppSpacing.xl),
                child: bottom,
              ),
          ],
        ),
      ),
    );
  }
}

/// Field label with an optional "(optional)" suffix.
class FieldLabel extends StatelessWidget {
  const FieldLabel(this.text, {super.key, this.optional = false});

  final String text;
  final bool optional;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Text.rich(
      TextSpan(
        text: text,
        style: context.text.labelMedium?.copyWith(fontSize: 14),
        children: [if (optional) TextSpan(text: ' (optional)', style: context.text.bodySmall?.copyWith(fontSize: 14))],
      ),
    ),
  );
}

/// The Music Box drawn with shapes: speaker grille, dial, buttons, NFC card.
class MusicBoxIllustration extends StatelessWidget {
  const MusicBoxIllustration({super.key, this.size = 250});

  final double size;

  @override
  Widget build(BuildContext context) {
    final k = size / 250;
    return ExcludeSemantics(
      child: SizedBox.square(
        dimension: size,
        child: Stack(
          children: [
            Positioned(
              left: 70 * k,
              top: 4 * k,
              child: Transform.rotate(
                angle: -0.14,
                child: Container(
                  width: 116 * k,
                  height: 74 * k,
                  padding: EdgeInsets.all(14 * k),
                  decoration: BoxDecoration(
                    color: AppColors.radio,
                    borderRadius: BorderRadius.circular(12 * k),
                    boxShadow: [BoxShadow(color: const Color(0xFFD2C08F), offset: Offset(0, 6 * k))],
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        width: 40 * k,
                        height: 8 * k,
                        decoration: BoxDecoration(color: AppColors.accent, borderRadius: BorderRadius.circular(4 * k)),
                      ),
                      SizedBox(height: 6 * k),
                      Container(
                        width: 64 * k,
                        height: 6 * k,
                        decoration: BoxDecoration(
                          color: const Color(0xFFC9B27A),
                          borderRadius: BorderRadius.circular(3 * k),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            Positioned(
              left: 10 * k,
              top: 72 * k,
              child: Container(
                width: 230 * k,
                height: 168 * k,
                decoration: BoxDecoration(
                  color: AppColors.night,
                  borderRadius: BorderRadius.circular(28 * k),
                  boxShadow: [BoxShadow(color: const Color(0xFFE2D6C6), offset: Offset(0, 14 * k))],
                ),
                child: Stack(
                  children: [
                    Positioned(
                      left: 24 * k,
                      top: 28 * k,
                      child: CustomPaint(size: Size.square(110 * k), painter: _GrillePainter()),
                    ),
                    Positioned(
                      right: 28 * k,
                      top: 30 * k,
                      child: Container(
                        width: 64 * k,
                        height: 64 * k,
                        decoration: BoxDecoration(
                          color: AppColors.accent,
                          shape: BoxShape.circle,
                          boxShadow: [BoxShadow(color: AppColors.nightLine, spreadRadius: 6 * k)],
                        ),
                        alignment: Alignment.topCenter,
                        padding: EdgeInsets.only(top: 6 * k),
                        child: Container(
                          width: 4 * k,
                          height: 16 * k,
                          decoration: BoxDecoration(
                            color: AppColors.ground,
                            borderRadius: BorderRadius.circular(2 * k),
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      right: 24 * k,
                      bottom: 28 * k,
                      child: Row(
                        children: [
                          for (var i = 0; i < 3; i++) ...[
                            if (i > 0) SizedBox(width: 8 * k),
                            Container(
                              width: 18 * k,
                              height: 18 * k,
                              decoration: BoxDecoration(
                                color: AppColors.ground,
                                borderRadius: BorderRadius.circular(6 * k),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    Positioned(
                      left: 30 * k,
                      bottom: 16 * k,
                      child: Container(
                        width: 8 * k,
                        height: 8 * k,
                        decoration: const BoxDecoration(color: AppColors.nightOk, shape: BoxShape.circle),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _GrillePainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = size.width / 36
      ..color = AppColors.nightLine;
    for (var r = size.width / 2; r > 2; r -= size.width / 14) {
      canvas.drawCircle(c, r - paint.strokeWidth / 2, paint);
    }
  }

  @override
  bool shouldRepaint(_GrillePainter oldDelegate) => false;
}

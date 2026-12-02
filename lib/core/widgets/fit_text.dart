import 'package:material_ui/material_ui.dart';

/// One line of text that shrinks to fit its slot instead of breaking a word
/// over two lines. For short labels in fixed-width places (tab-like pills,
/// timeline steps, side-by-side buttons, times) when the phone is narrow or
/// its text size is large.
class FitText extends StatelessWidget {
  const FitText(this.text, {super.key, this.style, this.alignment = AlignmentDirectional.centerStart});

  final String text;
  final TextStyle? style;
  final AlignmentGeometry alignment;

  @override
  Widget build(BuildContext context) => FittedBox(
    fit: BoxFit.scaleDown,
    alignment: alignment,
    child: Text(text, maxLines: 1, softWrap: false, style: style),
  );
}

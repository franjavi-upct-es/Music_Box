import 'package:material_ui/material_ui.dart';

import 'app_colors.dart';

/// Type families bundled in `assets/fonts` (see pubspec.yaml).
abstract final class AppFonts {
  static const display = 'Fraunces'; // serif, for titles and big numbers
  static const body = 'DMSans'; // sans, for everything else
}

/// Text styles of the design canvas, mapped onto Material's [TextTheme].
///
/// | Token            | Use                                   |
/// |------------------|---------------------------------------|
/// | displayLarge     | Recording timer (Fraunces 76)         |
/// | displayMedium    | Routine hero time (Fraunces 48)       |
/// | headlineLarge    | Tab screen titles (Fraunces 30)       |
/// | headlineMedium   | Detail titles (Fraunces 28)           |
/// | headlineSmall    | Dashboard title (Fraunces 24)         |
/// | titleLarge       | Card titles, CTA (Fraunces 20)        |
/// | titleMedium      | Top-bar title (DM Sans 17)            |
/// | titleSmall       | Section headers (DM Sans 16)          |
/// | bodyLarge        | Inputs, long text (16)                |
/// | bodyMedium       | Body copy (15)                        |
/// | bodySmall        | Meta lines (13, muted)                |
/// | labelLarge       | Buttons (16 bold)                     |
/// | labelMedium      | Row titles, links (15 semibold)       |
/// | labelSmall       | Chips (12 semibold)                   |
abstract final class AppTypography {
  static TextStyle _display(double size, FontWeight weight, {double height = 1.15}) => TextStyle(
    fontFamily: AppFonts.display,
    fontSize: size,
    fontWeight: weight,
    height: height,
    letterSpacing: -0.01 * size,
    color: AppColors.ink,
  );

  static TextStyle _body(double size, FontWeight weight, {Color color = AppColors.ink, double height = 1.35}) =>
      TextStyle(fontFamily: AppFonts.body, fontSize: size, fontWeight: weight, height: height, color: color);

  static final textTheme = TextTheme(
    displayLarge: _display(76, FontWeight.w500, height: 1).copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
    displayMedium: _display(48, FontWeight.w500, height: 1),
    headlineLarge: _display(30, FontWeight.w600, height: 1.1),
    headlineMedium: _display(28, FontWeight.w600),
    headlineSmall: _display(24, FontWeight.w600),
    titleLarge: _display(20, FontWeight.w600),
    titleMedium: _body(17, FontWeight.w600),
    titleSmall: _body(16, FontWeight.w600),
    bodyLarge: _body(16, FontWeight.w400, height: 1.5),
    bodyMedium: _body(15, FontWeight.w400, height: 1.45, color: AppColors.inkSoft),
    bodySmall: _body(13, FontWeight.w400, color: AppColors.muted),
    labelLarge: _body(16, FontWeight.w700),
    labelMedium: _body(15, FontWeight.w600),
    labelSmall: _body(12, FontWeight.w600, height: 1.3),
  );
}

/// Short-hands so feature code reads like the design spec.
extension AppTextX on BuildContext {
  TextTheme get text => Theme.of(this).textTheme;
}

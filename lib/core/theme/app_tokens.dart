import 'package:material_ui/material_ui.dart';

/// Spacing scale (logical px).
abstract final class AppSpacing {
  static const xxs = 2.0;
  static const xs = 4.0;
  static const s = 8.0;
  static const m = 12.0;
  static const l = 16.0;
  static const xl = 20.0;
  static const xxl = 24.0;
  static const xxxl = 32.0;

  /// Horizontal page padding used by every screen.
  static const page = 20.0;

  /// Inner horizontal padding of list cards.
  static const cardInset = 14.0;
}

/// Corner radii.
abstract final class AppRadius {
  static const s = Radius.circular(10);
  static const m = Radius.circular(12);
  static const l = Radius.circular(16);
  static const xl = Radius.circular(20);
  static const pill = Radius.circular(999);

  static const card = BorderRadius.all(l);
  static const hero = BorderRadius.all(xl);
  static const tile = BorderRadius.all(m);
}

/// Sizes that matter for accessibility.
abstract final class AppSizes {
  /// Minimum touch target (WCAG / Material guidance).
  static const minTouch = 44.0;
  static const button = 56.0;
  static const input = 48.0;
  static const avatar = 40.0;
  static const navBar = 72.0;
}

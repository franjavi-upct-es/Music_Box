import 'package:material_ui/material_ui.dart';

/// Colour tokens from the Music Box design canvas.
///
/// Every text/background pair used in the mockups passes WCAG AA (4.5:1).
/// Use the named tokens; avoid raw hex values in feature code.
abstract final class AppColors {
  // Grounds & surfaces
  static const ground = Color(0xFFF5EFE6); // page background (warm paper)
  static const surface = Color(0xFFFFFDF9); // cards, inputs, nav bar
  static const surfaceWarm = Color(0xFFFBF4EC); // tips, dashed "add" tiles
  static const border = Color(0xFFE6DCCF); // card outline
  static const divider = Color(0xFFEFE6DA); // rows inside a card
  static const inputBorder = Color(0xFFD8CCBF);
  static const dashed = Color(0xFFA89887);

  // Ink
  static const ink = Color(0xFF2A211C); // primary text
  static const inkSoft = Color(0xFF4E423A); // secondary text on light
  static const muted = Color(0xFF6B5D53); // meta text, inactive icons

  // Accent (burnt sienna)
  static const accent = Color(0xFFA8481F);
  static const accentPressed = Color(0xFF7E3415);
  static const accentSoft = Color(0xFFF1D9CB);
  static const accentTint = Color(0xFFFBEFE7); // selected option card
  static const onAccentMuted = Color(0xFFF7DCCB); // secondary text on accent

  // Status
  static const pine = Color(0xFF2F5D50); // success / online / "Played"
  static const pineSoft = Color(0xFFDCE8E2);
  static const pineInk = Color(0xFF1F4A3E);
  static const amberSoft = Color(0xFFF6E7C8); // pending / waiting
  static const amberInk = Color(0xFF6E4700);
  static const danger = Color(0xFFA12C2C);
  static const neutralChip = Color(0xFFEDE6DC);
  static const switchOff = Color(0xFF8C7D70);

  // "Night" device card (vintage radio)
  static const night = Color(0xFF2A211C);
  static const nightLine = Color(0xFF4A3E36);
  static const nightMuted = Color(0xFFCBBFB2);
  static const nightOk = Color(0xFF9FD0BC);
  static const nightWarn = Color(0xFFF2C879);
  static const nightStorage = Color(0xFFE9B48F);

  // Library categories (tile ground + icon ink)
  static const music = Color(0xFFEBC9B4);
  static const musicInk = Color(0xFF7E3415);
  static const radio = Color(0xFFE3D5B0);
  static const radioInk = Color(0xFF5E4A12);
  static const memories = Color(0xFFE8CACB);
  static const memoriesInk = Color(0xFF7A2E35);
  static const wellbeing = Color(0xFFCDDBCF);
  static const wellbeingInk = Color(0xFF27503F);
  static const categoryText = Color(0xFF4A382C); // meta text on category tiles
}

import 'package:material_ui/material_ui.dart';

import '../theme/app_colors.dart';
import '../theme/app_tokens.dart';
import '../theme/app_typography.dart';

/// White card with the warm outline used across the app.
class AppCard extends StatelessWidget {
  const AppCard({super.key, required this.child, this.padding = EdgeInsets.zero, this.onTap, this.color});

  final Widget child;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: color ?? AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: AppRadius.card,
        side: BorderSide(color: AppColors.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(padding: padding, child: child),
      ),
    );
  }
}

/// A card holding rows separated by hairlines (lists of messages, songs…).
class CardList extends StatelessWidget {
  const CardList({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      child: Column(
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0) const Divider(indent: AppSpacing.cardInset, endIndent: AppSpacing.cardInset),
            children[i],
          ],
        ],
      ),
    );
  }
}

/// "Recent messages ............ See all"
class SectionHeader extends StatelessWidget {
  const SectionHeader({super.key, required this.title, this.actionLabel, this.onAction});

  final String title;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: Semantics(header: true, child: Text(title, style: context.text.titleSmall)),
        ),
        if (actionLabel != null) TextButton(onPressed: onAction, child: Text(actionLabel!)),
      ],
    );
  }
}

/// Muted explanatory line with a leading icon.
class InfoNote extends StatelessWidget {
  const InfoNote({super.key, required this.text, this.icon = Icons.info_outline_rounded});

  final String text;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(icon, size: 18, color: AppColors.muted),
          ),
          const SizedBox(width: AppSpacing.s + 2),
          Expanded(child: Text(text, style: context.text.bodySmall?.copyWith(height: 1.45))),
        ],
      ),
    );
  }
}

/// Coloured callout (tips, warnings). Use [AppColors.amberSoft] for "waiting".
class Callout extends StatelessWidget {
  const Callout({
    super.key,
    required this.icon,
    required this.child,
    this.background = AppColors.surfaceWarm,
    this.foreground = AppColors.inkSoft,
    this.iconColor = AppColors.accent,
    this.bordered = true,
  });

  final IconData icon;
  final Widget child;
  final Color background;
  final Color foreground;
  final Color iconColor;
  final bool bordered;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: background,
        borderRadius: const BorderRadius.all(Radius.circular(14)),
        border: bordered ? Border.all(color: AppColors.border) : null,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.cardInset, vertical: AppSpacing.m),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 20, color: iconColor),
            const SizedBox(width: AppSpacing.m),
            Expanded(
              child: DefaultTextStyle.merge(
                style: context.text.bodyMedium?.copyWith(color: foreground, fontSize: 14),
                child: child,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Rounded square holding an icon (category, playlist, option icons).
class IconTile extends StatelessWidget {
  const IconTile({
    super.key,
    required this.icon,
    this.background = AppColors.ground,
    this.foreground = AppColors.inkSoft,
    this.size = 44,
    this.iconSize = 20,
    this.radius = 12,
  });

  final IconData icon;
  final Color background;
  final Color foreground;
  final double size;
  final double iconSize;
  final double radius;

  @override
  Widget build(BuildContext context) {
    return ExcludeSemantics(
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(color: background, borderRadius: BorderRadius.circular(radius)),
        child: Icon(icon, size: iconSize, color: foreground),
      ),
    );
  }
}

/// Circle with a person's (or box's) initial, in Fraunces.
class InitialAvatar extends StatelessWidget {
  const InitialAvatar({super.key, required this.initial, required this.color, this.size = AppSizes.avatar});

  final String initial;
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) {
    return ExcludeSemantics(
      child: Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        child: Text(
          initial,
          style: context.text.titleLarge?.copyWith(fontSize: size * 0.43, color: const Color(0xFF3A2A20)),
        ),
      ),
    );
  }
}

/// Small rounded label ("Music", "2:43", "On the box").
class Pill extends StatelessWidget {
  const Pill({
    super.key,
    required this.label,
    this.icon,
    this.background = AppColors.neutralChip,
    this.foreground = AppColors.inkSoft,
    this.outlined = false,
    this.fontSize = 12,
  });

  final String label;
  final IconData? icon;
  final Color background;
  final Color foreground;
  final bool outlined;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: background,
        borderRadius: const BorderRadius.all(AppRadius.pill),
        border: outlined ? Border.all(color: AppColors.dashed) : null,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[Icon(icon, size: fontSize + 2, color: foreground), const SizedBox(width: 4)],
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: context.text.labelSmall?.copyWith(color: foreground, fontSize: fontSize),
            ),
          ),
        ],
      ),
    );
  }
}

/// Uppercase grey label above a settings group.
class GroupLabel extends StatelessWidget {
  const GroupLabel(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
    child: Semantics(
      header: true,
      child: Text(
        text.toUpperCase(),
        style: context.text.labelSmall?.copyWith(fontSize: 13, letterSpacing: 0.5, color: AppColors.muted),
      ),
    ),
  );
}

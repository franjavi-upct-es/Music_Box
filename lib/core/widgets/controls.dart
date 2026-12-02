import 'package:material_ui/material_ui.dart';

import '../theme/app_colors.dart';
import '../theme/app_tokens.dart';
import '../theme/app_typography.dart';
import 'fit_text.dart';

/// 44×44 round icon button with an outline (back, close, notifications…).
class CircleIconButton extends StatelessWidget {
  const CircleIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.filled = false,
    this.size = AppSizes.minTouch,
    this.iconSize = 22,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;

  /// Accent background (e.g. the "+" add button).
  final bool filled;
  final double size;
  final double iconSize;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: filled ? AppColors.accent : AppColors.surface,
        shape: CircleBorder(side: BorderSide(color: filled ? AppColors.accent : AppColors.border)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onPressed,
          child: SizedBox.square(
            dimension: size,
            child: Icon(icon, size: iconSize, color: filled ? Colors.white : AppColors.ink, semanticLabel: tooltip),
          ),
        ),
      ),
    );
  }
}

/// Top bar of detail and flow screens: [back] Title ........ trailing
class ScreenTopBar extends StatelessWidget {
  const ScreenTopBar({
    super.key,
    required this.title,
    this.onBack,
    this.backTooltip = 'Back',
    this.backIcon = Icons.chevron_left_rounded,
    this.trailing,
  });

  final String title;
  final VoidCallback? onBack;
  final String backTooltip;
  final IconData backIcon;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        CircleIconButton(
          icon: backIcon,
          tooltip: backTooltip,
          onPressed: onBack ?? () => Navigator.of(context).maybePop(),
        ),
        const SizedBox(width: AppSpacing.s),
        Expanded(
          child: Semantics(header: true, child: Text(title, style: context.text.titleMedium)),
        ),
        ?trailing,
      ],
    );
  }
}

/// "< Library" text back link used inside tab stacks.
class BackLink extends StatelessWidget {
  const BackLink({super.key, required this.label, required this.onPressed});

  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return TextButton.icon(
      onPressed: onPressed,
      style: TextButton.styleFrom(
        foregroundColor: AppColors.accent,
        padding: const EdgeInsets.only(right: 8),
        textStyle: context.text.labelLarge?.copyWith(fontWeight: FontWeight.w600),
      ),
      icon: const Icon(Icons.chevron_left_rounded, size: 24),
      label: Text(label),
    );
  }
}

/// Row of pill-shaped toggle buttons (All / On the box / Not on box yet).
class FilterPills<T> extends StatelessWidget {
  const FilterPills({
    super.key,
    required this.options,
    required this.selected,
    required this.onSelected,
    required this.semanticLabel,
  });

  final List<(T, String)> options;
  final T selected;
  final ValueChanged<T> onSelected;
  final String semanticLabel;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: semanticLabel,
      container: true,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            for (final (value, label) in options) ...[
              _Pill(label: label, selected: value == selected, onTap: () => onSelected(value)),
              const SizedBox(width: AppSpacing.s),
            ],
          ],
        ),
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill({required this.label, required this.selected, required this.onTap});

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: selected ? AppColors.ink : AppColors.surface,
        shape: StadiumBorder(side: BorderSide(color: selected ? AppColors.ink : AppColors.inputBorder)),
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: onTap,
          child: Container(
            height: AppSizes.minTouch,
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.cardInset),
            alignment: Alignment.center,
            child: Text(
              label,
              style: context.text.labelMedium?.copyWith(
                fontSize: 14,
                color: selected ? AppColors.ground : AppColors.ink,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Card-shaped radio option (recipient, delivery option, role…).
class SelectableCard extends StatelessWidget {
  const SelectableCard({
    super.key,
    required this.selected,
    required this.onTap,
    required this.title,
    this.subtitle,
    this.leading,
    this.trailing,
    this.expanded,
  });

  final bool selected;
  final VoidCallback onTap;
  final String title;
  final String? subtitle;
  final Widget? leading;
  final Widget? trailing;

  /// Extra controls shown under the row while selected.
  final Widget? expanded;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      inMutuallyExclusiveGroup: true,
      checked: selected,
      button: true,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        decoration: BoxDecoration(
          color: selected ? AppColors.accentTint : AppColors.surface,
          borderRadius: AppRadius.card,
          border: Border.all(color: selected ? AppColors.accent : AppColors.border, width: 2),
        ),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: AppRadius.card,
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.m, vertical: AppSpacing.s + 2),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      if (leading != null) ...[leading!, const SizedBox(width: AppSpacing.m)],
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(title, style: context.text.labelMedium),
                            if (subtitle != null) ...[
                              const SizedBox(height: 2),
                              Text(subtitle!, style: context.text.bodySmall),
                            ],
                          ],
                        ),
                      ),
                      if (trailing != null)
                        trailing!
                      else if (selected)
                        const Icon(Icons.check_circle_rounded, color: AppColors.accent, size: 22),
                    ],
                  ),
                  if (selected && expanded != null) ...[const SizedBox(height: AppSpacing.m), expanded!],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Settings-style row: icon · title/subtitle · trailing (chevron by default).
class ActionRow extends StatelessWidget {
  const ActionRow({
    super.key,
    required this.icon,
    required this.label,
    this.onTap,
    this.trailing,
    this.color = AppColors.ink,
    this.enabled = true,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final Widget? trailing;
  final Color color;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final fg = enabled ? color : AppColors.muted;
    return InkWell(
      onTap: enabled ? onTap : null,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 52),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.cardInset),
          child: Row(
            children: [
              Icon(icon, size: 22, color: fg),
              const SizedBox(width: AppSpacing.m),
              Expanded(
                child: Text(label, style: context.text.labelMedium?.copyWith(color: fg)),
              ),
              trailing ?? const Icon(Icons.chevron_right_rounded, color: AppColors.muted),
            ],
          ),
        ),
      ),
    );
  }
}

/// Segmented control from the canvas (Duration, Playback order…).
class SegmentedPills<T> extends StatelessWidget {
  const SegmentedPills({
    super.key,
    required this.options,
    required this.selected,
    required this.onSelected,
    required this.semanticLabel,
  });

  final List<(T, String)> options;
  final T selected;
  final ValueChanged<T> onSelected;
  final String semanticLabel;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: semanticLabel,
      container: true,
      child: Container(
        padding: const EdgeInsets.all(AppSpacing.xs),
        decoration: const BoxDecoration(
          color: AppColors.neutralChip,
          borderRadius: BorderRadius.all(Radius.circular(14)),
        ),
        child: Row(
          children: [
            for (final (i, (value, label)) in options.indexed) ...[
              if (i > 0) const SizedBox(width: AppSpacing.xs),
              Expanded(
                child: Semantics(
                  button: true,
                  selected: value == selected,
                  child: Material(
                    color: value == selected ? AppColors.surface : Colors.transparent,
                    elevation: value == selected ? 1 : 0,
                    shadowColor: const Color(0x552A211C),
                    borderRadius: AppRadius.tile,
                    child: InkWell(
                      borderRadius: AppRadius.tile,
                      onTap: () => onSelected(value),
                      child: Container(
                        constraints: const BoxConstraints(minHeight: AppSizes.minTouch),
                        alignment: Alignment.center,
                        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                        child: FitText(
                          label,
                          alignment: Alignment.center,
                          style: context.text.labelMedium?.copyWith(
                            fontSize: 14,
                            color: value == selected ? AppColors.ink : AppColors.inkSoft,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Settings row with a title, description and a [Switch].
class SwitchRow extends StatelessWidget {
  const SwitchRow({super.key, required this.title, required this.value, required this.onChanged, this.description});

  final String title;
  final String? description;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return MergeSemantics(
      child: InkWell(
        onTap: () => onChanged(!value),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.cardInset, vertical: AppSpacing.s),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: context.text.labelMedium),
                    if (description != null) ...[
                      const SizedBox(height: 2),
                      Text(description!, style: context.text.bodySmall),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.m),
              Switch(value: value, onChanged: onChanged),
            ],
          ),
        ),
      ),
    );
  }
}

/// Navigation row of the More/Device menus: icon tile · title / meta · chevron.
class NavRow extends StatelessWidget {
  const NavRow({super.key, required this.icon, required this.title, this.meta, required this.onTap, this.trailing});

  final IconData icon;
  final String title;
  final String? meta;
  final VoidCallback onTap;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 56),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.cardInset, vertical: 6),
          child: Row(
            children: [
              ExcludeSemantics(
                child: Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(color: AppColors.ground, borderRadius: BorderRadius.circular(10)),
                  child: Icon(icon, size: 20, color: AppColors.inkSoft),
                ),
              ),
              const SizedBox(width: AppSpacing.m),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: context.text.labelMedium),
                    if (meta != null) ...[
                      const SizedBox(height: 1),
                      Text(meta!, maxLines: 2, overflow: TextOverflow.ellipsis, style: context.text.bodySmall),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.s),
              trailing ?? const Icon(Icons.chevron_right_rounded, color: AppColors.muted),
            ],
          ),
        ),
      ),
    );
  }
}

import 'package:flutter/material.dart';
import 'koestream_theme.dart';

/// Sharp precision section header: subtle `#E4F222` accent bar + uppercase label + `1px` hairline rule.
class KoeSectionHeader extends StatelessWidget {
  final String title;
  final Widget? trailing;

  const KoeSectionHeader({
    super.key,
    required this.title,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    final colors = AppThemeColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Container(
              width: 2,
              height: 11,
              color: colors.primaryAccent,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                title.toUpperCase(),
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontFamily: KoeStreamTheme.monoFontFamily,
                  fontSize: 11,
                  letterSpacing: 0.7,
                  fontWeight: KoeStreamTheme.weightW590,
                  color: colors.textMuted,
                ),
              ),
            ),
            if (trailing != null) trailing!,
          ],
        ),
        const SizedBox(height: 6),
        Divider(color: colors.border, height: 1),
      ],
    );
  }
}

/// Option descriptor for [KoeHairlineStrip].
class KoeStripOption<T> {
  final T value;
  final String label;
  final IconData? icon;

  const KoeStripOption({
    required this.value,
    required this.label,
    this.icon,
  });
}

/// Borderless architectural selector replacing rounded `SegmentedButton` and `ChoiceChip` pills.
/// Renders crisp `1px` hairline separators with a `2px` `#E4F222` bottom indicator bar on selection.
class KoeHairlineStrip<T> extends StatelessWidget {
  final List<KoeStripOption<T>> options;
  final T selected;
  final ValueChanged<T> onSelected;
  final bool wrap;
  final EdgeInsetsGeometry itemPadding;

  const KoeHairlineStrip({
    super.key,
    required this.options,
    required this.selected,
    required this.onSelected,
    this.wrap = false,
    this.itemPadding = const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
  });

  Widget _buildItem(BuildContext context, KoeStripOption<T> opt, bool isFirst) {
    final colors = AppThemeColors.of(context);
    final isSelected = opt.value == selected;
    final fg = isSelected ? colors.textMain : colors.textMuted;

    return InkWell(
      onTap: () => onSelected(opt.value),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        padding: itemPadding,
        decoration: BoxDecoration(
          color: isSelected
              ? colors.surfaceElevated.withValues(alpha: 0.75)
              : Colors.transparent,
          border: Border(
            left: !wrap && !isFirst
                ? BorderSide(color: colors.border, width: 1)
                : BorderSide.none,
            bottom: BorderSide(
              color: isSelected ? colors.primaryAccent : colors.border,
              width: isSelected ? 2 : 1,
            ),
          ),
        ),
        child: Row(
          mainAxisSize: wrap ? MainAxisSize.min : MainAxisSize.max,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (opt.icon != null) ...[
              Icon(
                opt.icon,
                size: 14,
                color: isSelected ? colors.primaryAccent : colors.textMuted,
              ),
              const SizedBox(width: 6),
            ],
            Flexible(
              child: Text(
                opt.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.5,
                  color: fg,
                  fontWeight: isSelected
                      ? KoeStreamTheme.weightW590
                      : KoeStreamTheme.weightRegular,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = AppThemeColors.of(context);
    if (wrap) {
      return Wrap(
        spacing: 8,
        runSpacing: 6,
        children: [
          for (var i = 0; i < options.length; i++)
            _buildItem(context, options[i], i == 0),
        ],
      );
    }

    return Container(
      decoration: BoxDecoration(
        border: Border(
          top: BorderSide(color: colors.border, width: 1),
          left: BorderSide(color: colors.border, width: 1),
          right: BorderSide(color: colors.border, width: 1),
        ),
      ),
      child: Row(
        children: [
          for (var i = 0; i < options.length; i++)
            Expanded(child: _buildItem(context, options[i], i == 0)),
        ],
      ),
    );
  }
}

/// Flush borderless hairline toggle row with optional subtitle.
class KoeHairlineSwitch extends StatelessWidget {
  final String title;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  const KoeHairlineSwitch({
    super.key,
    required this.title,
    this.subtitle,
    required this.value,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final colors = AppThemeColors.of(context);
    return InkWell(
      onTap: () => onChanged(!value),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      color: colors.textBody,
                      fontSize: 13,
                      fontWeight: KoeStreamTheme.weightRegular,
                    ),
                  ),
                  if (subtitle != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      subtitle!,
                      style: TextStyle(
                        color: colors.textAsh,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 12),
            Switch(
              value: value,
              onChanged: onChanged,
            ),
          ],
        ),
      ),
    );
  }
}

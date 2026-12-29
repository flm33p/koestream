import 'package:flutter/material.dart';

/// Linear Design System — "Midnight Precision Instrument"
/// Implements the exact tokens and rules from DESIGN.md:
/// - Void (#08090a) page canvas with Carbon (#0f1011) card surfaces (Dark)
/// - Pure White (#ffffff) and Studio Gray (#f7f8fa) surfaces (Light)
/// - Hairline structural borders in Graphite (#23252a) and Smoke (#383b3f)
/// - Pure paper-white and mist typography with tight tracking (-0.022em display, -0.011em body)
/// - Type scale capped at weight 590 (no 700+ heavy bold weights)
/// - Single electric Acid-Lime (#e4f222) CTA flashlight accent
/// - 3-radius vocabulary: 6px (buttons/inputs), 12px (cards/modals), 9999px (pills), 4px (badges)
class LinearPalette {
  // Surfaces (Dark)
  static const Color voidBg = Color(0xFF08090A);        // --color-void (Canvas default)
  static const Color carbon = Color(0xFF0F1011);        // --color-carbon (Card surfaces, nav bars)
  static const Color obsidian = Color(0xFF161718);      // --color-obsidian (Elevated panels, modals)
  static const Color slate = Color(0xFF23252A);         // --surface-slate (Interactive hover, surface tint)

  // Structural Edges & Hairline Borders
  static const Color graphite = Color(0xFF23252A);      // --color-graphite (Hairline borders, dividers)
  static const Color smoke = Color(0xFF383B3F);         // --color-smoke (Higher contrast section dividers)

  // Typography Scales (Monochrome Paper to Ash)
  static const Color paper = Color(0xFFFFFFFF);         // --color-paper (Headings, primary emphasis)
  static const Color bone = Color(0xFFE5E5E6);          // --color-bone (High-contrast button text, near-white)
  static const Color mist = Color(0xFFD0D6E0);          // --color-mist (Body text, secondary headings, button text)
  static const Color fog = Color(0xFF8A8F98);           // --color-fog (Tertiary text, placeholders, inactive icons)
  static const Color ash = Color(0xFF62666D);           // --color-ash (Muted body text, secondary metadata)

  // Single Electric Flashlight Accent
  static const Color acidLime = Color(0xFFE4F222);      // --color-acid-lime (Primary CTA button, active nav)

  // Supporting Semantic Punctuation (not used for primary actions)
  static const Color pulseGreen = Color(0xFF27A644);    // --color-pulse-green (Live status, success)
  static const Color coralRed = Color(0xFFEB5757);      // --color-coral-red (Error, disconnect, warning)
  static const Color signalTeal = Color(0xFF02B8CC);    // --color-signal-teal (Informational telemetry)
  static const Color irisViolet = Color(0xFF6366F1);    // --color-iris-violet (Tag/badge fills)
  static const Color lavender = Color(0xFF8B5CF6);      // --color-lavender (Secondary tags)

  static const Color oledBlack = Color(0xFF000000);     // Pure #000000 black for camera viewports
}

/// Backwards-compatible alias for existing codebase references.
class KoePalette {
  static const Color darkCanvas = LinearPalette.voidBg;
  static const Color darkSurface = LinearPalette.carbon;
  static const Color darkSurfaceElevated = LinearPalette.obsidian;
  static const Color darkBorder = LinearPalette.graphite;
  static const Color darkTextMain = LinearPalette.paper;
  static const Color darkTextBody = LinearPalette.mist;
  static const Color darkTextMuted = LinearPalette.fog;
  static const Color darkTextAsh = LinearPalette.ash;

  static const Color accentLime = LinearPalette.acidLime;
  static const Color accentCyan = LinearPalette.signalTeal;
  static const Color accentEmerald = LinearPalette.pulseGreen;
  static const Color accentAmber = LinearPalette.acidLime;
  static const Color accentCoral = LinearPalette.coralRed;
  static const Color oledBlack = LinearPalette.oledBlack;

  // Light studio palette
  static const Color lightCanvas = Color(0xFFF7F8FA);
  static const Color lightSurface = Color(0xFFFFFFFF);
  static const Color lightSurfaceElevated = Color(0xFFEEF0F4);
  static const Color lightBorder = Color(0xFFE1E4EA);
  static const Color lightTextMain = Color(0xFF0F1115);
  static const Color lightTextMuted = Color(0xFF6B7382);
}

/// Theme-aware semantic color resolver.
/// Dynamically returns the correct Linear design tokens according to current Brightness.
class AppThemeColors {
  final bool isDark;
  final Color? customAccent;

  const AppThemeColors(this.isDark, {this.customAccent});

  factory AppThemeColors.of(BuildContext context, {Color? customAccent}) {
    return AppThemeColors(
      Theme.of(context).brightness == Brightness.dark,
      customAccent: customAccent,
    );
  }

  // Surfaces
  Color get canvas => isDark ? LinearPalette.voidBg : const Color(0xFFF7F8FA);
  Color get surface => isDark ? LinearPalette.carbon : const Color(0xFFFFFFFF);
  Color get surfaceElevated => isDark ? LinearPalette.obsidian : const Color(0xFFEEF0F4);
  Color get surfaceHighlight => isDark ? const Color(0xFF23252A) : const Color(0xFFE2E5EB);

  // Structural Hairline Borders
  Color get border => isDark ? LinearPalette.graphite : const Color(0xFFE1E4EA);
  Color get borderSmoke => isDark ? LinearPalette.smoke : const Color(0xFFCDD2DC);

  // Typography
  Color get textMain => isDark ? LinearPalette.paper : const Color(0xFF0F1115);
  Color get textBody => isDark ? LinearPalette.mist : const Color(0xFF383E48);
  Color get textMuted => isDark ? LinearPalette.fog : const Color(0xFF6B7382);
  Color get textAsh => isDark ? LinearPalette.ash : const Color(0xFF98A2B0);

  // Flashlight Accent
  Color get primaryAccent => LinearPalette.acidLime;
  Color get onPrimaryAccent => const Color(0xFF08090A);

  // Supporting Semantic Accents (customAccent overrides icon accent)
  Color get pulseGreen => customAccent ?? LinearPalette.pulseGreen;
  Color get coralRed => LinearPalette.coralRed;
  Color get signalTeal => LinearPalette.signalTeal;
  Color get oledBlack => LinearPalette.oledBlack;
}

class KoeStreamTheme {
  static const String uiFontFamily = 'Inter';
  static const String monoFontFamily = 'Berkeley Mono';

  // Linear Type Scale font weights (capped at w590 / FontWeight.w600 - NO 700+ heavy bold)
  static const FontWeight weightLight = FontWeight.w300;
  static const FontWeight weightRegular = FontWeight.w400;
  static const FontWeight weightW510 = FontWeight.w500;
  static const FontWeight weightW590 = FontWeight.w600;

  static ThemeData dark() => _buildTheme(brightness: Brightness.dark);
  static ThemeData light() => _buildTheme(brightness: Brightness.light);

  static ThemeData _buildTheme({required Brightness brightness}) {
    final isDark = brightness == Brightness.dark;
    final colors = AppThemeColors(isDark);

    final colorScheme = ColorScheme(
      brightness: brightness,
      primary: colors.primaryAccent,
      onPrimary: colors.onPrimaryAccent,
      secondary: colors.pulseGreen,
      onSecondary: Colors.white,
      error: colors.coralRed,
      onError: Colors.white,
      surface: colors.surface,
      onSurface: colors.textMain,
    );

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      scaffoldBackgroundColor: colors.canvas,
      colorScheme: colorScheme,
      fontFamily: uiFontFamily,
      fontFamilyFallback: const [
        'ui-sans-serif',
        'system-ui',
        '-apple-system',
        'BlinkMacSystemFont',
        'Segoe UI',
        'Roboto',
        'sans-serif',
      ],
      dividerColor: colors.border,
      dividerTheme: DividerThemeData(
        color: colors.border,
        thickness: 1,
        space: 1,
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: colors.canvas,
        foregroundColor: colors.textMain,
        elevation: 0,
        scrolledUnderElevation: 0,
        iconTheme: IconThemeData(color: colors.textBody),
        titleTextStyle: TextStyle(
          fontFamily: uiFontFamily,
          fontSize: 16,
          fontWeight: weightW590,
          color: colors.textMain,
          letterSpacing: -0.288,
        ),
      ),
      cardTheme: CardThemeData(
        color: colors.surface,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: colors.border, width: 1),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: colors.surface,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: colors.border, width: 1),
        ),
        titleTextStyle: TextStyle(
          fontFamily: uiFontFamily,
          fontSize: 16,
          fontWeight: weightW590,
          color: colors.textMain,
          letterSpacing: -0.288,
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: colors.surface,
        elevation: 0,
        dragHandleColor: colors.border,
        shape: RoundedRectangleBorder(
          borderRadius: const BorderRadius.vertical(top: Radius.circular(12)),
          side: BorderSide(color: colors.border, width: 1),
        ),
      ),
      drawerTheme: DrawerThemeData(
        backgroundColor: colors.surface,
        elevation: 0,
        shape: RoundedRectangleBorder(
          side: BorderSide(color: colors.border, width: 1),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: colors.surfaceElevated,
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
        hintStyle: TextStyle(
          color: colors.textMuted,
          fontSize: 13,
          fontWeight: weightRegular,
        ),
        labelStyle: TextStyle(
          color: colors.textBody,
          fontSize: 13,
          fontWeight: weightRegular,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(6),
          borderSide: BorderSide(color: colors.border, width: 1),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(6),
          borderSide: BorderSide(color: colors.border, width: 1),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(6),
          borderSide: BorderSide(
            color: colors.textMain,
            width: 1,
          ),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: colors.primaryAccent,
          foregroundColor: colors.onPrimaryAccent,
          elevation: 0,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(6),
          ),
          textStyle: const TextStyle(
            fontFamily: uiFontFamily,
            fontSize: 13.5,
            fontWeight: weightW590,
            letterSpacing: -0.165,
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          backgroundColor: Colors.transparent,
          foregroundColor: colors.textBody,
          elevation: 0,
          side: BorderSide(color: colors.border, width: 1),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(6),
          ),
          textStyle: const TextStyle(
            fontFamily: uiFontFamily,
            fontSize: 13,
            fontWeight: weightW510,
            letterSpacing: -0.1,
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: colors.textBody,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(6),
          ),
          textStyle: const TextStyle(
            fontFamily: uiFontFamily,
            fontSize: 13,
            fontWeight: weightW510,
          ),
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: colors.surfaceElevated,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(6),
          side: BorderSide(color: colors.border, width: 1),
        ),
        labelStyle: TextStyle(
          color: colors.textBody,
          fontSize: 12,
          fontWeight: weightRegular,
        ),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return colors.onPrimaryAccent;
          }
          return colors.textMuted;
        }),
        trackColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return colors.primaryAccent;
          }
          return colors.surfaceHighlight;
        }),
        trackOutlineColor: WidgetStateProperty.all(Colors.transparent),
      ),
      sliderTheme: SliderThemeData(
        activeTrackColor: colors.primaryAccent,
        inactiveTrackColor: colors.surfaceHighlight,
        thumbColor: colors.textMain,
        overlayColor: colors.primaryAccent.withValues(alpha: 0.15),
        trackHeight: 3,
      ),
      textTheme: TextTheme(
        headlineMedium: TextStyle(
          color: colors.textMain,
          fontSize: 24,
          fontWeight: weightW590,
          letterSpacing: -0.288,
          height: 1.33,
        ),
        titleMedium: TextStyle(
          color: colors.textMain,
          fontSize: 15,
          fontWeight: weightW590,
          letterSpacing: -0.165,
          height: 1.3,
        ),
        bodyMedium: TextStyle(
          color: colors.textBody,
          fontSize: 13.5,
          fontWeight: weightRegular,
          letterSpacing: -0.1,
          height: 1.5,
        ),
        bodySmall: TextStyle(
          color: colors.textMuted,
          fontSize: 12,
          fontWeight: weightRegular,
          height: 1.4,
        ),
        labelSmall: TextStyle(
          color: colors.textMuted,
          fontSize: 11,
          fontFamily: monoFontFamily,
          fontWeight: weightW510,
          letterSpacing: -0.13,
        ),
      ),
    );
  }

  /// Technical Monospace text style for telemetry, fingerprints, IPs, and ports.
  static TextStyle mono({
    BuildContext? context,
    double fontSize = 12,
    Color? color,
    FontWeight fontWeight = weightW510,
    double? letterSpacing,
  }) {
    Color defaultColor = LinearPalette.mist;
    if (context != null) {
      defaultColor = AppThemeColors.of(context).textBody;
    }
    return TextStyle(
      fontFamily: monoFontFamily,
      fontFamilyFallback: const [
        'JetBrains Mono',
        'ui-monospace',
        'SFMono-Regular',
        'Menlo',
        'Monaco',
        'Consolas',
        'monospace',
      ],
      fontSize: fontSize,
      color: color ?? defaultColor,
      fontWeight: fontWeight,
      letterSpacing: letterSpacing ?? (-0.013 * fontSize),
    );
  }

  /// Linear Display / Heading text style with signature tight tracking.
  static TextStyle heading({
    BuildContext? context,
    double fontSize = 16,
    Color? color,
    FontWeight fontWeight = weightW590,
  }) {
    final tracking = fontSize >= 48
        ? (-0.022 * fontSize)
        : (fontSize >= 20 ? (-0.012 * fontSize) : -0.165);
    Color defaultColor = LinearPalette.paper;
    if (context != null) {
      defaultColor = AppThemeColors.of(context).textMain;
    }
    return TextStyle(
      fontFamily: uiFontFamily,
      fontSize: fontSize,
      color: color ?? defaultColor,
      fontWeight: fontWeight,
      letterSpacing: tracking,
    );
  }
}

/// Precision Linear Card surface with floating elevation and hairline border.
class KoeCard extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final Color? borderColor;
  final Color? backgroundColor;
  final bool isElevated;
  final double borderRadius;
  final Gradient? gradient;
  final List<BoxShadow>? customShadows;

  const KoeCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(20),
    this.borderColor,
    this.backgroundColor,
    this.isElevated = false,
    this.borderRadius = 12,
    this.gradient,
    this.customShadows,
  });

  @override
  Widget build(BuildContext context) {
    final colors = AppThemeColors.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bg = backgroundColor ??
        (isElevated ? colors.surfaceElevated : colors.surface);

    return Container(
      decoration: BoxDecoration(
        color: gradient == null ? bg : null,
        gradient: gradient,
        borderRadius: BorderRadius.circular(borderRadius),
        border: Border.all(
          color: borderColor ?? (isElevated ? colors.borderSmoke : colors.border),
          width: 1,
        ),
        boxShadow: customShadows ?? [
          BoxShadow(
            color: isDark
                ? Colors.black.withValues(alpha: isElevated ? 0.38 : 0.22)
                : const Color(0x0C0F1115),
            blurRadius: isElevated ? 18 : 10,
            offset: Offset(0, isElevated ? 5 : 2),
          ),
          if (isDark)
            BoxShadow(
              color: Colors.white.withValues(alpha: 0.015),
              blurRadius: 1,
              offset: const Offset(0, 1),
            ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Material(
        color: Colors.transparent,
        child: Padding(
          padding: padding,
          child: child,
        ),
      ),
    );
  }
}

/// Linear Telemetry / Status Badge.
/// Uses 4px radius (or 9999px pill), 1px subtle border, and Berkeley Mono typography.
class KoeStatusBadge extends StatelessWidget {
  final String label;
  final Color color;
  final IconData? icon;
  final bool isPill;

  const KoeStatusBadge({
    super.key,
    required this.label,
    required this.color,
    this.icon,
    this.isPill = false,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: isDark ? 0.08 : 0.12),
        borderRadius: BorderRadius.circular(isPill ? 9999 : 4),
        border: Border.all(
          color: color.withValues(alpha: isDark ? 0.35 : 0.45),
          width: 1,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 11, color: color),
            const SizedBox(width: 4),
          ] else ...[
            Container(
              width: 5,
              height: 5,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            ),
            const SizedBox(width: 5),
          ],
          Text(
            label,
            style: KoeStreamTheme.mono(
              context: context,
              fontSize: 10.5,
              color: color,
              fontWeight: KoeStreamTheme.weightW590,
              letterSpacing: 0.2,
            ),
          ),
        ],
      ),
    );
  }
}

/// Linear Primary Action Button (Acid Lime Flashlight CTA).
/// Exactly conforms to DESIGN.md:
/// Background #e4f222, text #08090a, border-radius 6px, padding 10px 16px, weight 510.
class LinearPrimaryButton extends StatelessWidget {
  final VoidCallback? onPressed;
  final Widget? icon;
  final String label;
  final bool isLoading;

  const LinearPrimaryButton({
    super.key,
    required this.onPressed,
    this.icon,
    required this.label,
    this.isLoading = false,
  });

  @override
  Widget build(BuildContext context) {
    final colors = AppThemeColors.of(context);
    final isLight = Theme.of(context).brightness == Brightness.light;
    return FilledButton(
      style: FilledButton.styleFrom(
        backgroundColor: colors.primaryAccent,
        foregroundColor: colors.onPrimaryAccent,
        disabledBackgroundColor: colors.surfaceHighlight,
        disabledForegroundColor: colors.textAsh,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(6),
          side: isLight
              ? const BorderSide(color: Color(0xFFC4D200), width: 1)
              : BorderSide.none,
        ),
        elevation: 0,
      ),
      onPressed: isLoading ? null : onPressed,
      child: isLoading
          ? SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: colors.onPrimaryAccent,
              ),
            )
          : Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (icon != null) ...[
                  icon!,
                  const SizedBox(width: 8),
                ],
                Text(
                  label,
                  style: TextStyle(
                    fontFamily: KoeStreamTheme.uiFontFamily,
                    fontSize: 13.5,
                    fontWeight: KoeStreamTheme.weightW590,
                    letterSpacing: -0.165,
                    color: colors.onPrimaryAccent,
                  ),
                ),
              ],
            ),
    );
  }
}

/// Linear Ghost / Outline Button (Secondary neutral action).
/// Transparent background, border 1px #23252a, text #d0d6e0, border-radius 6px.
class LinearGhostButton extends StatelessWidget {
  final VoidCallback? onPressed;
  final Widget? icon;
  final String label;
  final Color? textColor;
  final Color? borderColor;

  const LinearGhostButton({
    super.key,
    required this.onPressed,
    this.icon,
    required this.label,
    this.textColor,
    this.borderColor,
  });

  @override
  Widget build(BuildContext context) {
    final colors = AppThemeColors.of(context);
    final textCol = textColor ?? colors.textBody;
    final borderCol = borderColor ?? colors.border;
    return OutlinedButton(
      style: OutlinedButton.styleFrom(
        backgroundColor: Colors.transparent,
        foregroundColor: textCol,
        side: BorderSide(color: borderCol, width: 1),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(6),
        ),
      ),
      onPressed: onPressed,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (icon != null) ...[
            icon!,
            const SizedBox(width: 6),
          ],
          Text(
            label,
            style: TextStyle(
              fontFamily: KoeStreamTheme.uiFontFamily,
              fontSize: 13,
              fontWeight: KoeStreamTheme.weightW510,
              letterSpacing: -0.1,
              color: textCol,
            ),
          ),
        ],
      ),
    );
  }
}

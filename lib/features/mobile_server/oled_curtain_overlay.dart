import 'package:flutter/material.dart';
import '../../core/i18n/app_localizations.dart';
import '../../core/theme/koestream_theme.dart';

/// Pure #000000 OLED screen blackout overlay for thermal/battery savings
/// during active streaming. Double-tap anywhere to unlock.
class OledCurtainOverlay extends StatelessWidget {
  final VoidCallback onUnlock;
  final String activeUri;

  const OledCurtainOverlay({
    super.key,
    required this.onUnlock,
    required this.activeUri,
  });

  @override
  Widget build(BuildContext context) {
    final i18n = AppLocalizations.of(context);
    return GestureDetector(
      key: const Key('oled_curtain_overlay'),
      behavior: HitTestBehavior.opaque,
      onDoubleTap: onUnlock,
      child: Container(
        color: LinearPalette.oledBlack,
        width: double.infinity,
        height: double.infinity,
        padding: const EdgeInsets.all(24),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.bedtime_outlined,
                size: 32,
                color: LinearPalette.ash.withValues(alpha: 0.65),
              ),
              const SizedBox(height: 16),
              Text(
                i18n.tr('oled_curtain_hint'),
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: LinearPalette.ash.withValues(alpha: 0.8),
                  fontSize: 13,
                  fontWeight: KoeStreamTheme.weightW510,
                  letterSpacing: -0.1,
                ),
              ),
              if (activeUri.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  activeUri,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontFamily: KoeStreamTheme.monoFontFamily,
                    color: LinearPalette.ash.withValues(alpha: 0.5),
                    fontSize: 11,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

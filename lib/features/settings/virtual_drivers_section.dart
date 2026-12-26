import 'package:flutter/material.dart';
import '../../core/bridge/koestream_client.dart';
import '../../core/i18n/app_localizations.dart';
import '../../core/theme/koestream_theme.dart';

/// Virtual Camera & Virtual Audio Driver status/management section in Settings.
class VirtualDriversSection extends StatelessWidget {
  final FfiVirtualDriverStatus status;
  final bool keepAlive;
  final ValueChanged<bool> onKeepAliveChanged;
  final VoidCallback onRestartVcam;
  final VoidCallback onRescanAudio;

  const VirtualDriversSection({
    super.key,
    required this.status,
    required this.keepAlive,
    required this.onKeepAliveChanged,
    required this.onRestartVcam,
    required this.onRescanAudio,
  });

  @override
  Widget build(BuildContext context) {
    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              i18n.tr('settings_drivers_title'),
              style: TextStyle(
                color: colors.textMain,
                fontSize: 14,
                fontWeight: KoeStreamTheme.weightW590,
              ),
            ),
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: Text(
                i18n.tr('vcam_keep_alive'),
                style: TextStyle(color: colors.textBody, fontSize: 13),
              ),
              subtitle: Text(
                i18n.tr('vcam_keep_alive_desc'),
                style: TextStyle(color: colors.textMuted, fontSize: 11),
              ),
              value: keepAlive,
              onChanged: onKeepAliveChanged,
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: onRestartVcam,
                  icon: const Icon(Icons.videocam_outlined, size: 16),
                  label: Text(i18n.tr('settings_vcam_restart')),
                ),
                OutlinedButton.icon(
                  onPressed: onRescanAudio,
                  icon: const Icon(Icons.refresh_rounded, size: 16),
                  label: Text(i18n.tr('settings_vmic_rescan')),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              'VCam: ${status.vcamBackendName} (${status.vcamAvailable ? "OK" : "Unavailable"})',
              style: TextStyle(
                fontFamily: KoeStreamTheme.monoFontFamily,
                fontSize: 11,
                color: status.vcamAvailable ? colors.pulseGreen : colors.textMuted,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              status.virtualAudioAvailable
                  ? '${i18n.tr('settings_vmic_rescanned_found')}: ${status.virtualAudioDeviceName}'
                  : i18n.tr('settings_vmic_missing_title'),
              style: TextStyle(
                color: status.virtualAudioAvailable
                    ? colors.pulseGreen
                    : colors.textMuted,
                fontSize: 12,
                fontWeight: KoeStreamTheme.weightW510,
              ),
            ),
            if (!status.virtualAudioAvailable) ...[
              const SizedBox(height: 4),
              Text(
                i18n.tr('settings_vmic_missing_desc'),
                style: TextStyle(color: colors.textMuted, fontSize: 11),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

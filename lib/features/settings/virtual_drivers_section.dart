import 'package:flutter/material.dart';
import '../../core/bridge/koestream_client.dart';
import '../../core/i18n/app_localizations.dart';
import '../../core/theme/koe_hairline_controls.dart';
import '../../core/theme/koestream_theme.dart';

/// Shared helper confirmation dialog before running `winget install VB-Audio.Voicemeeter`.
Future<void> showVoiceMeeterWingetConfirmDialog(
  BuildContext context, {
  required VoidCallback onConfirm,
}) async {
  final i18n = AppLocalizations.of(context);
  final colors = AppThemeColors.of(context);
  await showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(i18n.tr('vmic_winget_confirm_title')),
      content: Text(
        i18n.tr('vmic_winget_confirm_body'),
        style: TextStyle(color: colors.textBody, fontSize: 13, height: 1.4),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: Text(i18n.tr('cancel_btn')),
        ),
        FilledButton(
          onPressed: () {
            Navigator.of(ctx).pop();
            onConfirm();
          },
          child: Text(i18n.tr('vmic_winget_confirm_action')),
        ),
      ],
    ),
  );
}

/// Virtual Camera & Virtual Audio Driver status/management section in Settings.
class VirtualDriversSection extends StatelessWidget {
  final FfiVirtualDriverStatus status;
  final bool keepAlive;
  final ValueChanged<bool> onKeepAliveChanged;
  final VoidCallback onRestartVcam;
  final VoidCallback onRescanAudio;
  final VoidCallback? onRegisterVcam;
  final VoidCallback? onOpenVbCable;
  final VoidCallback? onInstallVoiceMeeterWinget;

  const VirtualDriversSection({
    super.key,
    required this.status,
    required this.keepAlive,
    required this.onKeepAliveChanged,
    required this.onRestartVcam,
    required this.onRescanAudio,
    this.onRegisterVcam,
    this.onOpenVbCable,
    this.onInstallVoiceMeeterWinget,
  });

  @override
  Widget build(BuildContext context) {
    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        KoeSectionHeader(title: i18n.tr('settings_drivers_title')),
        KoeHairlineSwitch(
          title: i18n.tr('vcam_keep_alive'),
          subtitle: i18n.tr('vcam_keep_alive_desc'),
          value: keepAlive,
          onChanged: onKeepAliveChanged,
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            if (onRegisterVcam != null && !status.vcamAvailable)
              FilledButton.icon(
                key: const Key('register_vcam_btn'),
                onPressed: onRegisterVcam,
                icon: const Icon(Icons.build_rounded, size: 15),
                label: Text(i18n.tr('settings_vcam_register_btn')),
              )
            else if (onRegisterVcam != null)
              OutlinedButton.icon(
                key: const Key('register_vcam_btn'),
                onPressed: onRegisterVcam,
                icon: const Icon(Icons.build_outlined, size: 15),
                label: Text(i18n.tr('settings_vcam_register_btn')),
              ),
            OutlinedButton.icon(
              onPressed: onRestartVcam,
              icon: const Icon(Icons.videocam_outlined, size: 15),
              label: Text(i18n.tr('settings_vcam_restart')),
            ),
            OutlinedButton.icon(
              onPressed: onRescanAudio,
              icon: const Icon(Icons.refresh_rounded, size: 15),
              label: Text(i18n.tr('settings_vmic_rescan')),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Text(
          'VCam: ${status.vcamBackendName} (${status.vcamAvailable ? "OK" : "Unavailable"})',
          style: KoeStreamTheme.mono(
            context: context,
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
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (onOpenVbCable != null)
                OutlinedButton.icon(
                  key: const Key('open_vbcable_btn'),
                  onPressed: onOpenVbCable,
                  icon: const Icon(Icons.open_in_new_rounded, size: 14),
                  label: Text(i18n.tr('vmic_download_vbcable_btn')),
                ),
              if (onInstallVoiceMeeterWinget != null)
                OutlinedButton.icon(
                  key: const Key('install_voicemeeter_winget_btn'),
                  onPressed: () => showVoiceMeeterWingetConfirmDialog(
                    context,
                    onConfirm: onInstallVoiceMeeterWinget!,
                  ),
                  icon: const Icon(Icons.terminal_rounded, size: 14),
                  label: Text(i18n.tr('vmic_install_winget_btn')),
                ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            i18n.tr('vmic_license_note'),
            style: TextStyle(color: colors.textAsh, fontSize: 10.5),
          ),
        ],
      ],
    );
  }
}

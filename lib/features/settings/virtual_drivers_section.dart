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
  final VoidCallback onRestartVcam;
  final VoidCallback onRescanAudio;
  final VoidCallback? onRegisterVcam;
  final VoidCallback? onOpenVbCable;
  final VoidCallback? onInstallVoiceMeeterWinget;
  final VoidCallback? onOpenVirtualMicGuide;

  const VirtualDriversSection({
    super.key,
    required this.status,
    required this.onRestartVcam,
    required this.onRescanAudio,
    this.onRegisterVcam,
    this.onOpenVbCable,
    this.onInstallVoiceMeeterWinget,
    this.onOpenVirtualMicGuide,
  });

  Widget _statusChip(
    BuildContext context, {
    required String label,
    required Color color,
  }) {
    final colors = AppThemeColors.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(2),
        border: Border.all(color: colors.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              label,
              overflow: TextOverflow.ellipsis,
              style: KoeStreamTheme.mono(
                context: context,
                fontSize: 10.5,
                color: colors.textBody,
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        KoeSectionHeader(title: i18n.tr('settings_drivers_title')),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            _statusChip(
              context,
              label:
                  '${i18n.tr(status.vcamAvailable ? 'av_status_vcam_active' : 'av_status_vcam_inactive')} · ${status.vcamBackendName}',
              color: status.vcamAvailable ? colors.pulseGreen : colors.textAsh,
            ),
            _statusChip(
              context,
              label: status.virtualAudioAvailable
                  ? i18n.tr(
                      'settings_vmic_chip_ready',
                      params: {'name': status.virtualAudioDeviceName},
                    )
                  : i18n.tr('settings_vmic_chip_missing'),
              color: status.virtualAudioAvailable
                  ? colors.pulseGreen
                  : colors.textAsh,
            ),
          ],
        ),
        const SizedBox(height: 12),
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
            if (onOpenVirtualMicGuide != null)
              OutlinedButton.icon(
                key: const Key('debug_open_vmic_guide_btn'),
                onPressed: onOpenVirtualMicGuide,
                icon: const Icon(Icons.help_outline_rounded, size: 15),
                label: Text(i18n.tr('vmic_banner_guide_btn')),
              ),
          ],
        ),
        if (!status.virtualAudioAvailable) ...[
          const SizedBox(height: 10),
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

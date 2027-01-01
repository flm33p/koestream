import 'package:flutter/material.dart';
import '../../core/bridge/desktop_controller.dart';
import '../../core/i18n/app_localizations.dart';
import '../../core/theme/koestream_theme.dart';

/// Beginner-friendly 3-step guide to install and select VB-CABLE on Windows.
class VirtualMicGuideDialog extends StatelessWidget {
  final DesktopController controller;

  const VirtualMicGuideDialog({super.key, required this.controller});

  static Future<void> show(
    BuildContext context,
    DesktopController controller,
  ) {
    return showDialog<void>(
      context: context,
      builder: (_) => VirtualMicGuideDialog(controller: controller),
    );
  }

  Widget _stepRow(
    BuildContext context, {
    required String number,
    required String title,
    required String description,
    Widget? action,
  }) {
    final colors = AppThemeColors.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 24,
            height: 24,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: colors.primaryAccent.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(2),
              border: Border.all(
                color: colors.primaryAccent.withValues(alpha: 0.45),
              ),
            ),
            child: Text(
              number,
              style: KoeStreamTheme.mono(
                context: context,
                fontSize: 11.5,
                color: colors.primaryAccent,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: colors.textMain,
                    fontSize: 13.5,
                    fontWeight: KoeStreamTheme.weightW590,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  description,
                  style: TextStyle(
                    color: colors.textMuted,
                    fontSize: 12,
                    height: 1.4,
                  ),
                ),
                if (action != null) ...[
                  const SizedBox(height: 8),
                  action,
                ],
              ],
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

    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final detected = controller.driverStatus.virtualAudioAvailable;
        final deviceName = controller.driverStatus.virtualAudioDeviceName;

        return AlertDialog(
          key: const Key('virtual_mic_guide_dialog'),
          title: Text(i18n.tr('vmic_guide_title')),
          content: SizedBox(
            width: 480,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    i18n.tr('vmic_guide_intro'),
                    style: TextStyle(
                      color: colors.textBody,
                      fontSize: 12.5,
                      height: 1.4,
                    ),
                  ),
                  const SizedBox(height: 16),
                  _stepRow(
                    context,
                    number: '1',
                    title: i18n.tr('vmic_guide_step1_title'),
                    description: i18n.tr('vmic_guide_step1_desc'),
                    action: FilledButton.icon(
                      key: const Key('vmic_guide_download_btn'),
                      onPressed: controller.openVbCableDownloadPage,
                      icon: const Icon(Icons.open_in_new_rounded, size: 15),
                      label: Text(i18n.tr('vmic_download_vbcable_btn')),
                    ),
                  ),
                  _stepRow(
                    context,
                    number: '2',
                    title: i18n.tr('vmic_guide_step2_title'),
                    description: i18n.tr('vmic_guide_step2_desc'),
                    action: Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        OutlinedButton.icon(
                          key: const Key('vmic_guide_rescan_btn'),
                          onPressed: controller.refreshVirtualDrivers,
                          icon: const Icon(Icons.refresh_rounded, size: 15),
                          label: Text(i18n.tr('vmic_guide_recheck_btn')),
                        ),
                        if (detected)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: colors.pulseGreen.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(2),
                              border: Border.all(
                                color: colors.pulseGreen.withValues(alpha: 0.45),
                              ),
                            ),
                            child: Text(
                              '✓ ${i18n.tr('settings_vmic_rescanned_found')}: $deviceName',
                              style: TextStyle(
                                color: colors.pulseGreen,
                                fontSize: 11.5,
                                fontWeight: KoeStreamTheme.weightW510,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  _stepRow(
                    context,
                    number: '3',
                    title: i18n.tr('vmic_guide_step3_title'),
                    description: i18n.tr('vmic_guide_step3_desc'),
                    action: TextButton.icon(
                      key: const Key('vmic_guide_sound_settings_btn'),
                      onPressed: controller.openWindowsSoundSettings,
                      icon: const Icon(Icons.tune_rounded, size: 15),
                      label: Text(i18n.tr('vmic_open_sound_settings_btn')),
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              key: const Key('vmic_guide_dismiss_btn'),
              onPressed: () {
                controller.setDismissedVirtualMicGuide(true);
                Navigator.of(context).pop();
              },
              child: Text(
                i18n.tr('vmic_guide_camera_only_btn'),
                style: TextStyle(color: colors.textMuted),
              ),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(i18n.tr('close_btn')),
            ),
          ],
        );
      },
    );
  }
}

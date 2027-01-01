import 'package:flutter/material.dart';
import '../../core/bridge/koestream_client.dart';
import '../../core/i18n/app_localizations.dart';
import '../../core/theme/koe_hairline_controls.dart';
import '../../core/theme/koestream_theme.dart';
import '../settings/virtual_drivers_section.dart';

/// Audio VU meter, gain slider, mute toggle, speaker monitor, and output selector.
class AudioVuControls extends StatelessWidget {
  final double vuRms;
  final int gainPct;
  final bool muted;
  final bool monitorOnSpeakers;
  final FfiVirtualDriverStatus driverStatus;
  final String? selectedOutputId;
  final ValueChanged<int> onGainChanged;
  final VoidCallback onToggleMute;
  final ValueChanged<bool> onMonitorChanged;
  final ValueChanged<String?> onOutputSelected;
  final VoidCallback? onOpenVbCable;
  final VoidCallback? onInstallVoiceMeeterWinget;
  final VoidCallback? onOpenSoundSettings;
  final bool showWinHDictationTip;

  const AudioVuControls({
    super.key,
    required this.vuRms,
    required this.gainPct,
    required this.muted,
    required this.monitorOnSpeakers,
    required this.driverStatus,
    required this.selectedOutputId,
    required this.onGainChanged,
    required this.onToggleMute,
    required this.onMonitorChanged,
    required this.onOutputSelected,
    this.onOpenVbCable,
    this.onInstallVoiceMeeterWinget,
    this.onOpenSoundSettings,
    this.showWinHDictationTip = false,
  });

  @override
  Widget build(BuildContext context) {
    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context);
    final clampedVu = muted ? 0.0 : vuRms.clamp(0.0, 1.0);
    final hasVoice = clampedVu > 0.04;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        KoeSectionHeader(
          title: i18n.tr('av_test_audio_title'),
          trailing: Text(
            hasVoice
                ? i18n.tr('av_test_voice_detected')
                : i18n.tr('av_test_silence'),
            style: KoeStreamTheme.mono(
              context: context,
              color: hasVoice ? colors.pulseGreen : colors.textAsh,
              fontSize: 10.5,
            ),
          ),
        ),
        const SizedBox(height: 12),
        ClipRRect(
          borderRadius: BorderRadius.circular(2),
          child: LinearProgressIndicator(
            value: clampedVu,
            minHeight: 8,
            backgroundColor: colors.surfaceElevated,
            color: clampedVu > 0.85
                ? colors.coralRed
                : (clampedVu > 0.04 ? colors.pulseGreen : colors.textAsh),
          ),
        ),
        const SizedBox(height: 14),
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${i18n.tr('mic_gain_label')}: ${muted ? i18n.tr('mic_muted_pct') : "$gainPct%"}',
                    style: TextStyle(color: colors.textBody, fontSize: 12),
                  ),
                  Slider(
                    value: gainPct.clamp(0, 400).toDouble(),
                    min: 0,
                    max: 400,
                    divisions: 80,
                    onChanged: (v) => onGainChanged(v.round()),
                  ),
                ],
              ),
            ),
            OutlinedButton.icon(
              onPressed: onToggleMute,
              icon: Icon(
                muted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
                size: 16,
              ),
              label: Text(muted ? 'Unmute' : 'Mute'),
            ),
          ],
        ),
        KoeHairlineSwitch(
          title: i18n.tr('av_test_listen_mic'),
          subtitle: monitorOnSpeakers
              ? i18n.tr('av_test_listen_mic_on')
              : i18n.tr('av_test_listen_mic_sub'),
          value: monitorOnSpeakers,
          onChanged: onMonitorChanged,
        ),
        if (driverStatus.audioOutputs.isNotEmpty) ...[
          const SizedBox(height: 8),
          DropdownButtonFormField<String>(
            initialValue: driverStatus.audioOutputs
                    .any((d) => d.id == selectedOutputId)
                ? selectedOutputId
                : driverStatus.audioOutputs.first.id,
            decoration: InputDecoration(
              labelText: i18n.tr('settings_vmic_target'),
            ),
            items: driverStatus.audioOutputs
                .map((d) => DropdownMenuItem(value: d.id, child: Text(d.name)))
                .toList(),
            onChanged: onOutputSelected,
          ),
        ] else ...[
          const SizedBox(height: 6),
          Text(
            i18n.tr('av_test_gain_no_driver'),
            style: TextStyle(color: colors.textMuted, fontSize: 11),
          ),
          if (!driverStatus.virtualAudioAvailable &&
              (onOpenVbCable != null || onInstallVoiceMeeterWinget != null)) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (onOpenVbCable != null)
                  OutlinedButton.icon(
                    onPressed: onOpenVbCable,
                    icon: const Icon(Icons.open_in_new_rounded, size: 14),
                    label: Text(i18n.tr('vmic_download_vbcable_btn')),
                  ),
                if (onInstallVoiceMeeterWinget != null)
                  OutlinedButton.icon(
                    onPressed: () => showVoiceMeeterWingetConfirmDialog(
                      context,
                      onConfirm: onInstallVoiceMeeterWinget!,
                    ),
                    icon: const Icon(Icons.terminal_rounded, size: 14),
                    label: Text(i18n.tr('vmic_install_winget_btn')),
                  ),
              ],
            ),
          ],
        ],
        if (showWinHDictationTip) ...[
          const SizedBox(height: 14),
          Container(
            key: const Key('win_h_dictation_tip'),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: colors.surface,
              border: Border(
                left: BorderSide(color: colors.signalTeal, width: 2),
                top: BorderSide(color: colors.border),
                right: BorderSide(color: colors.border),
                bottom: BorderSide(color: colors.border),
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.keyboard_voice_outlined,
                  size: 18,
                  color: colors.signalTeal,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        i18n.tr('win_h_tip_title'),
                        style: TextStyle(
                          color: colors.textMain,
                          fontSize: 12.5,
                          fontWeight: KoeStreamTheme.weightW590,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        i18n.tr('win_h_tip_desc'),
                        style: TextStyle(
                          color: colors.textMuted,
                          fontSize: 11.5,
                          height: 1.35,
                        ),
                      ),
                      if (onOpenSoundSettings != null) ...[
                        const SizedBox(height: 6),
                        TextButton.icon(
                          style: TextButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            minimumSize: const Size(0, 28),
                          ),
                          onPressed: onOpenSoundSettings,
                          icon: const Icon(Icons.tune_rounded, size: 14),
                          label: Text(
                            i18n.tr('vmic_open_sound_settings_btn'),
                            style: const TextStyle(fontSize: 11.5),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

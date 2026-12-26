import 'package:flutter/material.dart';
import '../../core/bridge/koestream_client.dart';
import '../../core/i18n/app_localizations.dart';
import '../../core/theme/koestream_theme.dart';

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
  });

  @override
  Widget build(BuildContext context) {
    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context);
    final clampedVu = muted ? 0.0 : vuRms.clamp(0.0, 1.0);
    final hasVoice = clampedVu > 0.04;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 12,
              runSpacing: 4,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      muted ? Icons.mic_off_rounded : Icons.mic_rounded,
                      size: 18,
                      color: muted
                          ? colors.coralRed
                          : (hasVoice ? colors.pulseGreen : colors.textBody),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      i18n.tr('av_test_audio_title'),
                      style: TextStyle(
                        color: colors.textMain,
                        fontSize: 14,
                        fontWeight: KoeStreamTheme.weightW590,
                      ),
                    ),
                  ],
                ),
                Text(
                  hasVoice
                      ? i18n.tr('av_test_voice_detected')
                      : i18n.tr('av_test_silence'),
                  style: TextStyle(
                    color: hasVoice ? colors.pulseGreen : colors.textMuted,
                    fontSize: 11,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: clampedVu,
                minHeight: 10,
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
                        value: gainPct.toDouble(),
                        min: 0,
                        max: 200,
                        divisions: 40,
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
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: Text(
                i18n.tr('av_test_listen_mic'),
                style: TextStyle(color: colors.textBody, fontSize: 13),
              ),
              subtitle: Text(
                monitorOnSpeakers
                    ? i18n.tr('av_test_listen_mic_on')
                    : i18n.tr('av_test_listen_mic_sub'),
                style: TextStyle(color: colors.textMuted, fontSize: 11),
              ),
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
            ],
          ],
        ),
      ),
    );
  }
}

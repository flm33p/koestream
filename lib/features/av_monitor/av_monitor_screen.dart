import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../../core/bridge/desktop_controller.dart';
import '../../core/i18n/app_localizations.dart';
import '../../core/theme/koestream_theme.dart';
import 'audio_vu_controls.dart';
import 'benchmark_suite_dialog.dart';
import 'live_preview_surface.dart';
import 'local_dictation_panel.dart';

/// Desktop A/V Test Monitor tab with VCam/Audio status strip and quick Disconnect.
class AvMonitorScreen extends StatelessWidget {
  final DesktopController controller;

  const AvMonitorScreen({super.key, required this.controller});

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
          Text(
            label,
            style: KoeStreamTheme.mono(
              context: context,
              fontSize: 10.5,
              color: colors.textBody,
            ),
          ),
        ],
      ),
    );
  }

  String _audioStatusLabel(AppLocalizations i18n, DesktopController c) {
    if (c.audioMuted) return i18n.tr('av_status_audio_muted');
    if (c.monitorOnSpeakers) return i18n.tr('av_status_audio_speakers');
    final outputs = c.driverStatus.audioOutputs;
    if (c.selectedAudioOutputId != null) {
      for (final d in outputs) {
        if (d.id == c.selectedAudioOutputId) {
          return 'Audio: ${d.name}';
        }
      }
    }
    if (c.driverStatus.virtualAudioAvailable &&
        c.driverStatus.virtualAudioDeviceName.isNotEmpty) {
      return 'Audio: ${c.driverStatus.virtualAudioDeviceName}';
    }
    return i18n.tr('av_status_audio_none');
  }

  Color _audioStatusColor(AppThemeColors colors, DesktopController c) {
    if (c.audioMuted) return colors.coralRed;
    if (c.monitorOnSpeakers) return colors.primaryAccent;
    if (c.driverStatus.virtualAudioAvailable) return colors.pulseGreen;
    return colors.textAsh;
  }

  @override
  Widget build(BuildContext context) {
    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context);

    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final vcamOk = controller.driverStatus.vcamAvailable;
        return SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      i18n.tr('av_test_title'),
                      style: TextStyle(
                        color: colors.textMain,
                        fontSize: 20,
                        fontWeight: KoeStreamTheme.weightW590,
                        letterSpacing: -0.24,
                      ),
                    ),
                  ),
                  if (controller.isConnected) ...[
                    OutlinedButton.icon(
                      key: const Key('av_bench_btn'),
                      onPressed: () =>
                          BenchmarkSuiteDialog.show(context, controller),
                      icon: const Icon(Icons.speed_rounded, size: 15),
                      label: Text(
                        controller.isBenchmarking
                            ? '${i18n.tr('av_bench_running')} ${controller.benchmarkRemainingSecs}s'
                            : i18n.tr('av_bench_start'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      key: const Key('av_monitor_disconnect_btn'),
                      onPressed: controller.disconnect,
                      icon: Icon(
                        Icons.link_off_rounded,
                        size: 15,
                        color: colors.coralRed,
                      ),
                      label: Text(
                        i18n.tr('desktop_disconnect_btn'),
                        style: TextStyle(color: colors.coralRed),
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                key: const Key('av_monitor_status_strip'),
                spacing: 8,
                runSpacing: 6,
                children: [
                  _statusChip(
                    context,
                    label: i18n.tr(
                      vcamOk
                          ? 'av_status_vcam_active'
                          : 'av_status_vcam_inactive',
                    ),
                    color: vcamOk ? colors.pulseGreen : colors.textAsh,
                  ),
                  _statusChip(
                    context,
                    label: _audioStatusLabel(i18n, controller),
                    color: _audioStatusColor(colors, controller),
                  ),
                ],
              ),
              if (!controller.isConnected) ...[
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 12,
                  ),
                  decoration: BoxDecoration(
                    color: colors.surface,
                    border: Border(
                      left: BorderSide(color: colors.borderSmoke, width: 2),
                      top: BorderSide(color: colors.border),
                      right: BorderSide(color: colors.border),
                      bottom: BorderSide(color: colors.border),
                    ),
                  ),
                  child: Text(
                    i18n.tr('av_test_no_device'),
                    style: TextStyle(color: colors.textMuted, fontSize: 13),
                  ),
                ),
              ],
              const SizedBox(height: 20),
              LivePreviewSurface(
                frame: controller.latestPreviewFrame,
                telemetry: controller.telemetry,
                rotationQuarters: controller.rotationQuarters,
                mirror: controller.mirrorVideo,
                freeze: controller.freezeVideo,
                cover: controller.coverPreview,
                onRotate90: controller.rotate90,
                onResetRotation: controller.resetRotation,
                onToggleMirror: controller.toggleMirror,
                onToggleFreeze: controller.toggleFreeze,
                onToggleCover: controller.toggleCoverPreview,
              ),
              const SizedBox(height: 20),
              AudioVuControls(
                vuRms: controller.telemetry.audioVuRms,
                gainPct: controller.audioGainPct,
                muted: controller.audioMuted,
                monitorOnSpeakers: controller.monitorOnSpeakers,
                driverStatus: controller.driverStatus,
                selectedOutputId: controller.selectedAudioOutputId,
                onGainChanged: controller.setAudioGain,
                onToggleMute: controller.toggleMuteAudio,
                onMonitorChanged: controller.toggleMonitorOnSpeakers,
                onOutputSelected: controller.selectAudioOutput,
                onOpenVbCable: controller.openVbCableDownloadPage,
                onInstallVoiceMeeterWinget:
                    controller.launchVoiceMeeterWingetInstall,
                onOpenSoundSettings: controller.openWindowsSoundSettings,
                showWinHDictationTip: !kIsWeb && Platform.isWindows,
              ),
              const SizedBox(height: 20),
              LocalDictationPanel(
                controller: controller.dictationController,
                isConnected: controller.isConnected,
              ),
            ],
          ),
        );
      },
    );
  }
}

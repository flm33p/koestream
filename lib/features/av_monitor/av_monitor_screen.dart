import 'package:flutter/material.dart';
import '../../core/bridge/desktop_controller.dart';
import '../../core/i18n/app_localizations.dart';
import '../../core/theme/koestream_theme.dart';
import 'audio_vu_controls.dart';
import 'live_preview_surface.dart';

/// Desktop A/V Test Monitor tab.
class AvMonitorScreen extends StatelessWidget {
  final DesktopController controller;

  const AvMonitorScreen({super.key, required this.controller});

  @override
  Widget build(BuildContext context) {
    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context);

    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        return SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                i18n.tr('av_test_title'),
                style: TextStyle(
                  color: colors.textMain,
                  fontSize: 20,
                  fontWeight: KoeStreamTheme.weightW590,
                  letterSpacing: -0.24,
                ),
              ),
              if (!controller.isConnected) ...[
                const SizedBox(height: 12),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(
                      i18n.tr('av_test_no_device'),
                      style: TextStyle(color: colors.textMuted, fontSize: 13),
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 16),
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
              const SizedBox(height: 16),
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
              ),
            ],
          ),
        );
      },
    );
  }
}

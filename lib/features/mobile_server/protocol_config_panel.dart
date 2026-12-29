import 'package:flutter/material.dart';
import '../../core/bridge/koestream_client.dart';
import '../../core/i18n/app_localizations.dart';
import '../../core/theme/koe_hairline_controls.dart';
import '../../core/theme/koestream_theme.dart';

/// Hairline-styled essential camera & audio controls (always visible in config sheet).
class EssentialMediaConfigPanel extends StatelessWidget {
  final FfiStreamConfig config;
  final ValueChanged<FfiStreamConfig> onChanged;

  const EssentialMediaConfigPanel({
    super.key,
    required this.config,
    required this.onChanged,
  });

  Widget _subLabel(BuildContext context, String text) {
    final colors = AppThemeColors.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 12, bottom: 6),
      child: Text(
        text,
        style: TextStyle(
          color: colors.textBody,
          fontSize: 12.5,
          fontWeight: KoeStreamTheme.weightW510,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final i18n = AppLocalizations.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!config.audioOnly) ...[
          KoeSectionHeader(
            title: i18n.tr('video_settings'),
          ),
          _subLabel(context, i18n.tr('camera_lens')),
          KoeHairlineStrip<String>(
            wrap: true,
            options: [
              KoeStripOption(
                value: 'back_main',
                label: i18n.tr('lens_back_main'),
              ),
              KoeStripOption(
                value: 'back_ultrawide',
                label: i18n.tr('lens_back_ultrawide'),
              ),
              KoeStripOption(
                value: 'front',
                label: i18n.tr('lens_front'),
              ),
            ],
            selected: config.cameraLens,
            onSelected: (lens) => onChanged(
              StreamConfigHelpers.copyWith(config, cameraLens: lens),
            ),
          ),
          _subLabel(context, i18n.tr('resolution')),
          KoeHairlineStrip<int>(
            options: const [
              KoeStripOption(value: 540, label: '540p'),
              KoeStripOption(value: 720, label: '720p'),
              KoeStripOption(value: 1080, label: '1080p'),
            ],
            selected: config.height,
            onSelected: (h) {
              final w = switch (h) {
                540 => 960,
                1080 => 1920,
                _ => 1280,
              };
              onChanged(
                StreamConfigHelpers.copyWith(config, width: w, height: h),
              );
            },
          ),
          _subLabel(context, i18n.tr('fps')),
          KoeHairlineStrip<int>(
            options: const [
              KoeStripOption(value: 15, label: '15'),
              KoeStripOption(value: 24, label: '24'),
              KoeStripOption(value: 30, label: '30'),
              KoeStripOption(value: 60, label: '60'),
            ],
            selected: config.fps,
            onSelected: (fps) => onChanged(
              StreamConfigHelpers.copyWith(config, fps: fps),
            ),
          ),
          const SizedBox(height: 6),
          KoeHairlineSwitch(
            title: i18n.tr('torch_flash'),
            value: config.torchEnabled,
            onChanged: (v) => onChanged(
              StreamConfigHelpers.copyWith(config, torchEnabled: v),
            ),
          ),
          KoeHairlineSwitch(
            title: i18n.tr('mirror_horizontal'),
            value: config.mirrorHorizontal,
            onChanged: (v) => onChanged(
              StreamConfigHelpers.copyWith(config, mirrorHorizontal: v),
            ),
          ),
          const SizedBox(height: 14),
        ],
        KoeSectionHeader(
          title: i18n.tr('audio_settings'),
        ),
        const SizedBox(height: 4),
        KoeHairlineSwitch(
          title: i18n.tr('mic_enabled'),
          value: config.micEnabled,
          onChanged: (v) => onChanged(
            StreamConfigHelpers.copyWith(config, micEnabled: v),
          ),
        ),
        KoeHairlineSwitch(
          title: i18n.tr('noise_suppression'),
          value: config.noiseSuppression,
          onChanged: (v) => onChanged(
            StreamConfigHelpers.copyWith(config, noiseSuppression: v),
          ),
        ),
        KoeHairlineSwitch(
          title: i18n.tr('mode_audio_only'),
          value: config.audioOnly,
          onChanged: (v) => onChanged(
            StreamConfigHelpers.copyWith(config, audioOnly: v),
          ),
        ),
      ],
    );
  }
}

/// Protocol-aware advanced configuration panel (100% of options preserved).
/// Uses borderless hairline selectors instead of rounded pills/chips.
class ProtocolConfigPanel extends StatelessWidget {
  final FfiStreamConfig config;
  final ValueChanged<FfiStreamConfig> onChanged;
  final Set<FfiVideoCodec> supportedVideoCodecs;

  const ProtocolConfigPanel({
    super.key,
    required this.config,
    required this.onChanged,
    this.supportedVideoCodecs = const {
      FfiVideoCodec.h264,
      FfiVideoCodec.h265,
      FfiVideoCodec.av1,
    },
  });

  Widget _subLabel(BuildContext context, String text) {
    final colors = AppThemeColors.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 12, bottom: 6),
      child: Text(
        text,
        style: TextStyle(
          color: colors.textBody,
          fontSize: 12.5,
          fontWeight: KoeStreamTheme.weightW510,
        ),
      ),
    );
  }

  Widget _buildWebRtcOptions(BuildContext context) {
    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context);
    final isPqc = config.securityMode == FfiSecurityMode.zeroTrustPqc;
    return Column(
      key: const Key('webrtc_options_section'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _subLabel(context, i18n.tr('webrtc_cc_label')),
        KoeHairlineStrip<FfiWebRtcCongestionControl>(
          options: [
            KoeStripOption(
              value: FfiWebRtcCongestionControl.adaptiveGcc,
              label: i18n.tr('webrtc_cc_gcc'),
            ),
            KoeStripOption(
              value: FfiWebRtcCongestionControl.fixedLanBitrate,
              label: i18n.tr('webrtc_cc_fixed'),
            ),
          ],
          selected: config.webrtcCc,
          onSelected: (v) => onChanged(
            StreamConfigHelpers.copyWith(config, webrtcCc: v),
          ),
        ),
        _subLabel(context, i18n.tr('webrtc_jitter_label')),
        KoeHairlineStrip<FfiWebRtcJitterTarget>(
          wrap: true,
          options: [
            KoeStripOption(
              value: FfiWebRtcJitterTarget.ultraLow15Ms,
              label: i18n.tr('webrtc_jitter_low'),
            ),
            KoeStripOption(
              value: FfiWebRtcJitterTarget.balanced40Ms,
              label: i18n.tr('webrtc_jitter_balanced'),
            ),
            KoeStripOption(
              value: FfiWebRtcJitterTarget.smooth100Ms,
              label: i18n.tr('webrtc_jitter_smooth'),
            ),
          ],
          selected: config.webrtcJitter,
          onSelected: (v) => onChanged(
            StreamConfigHelpers.copyWith(config, webrtcJitter: v),
          ),
        ),
        const SizedBox(height: 4),
        KoeHairlineSwitch(
          title: i18n.tr('webrtc_nack_pli'),
          value: config.webrtcNackPli,
          onChanged: (v) => onChanged(
            StreamConfigHelpers.copyWith(config, webrtcNackPli: v),
          ),
        ),
        if (isPqc)
          KoeHairlineSwitch(
            title: i18n.tr('webrtc_sframe_pqc'),
            value: config.webrtcSframePqc,
            onChanged: (v) => onChanged(
              StreamConfigHelpers.copyWith(config, webrtcSframePqc: v),
            ),
          ),
        Text(
          i18n.tr('webrtc_ice_lan_only'),
          style: TextStyle(color: colors.textAsh, fontSize: 11),
        ),
      ],
    );
  }

  Widget _buildRtspOptions(BuildContext context) {
    final i18n = AppLocalizations.of(context);
    final isOpen = config.securityMode == FfiSecurityMode.open;
    return Column(
      key: const Key('rtsp_options_section'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _subLabel(context, i18n.tr('rtsp_transport_label')),
        KoeHairlineStrip<FfiRtspTransportMode>(
          options: [
            KoeStripOption(
              value: FfiRtspTransportMode.udpUnicast,
              label: i18n.tr('rtsp_udp_unicast'),
            ),
            KoeStripOption(
              value: FfiRtspTransportMode.tcpInterleaved,
              label: i18n.tr('rtsp_tcp_interleaved'),
            ),
          ],
          selected: config.rtspTransport,
          onSelected: (v) => onChanged(
            StreamConfigHelpers.copyWith(config, rtspTransport: v),
          ),
        ),
        _subLabel(context, i18n.tr('rtsp_version_label')),
        KoeHairlineStrip<FfiRtspVersionPolicy>(
          options: [
            KoeStripOption(
              value: FfiRtspVersionPolicy.auto,
              label: i18n.tr('rtsp_ver_auto'),
            ),
            KoeStripOption(
              value: FfiRtspVersionPolicy.rtsp2Only,
              label: i18n.tr('rtsp_ver_2_only'),
            ),
          ],
          selected: config.rtspVersionPolicy,
          onSelected: (v) => onChanged(
            StreamConfigHelpers.copyWith(config, rtspVersionPolicy: v),
          ),
        ),
        if (isOpen)
          KoeHairlineSwitch(
            title:
                '${i18n.tr('rtsp_auth_label')}: ${i18n.tr('rtsp_auth_basic')}',
            value: config.rtspOpenAuthEnabled,
            onChanged: (v) => onChanged(
              StreamConfigHelpers.copyWith(config, rtspOpenAuthEnabled: v),
            ),
          ),
      ],
    );
  }

  Widget _buildSrtOptions(BuildContext context) {
    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context);
    final isOpen = config.securityMode == FfiSecurityMode.open;
    return Column(
      key: const Key('srt_options_section'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _subLabel(context, i18n.tr('srt_latency_label')),
        KoeHairlineStrip<int>(
          options: const [
            KoeStripOption(value: 20, label: '20 ms'),
            KoeStripOption(value: 40, label: '40 ms'),
            KoeStripOption(value: 80, label: '80 ms'),
            KoeStripOption(value: 120, label: '120 ms'),
          ],
          selected: config.srtLatencyMs,
          onSelected: (ms) => onChanged(
            StreamConfigHelpers.copyWith(config, srtLatencyMs: ms),
          ),
        ),
        _subLabel(context, i18n.tr('srt_arq_label')),
        KoeHairlineStrip<int>(
          options: const [
            KoeStripOption(value: 10, label: '10%'),
            KoeStripOption(value: 20, label: '20%'),
            KoeStripOption(value: 25, label: '25%'),
          ],
          selected: config.srtArqOverheadPct,
          onSelected: (pct) => onChanged(
            StreamConfigHelpers.copyWith(config, srtArqOverheadPct: pct),
          ),
        ),
        KoeHairlineSwitch(
          title: i18n.tr('srt_tlpktdrop'),
          value: config.srtTlpktdrop,
          onChanged: (v) => onChanged(
            StreamConfigHelpers.copyWith(config, srtTlpktdrop: v),
          ),
        ),
        if (isOpen) ...[
          const SizedBox(height: 6),
          TextFormField(
            initialValue: config.srtOpenPassphrase,
            decoration: InputDecoration(
              labelText: i18n.tr('srt_passphrase_label'),
              hintText: i18n.tr('srt_passphrase_hint'),
              isDense: true,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(2),
                borderSide: BorderSide(color: colors.border),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(2),
                borderSide: BorderSide(color: colors.border),
              ),
            ),
            onChanged: (val) => onChanged(
              StreamConfigHelpers.copyWith(config, srtOpenPassphrase: val),
            ),
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          i18n.tr('protocol_label'),
          style: TextStyle(
            color: colors.textBody,
            fontSize: 12.5,
            fontWeight: KoeStreamTheme.weightW510,
          ),
        ),
        const SizedBox(height: 8),
        KoeHairlineStrip<FfiStreamingProtocol>(
          options: const [
            KoeStripOption(value: FfiStreamingProtocol.webRtc, label: 'WebRTC'),
            KoeStripOption(value: FfiStreamingProtocol.rtsp, label: 'RTSP'),
            KoeStripOption(value: FfiStreamingProtocol.srt, label: 'SRT'),
          ],
          selected: config.protocol,
          onSelected: (p) => onChanged(
            StreamConfigHelpers.copyWith(config, protocol: p),
          ),
        ),
        switch (config.protocol) {
          FfiStreamingProtocol.webRtc => _buildWebRtcOptions(context),
          FfiStreamingProtocol.rtsp => _buildRtspOptions(context),
          FfiStreamingProtocol.srt => _buildSrtOptions(context),
        },
        if (!config.audioOnly) ...[
          const SizedBox(height: 14),
          Divider(color: colors.border, height: 1),
          const SizedBox(height: 10),
          Text(
            i18n.tr('config_video_advanced'),
            style: TextStyle(
              color: colors.textMain,
              fontSize: 12.5,
              fontWeight: KoeStreamTheme.weightW590,
            ),
          ),
          _subLabel(context, i18n.tr('video_bitrate_vbr')),
          KoeHairlineStrip<int>(
            wrap: true,
            itemPadding:
                const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            options: const [
              KoeStripOption(value: 2, label: '2 Mbps'),
              KoeStripOption(value: 4, label: '4 Mbps'),
              KoeStripOption(value: 5, label: '5 Mbps'),
              KoeStripOption(value: 8, label: '8 Mbps'),
              KoeStripOption(value: 12, label: '12 Mbps'),
              KoeStripOption(value: 16, label: '16 Mbps'),
            ],
            selected: (config.videoBitrateBps / 1000000).round(),
            onSelected: (mbps) => onChanged(
              StreamConfigHelpers.copyWith(
                config,
                videoBitrateBps: mbps * 1000000,
              ),
            ),
          ),
          _subLabel(context, i18n.tr('video_codec_rtp')),
          KoeHairlineStrip<FfiVideoCodec>(
            options: [
              const KoeStripOption(value: FfiVideoCodec.h264, label: 'H.264'),
              if (supportedVideoCodecs.contains(FfiVideoCodec.h265))
                const KoeStripOption(
                    value: FfiVideoCodec.h265, label: 'H.265'),
              if (supportedVideoCodecs.contains(FfiVideoCodec.av1))
                const KoeStripOption(value: FfiVideoCodec.av1, label: 'AV1'),
            ],
            selected: supportedVideoCodecs.contains(config.videoCodec)
                ? config.videoCodec
                : FfiVideoCodec.h264,
            onSelected: (codec) => onChanged(
              StreamConfigHelpers.copyWith(config, videoCodec: codec),
            ),
          ),
        ],
        const SizedBox(height: 14),
        Divider(color: colors.border, height: 1),
        const SizedBox(height: 10),
        Text(
          i18n.tr('config_audio_advanced'),
          style: TextStyle(
            color: colors.textMain,
            fontSize: 12.5,
            fontWeight: KoeStreamTheme.weightW590,
          ),
        ),
        _subLabel(context, i18n.tr('audio_codec')),
        KoeHairlineStrip<FfiAudioCodec>(
          options: [
            KoeStripOption(
              value: FfiAudioCodec.opus,
              label: i18n.tr('audio_opus_rec'),
            ),
            KoeStripOption(
              value: FfiAudioCodec.pcm48K,
              label: i18n.tr('audio_pcm_48k'),
            ),
          ],
          selected: config.audioCodec,
          onSelected: (codec) => onChanged(
            StreamConfigHelpers.copyWith(config, audioCodec: codec),
          ),
        ),
        if (config.audioCodec == FfiAudioCodec.opus) ...[
          _subLabel(context, i18n.tr('audio_frame_duration_label')),
          KoeHairlineStrip<FfiAudioFrameDuration>(
            options: const [
              KoeStripOption(
                value: FfiAudioFrameDuration.ms10,
                label: '10 ms',
              ),
              KoeStripOption(
                value: FfiAudioFrameDuration.ms20,
                label: '20 ms',
              ),
            ],
            selected: config.audioFrameDuration,
            onSelected: (d) => onChanged(
              StreamConfigHelpers.copyWith(config, audioFrameDuration: d),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            i18n.tr('audio_frame_duration_hint'),
            style: TextStyle(color: colors.textAsh, fontSize: 11),
          ),
          KoeHairlineSwitch(
            title: i18n.tr('audio_inband_fec'),
            value: config.audioInbandFec,
            onChanged: (v) => onChanged(
              StreamConfigHelpers.copyWith(config, audioInbandFec: v),
            ),
          ),
        ],
      ],
    );
  }
}

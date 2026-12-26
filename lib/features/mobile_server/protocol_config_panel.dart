import 'package:flutter/material.dart';
import '../../core/bridge/koestream_client.dart';
import '../../core/i18n/app_localizations.dart';
import '../../core/theme/koestream_theme.dart';

/// Protocol-aware configuration panel.
/// Dynamically displays ONLY options that genuinely affect the selected protocol
/// (WebRTC / RTSP 1.0-2.0 / SRT) plus shared Video and MIT-clean Audio controls.
class ProtocolConfigPanel extends StatelessWidget {
  final FfiStreamConfig config;
  final ValueChanged<FfiStreamConfig> onChanged;

  const ProtocolConfigPanel({
    super.key,
    required this.config,
    required this.onChanged,
  });

  Widget _sectionLabel(BuildContext context, String text) {
    final colors = AppThemeColors.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 12, bottom: 6),
      child: Text(
        text,
        style: TextStyle(
          color: colors.textMain,
          fontSize: 13,
          fontWeight: KoeStreamTheme.weightW590,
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
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionLabel(context, i18n.tr('webrtc_cc_label')),
        SegmentedButton<FfiWebRtcCongestionControl>(
          segments: [
            ButtonSegment(
              value: FfiWebRtcCongestionControl.adaptiveGcc,
              label: Text(i18n.tr('webrtc_cc_gcc')),
            ),
            ButtonSegment(
              value: FfiWebRtcCongestionControl.fixedLanBitrate,
              label: Text(i18n.tr('webrtc_cc_fixed')),
            ),
          ],
          selected: {config.webrtcCc},
          onSelectionChanged: (s) => onChanged(
            StreamConfigHelpers.copyWith(config, webrtcCc: s.first),
          ),
        ),
        _sectionLabel(context, i18n.tr('webrtc_jitter_label')),
        Wrap(
          spacing: 8,
          children: [
            ChoiceChip(
              label: Text(i18n.tr('webrtc_jitter_low')),
              selected: config.webrtcJitter == FfiWebRtcJitterTarget.ultraLow15Ms,
              onSelected: (_) => onChanged(StreamConfigHelpers.copyWith(
                config,
                webrtcJitter: FfiWebRtcJitterTarget.ultraLow15Ms,
              )),
            ),
            ChoiceChip(
              label: Text(i18n.tr('webrtc_jitter_balanced')),
              selected: config.webrtcJitter == FfiWebRtcJitterTarget.balanced40Ms,
              onSelected: (_) => onChanged(StreamConfigHelpers.copyWith(
                config,
                webrtcJitter: FfiWebRtcJitterTarget.balanced40Ms,
              )),
            ),
            ChoiceChip(
              label: Text(i18n.tr('webrtc_jitter_smooth')),
              selected: config.webrtcJitter == FfiWebRtcJitterTarget.smooth100Ms,
              onSelected: (_) => onChanged(StreamConfigHelpers.copyWith(
                config,
                webrtcJitter: FfiWebRtcJitterTarget.smooth100Ms,
              )),
            ),
          ],
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          title: Text(
            i18n.tr('webrtc_nack_pli'),
            style: TextStyle(color: colors.textBody, fontSize: 13),
          ),
          value: config.webrtcNackPli,
          onChanged: (v) =>
              onChanged(StreamConfigHelpers.copyWith(config, webrtcNackPli: v)),
        ),
        if (isPqc)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: Text(
              i18n.tr('webrtc_sframe_pqc'),
              style: TextStyle(color: colors.textBody, fontSize: 13),
            ),
            value: config.webrtcSframePqc,
            onChanged: (v) => onChanged(
              StreamConfigHelpers.copyWith(config, webrtcSframePqc: v),
            ),
          ),
        Text(
          i18n.tr('webrtc_ice_lan_only'),
          style: TextStyle(color: colors.textMuted, fontSize: 11),
        ),
      ],
    );
  }

  Widget _buildRtspOptions(BuildContext context) {
    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context);
    final isOpen = config.securityMode == FfiSecurityMode.open;
    return Column(
      key: const Key('rtsp_options_section'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionLabel(context, i18n.tr('rtsp_transport_label')),
        SegmentedButton<FfiRtspTransportMode>(
          segments: [
            ButtonSegment(
              value: FfiRtspTransportMode.udpUnicast,
              label: Text(i18n.tr('rtsp_udp_unicast')),
            ),
            ButtonSegment(
              value: FfiRtspTransportMode.tcpInterleaved,
              label: Text(i18n.tr('rtsp_tcp_interleaved')),
            ),
          ],
          selected: {config.rtspTransport},
          onSelectionChanged: (s) => onChanged(
            StreamConfigHelpers.copyWith(config, rtspTransport: s.first),
          ),
        ),
        _sectionLabel(context, i18n.tr('rtsp_version_label')),
        Wrap(
          spacing: 8,
          children: [
            ChoiceChip(
              label: Text(i18n.tr('rtsp_ver_auto')),
              selected: config.rtspVersionPolicy == FfiRtspVersionPolicy.auto,
              onSelected: (_) => onChanged(StreamConfigHelpers.copyWith(
                config,
                rtspVersionPolicy: FfiRtspVersionPolicy.auto,
              )),
            ),
            ChoiceChip(
              label: Text(i18n.tr('rtsp_ver_2_only')),
              selected:
                  config.rtspVersionPolicy == FfiRtspVersionPolicy.rtsp2Only,
              onSelected: (_) => onChanged(StreamConfigHelpers.copyWith(
                config,
                rtspVersionPolicy: FfiRtspVersionPolicy.rtsp2Only,
              )),
            ),
          ],
        ),
        if (isOpen) ...[
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: Text(
              '${i18n.tr('rtsp_auth_label')}: ${i18n.tr('rtsp_auth_basic')}',
              style: TextStyle(color: colors.textBody, fontSize: 13),
            ),
            value: config.rtspOpenAuthEnabled,
            onChanged: (v) => onChanged(
              StreamConfigHelpers.copyWith(config, rtspOpenAuthEnabled: v),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildSrtOptions(BuildContext context) {
    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context);
    final isOpen = config.securityMode == FfiSecurityMode.open;
    return Column(
      key: const Key('srt_options_section'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionLabel(context, i18n.tr('srt_latency_label')),
        Wrap(
          spacing: 8,
          children: [20, 40, 80, 120]
              .map(
                (ms) => ChoiceChip(
                  label: Text('$ms ms'),
                  selected: config.srtLatencyMs == ms,
                  onSelected: (_) => onChanged(
                    StreamConfigHelpers.copyWith(config, srtLatencyMs: ms),
                  ),
                ),
              )
              .toList(),
        ),
        _sectionLabel(context, i18n.tr('srt_arq_label')),
        Wrap(
          spacing: 8,
          children: [10, 20, 25]
              .map(
                (pct) => ChoiceChip(
                  label: Text('$pct%'),
                  selected: config.srtArqOverheadPct == pct,
                  onSelected: (_) => onChanged(
                    StreamConfigHelpers.copyWith(config, srtArqOverheadPct: pct),
                  ),
                ),
              )
              .toList(),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          title: Text(
            i18n.tr('srt_tlpktdrop'),
            style: TextStyle(color: colors.textBody, fontSize: 13),
          ),
          value: config.srtTlpktdrop,
          onChanged: (v) =>
              onChanged(StreamConfigHelpers.copyWith(config, srtTlpktdrop: v)),
        ),
        if (isOpen) ...[
          const SizedBox(height: 6),
          TextFormField(
            initialValue: config.srtOpenPassphrase,
            decoration: InputDecoration(
              labelText: i18n.tr('srt_passphrase_label'),
              hintText: i18n.tr('srt_passphrase_hint'),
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

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              i18n.tr('protocol_label'),
              style: TextStyle(
                color: colors.textMain,
                fontSize: 14,
                fontWeight: KoeStreamTheme.weightW590,
              ),
            ),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: SegmentedButton<FfiStreamingProtocol>(
                segments: const [
                  ButtonSegment(
                    value: FfiStreamingProtocol.webRtc,
                    label: Text('WebRTC'),
                  ),
                  ButtonSegment(
                    value: FfiStreamingProtocol.rtsp,
                    label: Text('RTSP'),
                  ),
                  ButtonSegment(
                    value: FfiStreamingProtocol.srt,
                    label: Text('SRT'),
                  ),
                ],
                selected: {config.protocol},
                onSelectionChanged: (sel) => onChanged(
                  StreamConfigHelpers.copyWith(config, protocol: sel.first),
                ),
              ),
            ),
            switch (config.protocol) {
              FfiStreamingProtocol.webRtc => _buildWebRtcOptions(context),
              FfiStreamingProtocol.rtsp => _buildRtspOptions(context),
              FfiStreamingProtocol.srt => _buildSrtOptions(context),
            },
            Divider(color: colors.border, height: 24),
            Text(
              i18n.tr('audio_codec'),
              style: TextStyle(
                color: colors.textMain,
                fontSize: 13,
                fontWeight: KoeStreamTheme.weightW590,
              ),
            ),
            const SizedBox(height: 8),
            SegmentedButton<FfiAudioCodec>(
              segments: [
                ButtonSegment(
                  value: FfiAudioCodec.opus,
                  label: Text(i18n.tr('audio_opus_rec')),
                ),
                ButtonSegment(
                  value: FfiAudioCodec.pcm48K,
                  label: Text(i18n.tr('audio_pcm_48k')),
                ),
              ],
              selected: {config.audioCodec},
              onSelectionChanged: (sel) => onChanged(
                StreamConfigHelpers.copyWith(config, audioCodec: sel.first),
              ),
            ),
            if (config.audioCodec == FfiAudioCodec.opus) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                children: [
                  ChoiceChip(
                    label: const Text('10 ms'),
                    selected:
                        config.audioFrameDuration == FfiAudioFrameDuration.ms10,
                    onSelected: (_) => onChanged(StreamConfigHelpers.copyWith(
                      config,
                      audioFrameDuration: FfiAudioFrameDuration.ms10,
                    )),
                  ),
                  ChoiceChip(
                    label: const Text('20 ms'),
                    selected:
                        config.audioFrameDuration == FfiAudioFrameDuration.ms20,
                    onSelected: (_) => onChanged(StreamConfigHelpers.copyWith(
                      config,
                      audioFrameDuration: FfiAudioFrameDuration.ms20,
                    )),
                  ),
                ],
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: Text(
                  i18n.tr('audio_inband_fec'),
                  style: TextStyle(color: colors.textBody, fontSize: 13),
                ),
                value: config.audioInbandFec,
                onChanged: (v) => onChanged(
                  StreamConfigHelpers.copyWith(config, audioInbandFec: v),
                ),
              ),
            ],
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: Text(
                i18n.tr('mode_audio_only'),
                style: TextStyle(color: colors.textBody, fontSize: 13),
              ),
              value: config.audioOnly,
              onChanged: (v) =>
                  onChanged(StreamConfigHelpers.copyWith(config, audioOnly: v)),
            ),
          ],
        ),
      ),
    );
  }
}

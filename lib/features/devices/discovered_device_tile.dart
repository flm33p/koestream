import 'package:flutter/material.dart';
import '../../core/bridge/koestream_client.dart';
import '../../core/i18n/app_localizations.dart';
import '../../core/theme/koestream_theme.dart';

/// Tile representing a discovered LAN/USB KoeStream device.
class DiscoveredDeviceTile extends StatelessWidget {
  final FfiDiscoveredDevice device;
  final bool isConnected;
  final VoidCallback onConnect;
  final VoidCallback onDisconnect;

  const DiscoveredDeviceTile({
    super.key,
    required this.device,
    required this.isConnected,
    required this.onConnect,
    required this.onDisconnect,
  });

  Widget _badge(BuildContext context, String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(2),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontFamily: KoeStreamTheme.monoFontFamily,
          fontSize: 10,
          color: color,
          fontWeight: KoeStreamTheme.weightW510,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context);
    final isPqc = device.securityMode == FfiSecurityMode.zeroTrustPqc;
    final protoLabel = switch (device.protocol) {
      FfiStreamingProtocol.webRtc => 'WebRTC',
      FfiStreamingProtocol.rtsp => 'RTSP',
      FfiStreamingProtocol.srt => 'SRT',
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      decoration: BoxDecoration(
        color: isConnected
            ? colors.pulseGreen.withValues(alpha: 0.05)
            : Colors.transparent,
        border: Border(
          left: BorderSide(
            color: isConnected ? colors.pulseGreen : Colors.transparent,
            width: 2,
          ),
          bottom: BorderSide(
            color: isConnected ? colors.pulseGreen.withValues(alpha: 0.4) : colors.border,
          ),
        ),
      ),
      child: Row(
        children: [
          Icon(
            Icons.smartphone_rounded,
            size: 22,
            color: isConnected ? colors.pulseGreen : colors.textBody,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  device.displayName,
                  style: TextStyle(
                    color: colors.textMain,
                    fontSize: 14,
                    fontWeight: KoeStreamTheme.weightW510,
                  ),
                ),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      '${device.ip}:${device.controlPort}',
                      style: TextStyle(
                        fontFamily: KoeStreamTheme.monoFontFamily,
                        color: colors.textMuted,
                        fontSize: 11,
                      ),
                    ),
                    _badge(context, protoLabel, colors.signalTeal),
                    _badge(
                      context,
                      isPqc ? 'PQC' : 'OPEN',
                      isPqc ? colors.pulseGreen : LinearPalette.irisViolet,
                    ),
                    _badge(
                      context,
                      '${device.pingMs} ms • ${device.source.toUpperCase()}',
                      colors.textMuted,
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          if (isConnected)
            OutlinedButton(
              onPressed: onDisconnect,
              child: Text(i18n.tr('desktop_disconnect_btn')),
            )
          else
            FilledButton(
              onPressed: onConnect,
              child: Text(i18n.tr('desktop_connect_btn')),
            ),
        ],
      ),
    );
  }
}

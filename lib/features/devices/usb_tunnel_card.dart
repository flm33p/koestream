import 'package:flutter/material.dart';
import '../../core/bridge/koestream_client.dart';
import '../../core/i18n/app_localizations.dart';
import '../../core/theme/koestream_theme.dart';

/// Card for physical USB cable ADB tunnel connections (0 ms RTSP TCP interleaved).
class UsbTunnelCard extends StatelessWidget {
  final List<FfiAdbDevice> usbDevices;
  final bool requirePqcOverUsb;
  final ValueChanged<bool> onRequirePqcChanged;
  final VoidCallback onRefresh;
  final ValueChanged<FfiAdbDevice?> onConnect;

  const UsbTunnelCard({
    super.key,
    required this.usbDevices,
    required this.requirePqcOverUsb,
    required this.onRequirePqcChanged,
    required this.onRefresh,
    required this.onConnect,
  });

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
            Row(
              children: [
                Icon(Icons.usb_rounded, size: 18, color: colors.signalTeal),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        i18n.tr('usb_tunnel_header'),
                        style: TextStyle(
                          color: colors.textMain,
                          fontSize: 14,
                          fontWeight: KoeStreamTheme.weightW590,
                        ),
                      ),
                      Text(
                        i18n.tr('usb_tunnel_sub'),
                        style: TextStyle(
                          fontFamily: KoeStreamTheme.monoFontFamily,
                          color: colors.textMuted,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ),
                ),
                OutlinedButton.icon(
                  onPressed: onRefresh,
                  icon: const Icon(Icons.refresh_rounded, size: 16),
                  label: Text(i18n.tr('usb_check_btn')),
                ),
              ],
            ),
            const SizedBox(height: 12),
            SwitchListTile(
              key: const Key('usb_require_pqc_switch'),
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: Text(
                i18n.tr('usb_require_pqc_toggle'),
                style: TextStyle(color: colors.textBody, fontSize: 13),
              ),
              subtitle: Text(
                i18n.tr('usb_require_pqc_desc'),
                style: TextStyle(color: colors.textMuted, fontSize: 11),
              ),
              value: requirePqcOverUsb,
              onChanged: onRequirePqcChanged,
            ),
            if (usbDevices.isEmpty) ...[
              const SizedBox(height: 6),
              Text(
                i18n.tr('usb_no_devices_desc'),
                style: TextStyle(color: colors.textMuted, fontSize: 12),
              ),
            ] else ...[
              const SizedBox(height: 8),
              ...usbDevices.map(
                (dev) => Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: colors.surfaceElevated,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: colors.border),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          dev.isAuthorized
                              ? Icons.smartphone_rounded
                              : Icons.warning_amber_rounded,
                          size: 18,
                          color: dev.isAuthorized
                              ? colors.pulseGreen
                              : colors.coralRed,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                dev.friendlyName,
                                style: TextStyle(
                                  color: colors.textMain,
                                  fontSize: 13,
                                  fontWeight: KoeStreamTheme.weightW510,
                                ),
                              ),
                              Text(
                                '${dev.serial} • ${dev.state}',
                                style: TextStyle(
                                  fontFamily: KoeStreamTheme.monoFontFamily,
                                  color: colors.textMuted,
                                  fontSize: 11,
                                ),
                              ),
                            ],
                          ),
                        ),
                        FilledButton(
                          onPressed: dev.isAuthorized
                              ? () => onConnect(dev)
                              : null,
                          child: Text(i18n.tr('desktop_connect_btn')),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

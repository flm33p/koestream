import 'package:flutter/material.dart';
import '../../core/bridge/koestream_client.dart';
import '../../core/i18n/app_localizations.dart';
import '../../core/theme/koe_hairline_controls.dart';
import '../../core/theme/koestream_theme.dart';

/// Card for physical USB cable ADB tunnel connections (0 ms RTSP TCP interleaved),
/// with guided setup buttons when `adb` is not installed.
class UsbTunnelCard extends StatelessWidget {
  final List<FfiAdbDevice> usbDevices;
  final bool adbMissing;
  final VoidCallback onRefresh;
  final ValueChanged<FfiAdbDevice?> onConnect;
  final VoidCallback? onOpenAdbDownload;
  final VoidCallback? onInstallAdbWinget;

  const UsbTunnelCard({
    super.key,
    required this.usbDevices,
    this.adbMissing = false,
    required this.onRefresh,
    required this.onConnect,
    this.onOpenAdbDownload,
    this.onInstallAdbWinget,
  });

  Future<void> _confirmWingetInstall(BuildContext context) async {
    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context);
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(i18n.tr('usb_adb_winget_confirm_title')),
        content: Text(
          i18n.tr('usb_adb_winget_confirm_body'),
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
              onInstallAdbWinget?.call();
            },
            child: Text(i18n.tr('vmic_winget_confirm_action')),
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
        KoeSectionHeader(
          title: i18n.tr('usb_tunnel_header'),
          trailing: Text(
            i18n.tr('usb_tunnel_sub'),
            style: KoeStreamTheme.mono(
              context: context,
              color: colors.textAsh,
              fontSize: 10.5,
            ),
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Icon(
              Icons.usb_rounded,
              size: 17,
              color: adbMissing ? colors.coralRed : colors.signalTeal,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                adbMissing
                    ? i18n.tr('usb_adb_missing_title')
                    : (usbDevices.isEmpty
                        ? i18n.tr('usb_no_devices_desc')
                        : '${usbDevices.length} USB'),
                style: TextStyle(
                  color: adbMissing ? colors.textMain : colors.textMuted,
                  fontSize: 12.5,
                  fontWeight: adbMissing ? KoeStreamTheme.weightW510 : null,
                ),
              ),
            ),
            OutlinedButton.icon(
              onPressed: onRefresh,
              icon: const Icon(Icons.refresh_rounded, size: 15),
              label: Text(i18n.tr('usb_check_btn')),
            ),
          ],
        ),
        if (adbMissing) ...[
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: colors.surface,
              border: Border(
                left: BorderSide(color: colors.coralRed, width: 2),
                top: BorderSide(color: colors.border),
                right: BorderSide(color: colors.border),
                bottom: BorderSide(color: colors.border),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  i18n.tr('usb_adb_missing_desc'),
                  style: TextStyle(color: colors.textMuted, fontSize: 12),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (onInstallAdbWinget != null)
                      OutlinedButton.icon(
                        key: const Key('install_adb_winget_btn'),
                        onPressed: () => _confirmWingetInstall(context),
                        icon: const Icon(Icons.terminal_rounded, size: 14),
                        label: Text(i18n.tr('usb_install_adb_winget_btn')),
                      ),
                    if (onOpenAdbDownload != null)
                      OutlinedButton.icon(
                        key: const Key('download_adb_btn'),
                        onPressed: onOpenAdbDownload,
                        icon: const Icon(Icons.open_in_new_rounded, size: 14),
                        label: Text(i18n.tr('usb_download_adb_btn')),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
        if (usbDevices.isNotEmpty) ...[
          const SizedBox(height: 10),
          ...usbDevices.map(
            (dev) => Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: colors.surface,
                  border: Border(
                    left: BorderSide(
                      color: dev.isAuthorized
                          ? colors.pulseGreen
                          : colors.coralRed,
                      width: 2,
                    ),
                    top: BorderSide(color: colors.border),
                    right: BorderSide(color: colors.border),
                    bottom: BorderSide(color: colors.border),
                  ),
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
                      onPressed: dev.isAuthorized ? () => onConnect(dev) : null,
                      child: Text(i18n.tr('desktop_connect_btn')),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../../core/bridge/desktop_controller.dart';
import '../../core/bridge/koestream_client.dart';
import '../../core/i18n/app_localizations.dart';
import '../../core/theme/koe_hairline_controls.dart';
import '../../core/theme/koestream_theme.dart';
import '../../core/updater/update_banner.dart';
import '../settings/virtual_mic_guide_dialog.dart';
import 'discovered_device_tile.dart';
import 'manual_connect_dialog.dart';
import 'qr_pairing_modal.dart';
import 'usb_tunnel_card.dart';

/// Desktop Devices tab: LAN discovery, USB ADB tunnel card, QR pairing,
/// manual connect, and active session summary.
class DevicesScreen extends StatelessWidget {
  final DesktopController controller;

  const DevicesScreen({super.key, required this.controller});

  Future<bool?> _openQrModal(BuildContext context, {String? infoBanner}) async {
    final i18n = AppLocalizations.of(context);
    final data = await controller.generateQrPairing();
    if (!context.mounted || data == null) return false;
    final paired = await QrPairingModal.show(
      context,
      qrUri: data.qrUri,
      otpToken: data.otpToken,
      localIps: data.localIps,
      infoBanner: infoBanner,
      pollTrustedPeers: controller.backend.listTrustedPeers,
    );
    await controller.refreshTrustedPeers();
    if (paired == true && context.mounted) {
      controller.clearLastError();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(i18n.tr('pairing_success_notice'))),
      );
    }
    return paired;
  }

  Future<void> _connectOrAutoPair(
    BuildContext context, {
    required String ip,
    required int controlPort,
    String? deviceId,
    String? otpToken,
  }) async {
    final i18n = AppLocalizations.of(context);
    final ok = await controller.connectToDevice(
      ip: ip,
      controlPort: controlPort,
      deviceId: deviceId,
      otpToken: otpToken,
    );
    if (!ok && controller.lastConnectRequiredPairing && context.mounted) {
      final paired = await _openQrModal(
        context,
        infoBanner: i18n.tr('pairing_required_prompt'),
      );
      if (paired == true && context.mounted) {
        await controller.connectToDevice(
          ip: ip,
          controlPort: controlPort,
          deviceId: deviceId,
        );
      }
    }
  }

  Future<void> _connectUsbOrAutoPair(
    BuildContext context,
    FfiAdbDevice? device,
  ) async {
    final i18n = AppLocalizations.of(context);
    final ok = await controller.connectUsb(device);
    if (!ok && controller.lastConnectRequiredPairing && context.mounted) {
      final paired = await _openQrModal(
        context,
        infoBanner: i18n.tr('pairing_required_prompt'),
      );
      if (paired == true && context.mounted) {
        await controller.connectUsb(device);
      }
    }
  }

  Future<void> _openManualConnect(BuildContext context) async {
    final req = await ManualConnectDialog.show(context);
    if (req == null || !context.mounted) return;
    await _connectOrAutoPair(
      context,
      ip: req.ip,
      controlPort: req.port,
      otpToken: req.otpToken,
    );
  }

  @override
  Widget build(BuildContext context) {
    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context);

    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final t = controller.telemetry;
        return SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              UpdateBanner(controller: controller.updateController),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    i18n.tr('desktop_network_devices'),
                    style: TextStyle(
                      color: colors.textMain,
                      fontSize: 20,
                      fontWeight: KoeStreamTheme.weightW590,
                      letterSpacing: -0.24,
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    onPressed: controller.isScanning
                        ? null
                        : controller.scanNetwork,
                    icon: const Icon(Icons.radar_rounded, size: 16),
                    label: Text(i18n.tr('desktop_refresh_scan')),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => _openManualConnect(context),
                    icon: const Icon(Icons.link_rounded, size: 16),
                    label: Text(i18n.tr('desktop_manual_connect')),
                  ),
                  FilledButton.icon(
                    onPressed: () => _openQrModal(context),
                    icon: const Icon(Icons.qr_code_2_rounded, size: 16),
                    label: Text(i18n.tr('desktop_generate_qr')),
                  ),
                ],
              ),
              if (controller.lastError != null) ...[
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: colors.coralRed.withValues(alpha: 0.10),
                    border: Border(
                      left: BorderSide(color: colors.coralRed, width: 2),
                    ),
                  ),
                  child: Text(
                    controller.lastError == 'usb_server_not_running'
                        ? i18n.tr('usb_server_not_running_hint')
                        : controller.lastError!,
                    style: TextStyle(color: colors.coralRed, fontSize: 12),
                  ),
                ),
              ],
              if (controller.isConnected) ...[
                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 14,
                  ),
                  decoration: BoxDecoration(
                    color: colors.pulseGreen.withValues(alpha: 0.05),
                    border: Border(
                      left: BorderSide(color: colors.pulseGreen, width: 2),
                      top: BorderSide(color: colors.border),
                      right: BorderSide(color: colors.border),
                      bottom: BorderSide(color: colors.border),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.sensors_rounded,
                        color: colors.pulseGreen,
                        size: 18,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${i18n.tr('connection_live')} · ${controller.connectedEndpoint ?? ""}',
                              style: TextStyle(
                                color: colors.pulseGreen,
                                fontSize: 12.5,
                                fontWeight: KoeStreamTheme.weightW590,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              '${t.activeUri} · ${t.cipherSuite} · ${t.rttMs.toStringAsFixed(1)} ms RTT · ${t.bitrateKbps.toStringAsFixed(0)} kbps',
                              style: KoeStreamTheme.mono(
                                context: context,
                                color: colors.textMuted,
                                fontSize: 11,
                              ),
                            ),
                          ],
                        ),
                      ),
                      OutlinedButton.icon(
                        key: const Key('devices_quick_send_files_btn'),
                        onPressed: () => controller.selectTab(3),
                        icon: const Icon(Icons.swap_horiz_rounded, size: 16),
                        label: Text(i18n.tr('quick_send_files_btn')),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton(
                        onPressed: controller.disconnect,
                        child: Text(i18n.tr('desktop_disconnect_btn')),
                      ),
                    ],
                  ),
                ),
              ],
              if (controller.isConnected &&
                  controller.peerVersionStatus != null &&
                  controller.peerVersionStatus!.hasMismatch &&
                  !controller.peerVersionBannerDismissed) ...[
                const SizedBox(height: 12),
                Container(
                  key: const Key('peer_version_mismatch_banner'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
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
                    children: [
                      Icon(
                        Icons.system_update_outlined,
                        size: 16,
                        color: colors.signalTeal,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          controller.peerVersionStatus!.peerIsOlder
                              ? (controller.peerVersionStatus!.remoteVersion !=
                                      null
                                  ? i18n.tr(
                                      'peer_version_older_notice',
                                      params: {
                                        'ver': controller
                                            .peerVersionStatus!.remoteVersion!,
                                      },
                                    )
                                  : i18n.tr('peer_version_older_unknown'))
                              : i18n.tr(
                                  'peer_version_newer_notice',
                                  params: {
                                    'ver': controller
                                            .peerVersionStatus!.remoteVersion ??
                                        '',
                                  },
                                ),
                          style: TextStyle(
                            color: colors.textBody,
                            fontSize: 12,
                          ),
                        ),
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        icon: Icon(
                          Icons.close_rounded,
                          size: 16,
                          color: colors.textAsh,
                        ),
                        onPressed: controller.dismissPeerVersionBanner,
                      ),
                    ],
                  ),
                ),
              ],
              if (!kIsWeb &&
                  Platform.isWindows &&
                  !controller.driverStatus.virtualAudioAvailable &&
                  !controller.dismissedVirtualMicGuide) ...[
                const SizedBox(height: 16),
                Container(
                  key: const Key('devices_vmic_banner'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 12,
                  ),
                  decoration: BoxDecoration(
                    color: colors.surface,
                    border: Border(
                      left: BorderSide(color: colors.primaryAccent, width: 2),
                      top: BorderSide(color: colors.border),
                      right: BorderSide(color: colors.border),
                      bottom: BorderSide(color: colors.border),
                    ),
                  ),
                  child: Wrap(
                    spacing: 12,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Icon(
                        Icons.mic_none_rounded,
                        size: 18,
                        color: colors.primaryAccent,
                      ),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 520),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              i18n.tr('vmic_banner_title'),
                              style: TextStyle(
                                color: colors.textMain,
                                fontSize: 12.5,
                                fontWeight: KoeStreamTheme.weightW590,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              i18n.tr('vmic_banner_desc'),
                              style: TextStyle(
                                color: colors.textMuted,
                                fontSize: 11.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                      OutlinedButton.icon(
                        key: const Key('devices_vmic_guide_btn'),
                        onPressed: () =>
                            VirtualMicGuideDialog.show(context, controller),
                        icon: const Icon(Icons.menu_book_outlined, size: 15),
                        label: Text(i18n.tr('vmic_banner_guide_btn')),
                      ),
                      TextButton(
                        onPressed: () =>
                            controller.setDismissedVirtualMicGuide(true),
                        child: Text(
                          i18n.tr('vmic_banner_hide_btn'),
                          style: TextStyle(color: colors.textMuted),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 24),
              UsbTunnelCard(
                usbDevices: controller.usbDevices,
                adbMissing: controller.adbMissing,
                onRefresh: controller.refreshUsbDevices,
                onConnect: (device) => _connectUsbOrAutoPair(context, device),
                onOpenAdbDownload: controller.openAdbDownloadPage,
                onInstallAdbWinget: controller.launchAdbWingetInstall,
              ),
              const SizedBox(height: 24),
              KoeSectionHeader(title: i18n.tr('devices_lan_section')),
              const SizedBox(height: 8),
              if (controller.devices.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 28),
                  child: Center(
                    child: Text(
                      i18n.tr(
                        'no_active_servers_hint',
                        params: {
                          'port': '8765',
                          'startLabel': i18n.tr('server_start'),
                        },
                      ),
                      textAlign: TextAlign.center,
                      style: TextStyle(color: colors.textMuted, fontSize: 13),
                    ),
                  ),
                )
              else
                Column(
                  children: controller.devices
                      .map(
                        (d) => Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: DiscoveredDeviceTile(
                            device: d,
                            isConnected: controller.connectedEndpoint ==
                                '${d.ip}:${d.controlPort}',
                            onConnect: () => _connectOrAutoPair(
                              context,
                              ip: d.ip,
                              controlPort: d.controlPort,
                              deviceId: d.deviceId,
                            ),
                            onDisconnect: controller.disconnect,
                          ),
                        ),
                      )
                      .toList(),
                ),
            ],
          ),
        );
      },
    );
  }
}

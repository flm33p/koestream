import 'package:flutter/material.dart';
import '../../core/bridge/desktop_controller.dart';
import '../../core/i18n/app_localizations.dart';
import '../../core/theme/koestream_theme.dart';
import 'discovered_device_tile.dart';
import 'manual_connect_dialog.dart';
import 'qr_pairing_modal.dart';
import 'usb_tunnel_card.dart';

/// Desktop Devices tab: LAN discovery, USB ADB tunnel card, QR pairing,
/// manual connect, and active session summary.
class DevicesScreen extends StatelessWidget {
  final DesktopController controller;

  const DevicesScreen({super.key, required this.controller});

  Future<void> _openQrModal(BuildContext context) async {
    final data = await controller.generateQrPairing();
    if (!context.mounted || data == null) return;
    await QrPairingModal.show(
      context,
      qrUri: data.qrUri,
      otpToken: data.otpToken,
      localIps: data.localIps,
    );
  }

  Future<void> _openManualConnect(BuildContext context) async {
    final req = await ManualConnectDialog.show(context);
    if (req == null) return;
    await controller.connectToDevice(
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
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: colors.coralRed.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                      color: colors.coralRed.withValues(alpha: 0.4),
                    ),
                  ),
                  child: Text(
                    controller.lastError!,
                    style: TextStyle(color: colors.coralRed, fontSize: 12),
                  ),
                ),
              ],
              if (controller.isConnected) ...[
                const SizedBox(height: 16),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Row(
                      children: [
                        Icon(
                          Icons.sensors_rounded,
                          color: colors.pulseGreen,
                          size: 20,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '${i18n.tr('connection_live')} • ${controller.connectedEndpoint ?? ""}',
                                style: TextStyle(
                                  color: colors.pulseGreen,
                                  fontSize: 13,
                                  fontWeight: KoeStreamTheme.weightW590,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                '${t.activeUri} • ${t.cipherSuite} • ${t.rttMs.toStringAsFixed(1)} ms RTT • ${t.bitrateKbps.toStringAsFixed(0)} kbps',
                                style: TextStyle(
                                  fontFamily: KoeStreamTheme.monoFontFamily,
                                  color: colors.textMuted,
                                  fontSize: 11,
                                ),
                              ),
                            ],
                          ),
                        ),
                        OutlinedButton(
                          onPressed: controller.disconnect,
                          child: Text(i18n.tr('desktop_disconnect_btn')),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 16),
              UsbTunnelCard(
                usbDevices: controller.usbDevices,
                requirePqcOverUsb: controller.requirePqcOverUsb,
                onRequirePqcChanged: controller.setRequirePqcOverUsb,
                onRefresh: controller.refreshUsbDevices,
                onConnect: controller.connectUsb,
              ),
              const SizedBox(height: 16),
              if (controller.devices.isEmpty)
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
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
                            onConnect: () => controller.connectToDevice(
                              ip: d.ip,
                              controlPort: d.controlPort,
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

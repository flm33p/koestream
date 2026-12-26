import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../core/bridge/koestream_client.dart';
import '../../core/bridge/mobile_controller.dart';
import '../../core/i18n/app_localizations.dart';
import '../../core/theme/koestream_theme.dart';
import '../file_share/transfer_progress_banner.dart';
import 'native_qr_scanner_page.dart';
import 'oled_curtain_overlay.dart';
import 'protocol_config_panel.dart';
import 'security_pqc_panel.dart';
import 'trusted_peers_sheet.dart';

/// Modular Android Mobile Server Screen adhering to Linear Design System
/// ("Midnight Precision Instrument").
class MobileServerScreen extends StatefulWidget {
  final AppPreferencesController prefsController;
  final MobileController controller;

  const MobileServerScreen({
    super.key,
    required this.prefsController,
    required this.controller,
  });

  @override
  State<MobileServerScreen> createState() => _MobileServerScreenState();
}

class _MobileServerScreenState extends State<MobileServerScreen> {
  @override
  void initState() {
    super.initState();
    widget.controller.initialize();
  }

  void _openQrScanner() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => NativeQrScannerPage(
          onQrDetected: widget.controller.pairWithQrUri,
          onManualPin: widget.controller.authorizePin,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context);

    return ListenableBuilder(
      listenable: Listenable.merge([widget.prefsController, widget.controller]),
      builder: (context, _) {
        final ctrl = widget.controller;
        final isRunning = ctrl.serverRunning;

        return Stack(
          children: [
            Scaffold(
              backgroundColor: colors.canvas,
              appBar: AppBar(
                title: Row(
                  children: [
                    Icon(
                      Icons.graphic_eq_rounded,
                      size: 18,
                      color: colors.primaryAccent,
                    ),
                    const SizedBox(width: 8),
                    Text(i18n.tr('app_name')),
                  ],
                ),
                actions: [
                  IconButton(
                    icon: Icon(
                      widget.prefsController.themeMode == ThemeMode.dark
                          ? Icons.light_mode_outlined
                          : Icons.dark_mode_outlined,
                      size: 20,
                    ),
                    onPressed: widget.prefsController.toggleThemeMode,
                  ),
                ],
              ),
              body: SafeArea(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // Primary Start / Stop CTA (sole Acid-Lime action per view)
                      FilledButton.icon(
                        key: const Key('mobile_server_toggle_btn'),
                        onPressed: ctrl.toggleServer,
                        style: FilledButton.styleFrom(
                          backgroundColor: isRunning
                              ? colors.coralRed
                              : colors.primaryAccent,
                          foregroundColor:
                              isRunning ? Colors.white : colors.onPrimaryAccent,
                          padding: const EdgeInsets.symmetric(vertical: 14),
                        ),
                        icon: Icon(
                          isRunning
                              ? Icons.stop_rounded
                              : Icons.play_arrow_rounded,
                        ),
                        label: Text(
                          isRunning
                              ? i18n.tr('server_stop')
                              : i18n.tr('server_start'),
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: KoeStreamTheme.weightW590,
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      // Live Wire URI Card
                      Card(
                        child: Padding(
                          padding: const EdgeInsets.all(14),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Icon(
                                    isRunning
                                        ? Icons.sensors_rounded
                                        : Icons.link_rounded,
                                    size: 16,
                                    color: isRunning
                                        ? colors.pulseGreen
                                        : colors.textMuted,
                                  ),
                                  const SizedBox(width: 6),
                                  Text(
                                    i18n.tr('active_uri_label'),
                                    style: TextStyle(
                                      color: colors.textMuted,
                                      fontSize: 11,
                                    ),
                                  ),
                                  const Spacer(),
                                  TextButton.icon(
                                    onPressed: () {
                                      Clipboard.setData(
                                        ClipboardData(text: ctrl.activeUri),
                                      );
                                      ScaffoldMessenger.of(context).showSnackBar(
                                        SnackBar(
                                          content: Text(
                                            i18n.tr('uri_copied_notice'),
                                          ),
                                        ),
                                      );
                                    },
                                    icon: const Icon(Icons.copy_rounded, size: 14),
                                    label: Text(
                                      i18n.tr('copy_uri_btn'),
                                      style: const TextStyle(fontSize: 11),
                                    ),
                                  ),
                                ],
                              ),
                              SelectableText(
                                ctrl.activeUri,
                                key: const Key('mobile_active_uri_text'),
                                style: TextStyle(
                                  fontFamily: KoeStreamTheme.monoFontFamily,
                                  fontSize: 13,
                                  color: colors.textMain,
                                  fontWeight: KoeStreamTheme.weightW510,
                                ),
                              ),
                              if (ctrl.cipherSuite.isNotEmpty) ...[
                                const SizedBox(height: 4),
                                Text(
                                  ctrl.cipherSuite,
                                  style: TextStyle(
                                    fontFamily: KoeStreamTheme.monoFontFamily,
                                    fontSize: 10,
                                    color: colors.pulseGreen,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                      if (ctrl.activeTransfer != null) ...[
                        const SizedBox(height: 12),
                        TransferProgressBanner(
                          progress: ctrl.activeTransfer!,
                          onCancel: ctrl.cancelTransfer,
                        ),
                      ],
                      const SizedBox(height: 12),
                      // Quick Scenario Presets
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          (StreamPreset.videoCall, i18n.tr('preset_call')),
                          (StreamPreset.obsBroadcast, i18n.tr('preset_obs')),
                          (StreamPreset.batterySaver, i18n.tr('preset_eco')),
                          (StreamPreset.audioOnly, i18n.tr('preset_audio_only')),
                        ]
                            .map(
                              (entry) => ChoiceChip(
                                label: Text(entry.$2, style: const TextStyle(fontSize: 12)),
                                selected: ctrl.activePreset == entry.$1,
                                onSelected: (_) => ctrl.applyPreset(entry.$1),
                              ),
                            )
                            .toList(),
                      ),
                      const SizedBox(height: 12),
                      // Action Bar
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          OutlinedButton.icon(
                            onPressed: _openQrScanner,
                            icon: const Icon(Icons.qr_code_scanner, size: 16),
                            label: Text(i18n.tr('pair_new_pc_btn')),
                          ),
                          OutlinedButton.icon(
                            onPressed: () => TrustedPeersSheet.show(
                              context,
                              peers: ctrl.trustedPeers,
                              onRevoke: ctrl.revokePeer,
                            ),
                            icon: const Icon(Icons.devices_rounded, size: 16),
                            label: Text(i18n.tr('paired_devices_btn')),
                          ),
                          OutlinedButton.icon(
                            key: const Key('oled_curtain_btn'),
                            onPressed: () => ctrl.setOledCurtain(true),
                            icon: const Icon(Icons.bedtime_outlined, size: 16),
                            label: Text(i18n.tr('oled_curtain_btn')),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      SecurityPqcPanel(
                        config: ctrl.config,
                        fingerprint: ctrl.identity?.fingerprint,
                        onConfigChanged: ctrl.updateConfig,
                        onAuthorizePin: ctrl.authorizePin,
                      ),
                      const SizedBox(height: 12),
                      ProtocolConfigPanel(
                        config: ctrl.config,
                        onChanged: ctrl.updateConfig,
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (ctrl.oledCurtainActive)
              Positioned.fill(
                child: OledCurtainOverlay(
                  activeUri: ctrl.activeUri,
                  onUnlock: () => ctrl.setOledCurtain(false),
                ),
              ),
          ],
        );
      },
    );
  }
}

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../core/bridge/koestream_client.dart';
import '../../core/bridge/mobile_controller.dart';
import '../../core/i18n/app_localizations.dart';
import '../../core/theme/koe_hairline_controls.dart';
import '../../core/theme/koestream_theme.dart';
import '../../core/updater/update_banner.dart';
import '../../core/updater/update_controller.dart';
import '../../core/version/app_version.dart';
import '../file_share/file_share_screen.dart';
import '../file_share/transfer_progress_banner.dart';
import 'native_qr_scanner_page.dart';
import 'oled_curtain_overlay.dart';
import 'protocol_config_panel.dart';
import 'security_pqc_panel.dart';
import 'trusted_peers_sheet.dart';

/// Clean Mobile Server home screen with borderless hairline rows and tucked-away
/// configuration sheets (matching the streamlined v2 layout on `#08090A`).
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

class _MobileServerScreenState extends State<MobileServerScreen>
    with WidgetsBindingObserver {
  int _lastClipboardSeq = 0;
  int _lastCompletedTransferSeq = 0;
  String? _promptedTransferId;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.controller.addListener(_onControllerChanged);
    widget.controller.initialize().then((_) {
      if (mounted) _checkSharedIntent();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.controller.removeListener(_onControllerChanged);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _checkSharedIntent();
    }
  }

  Future<void> _checkSharedIntent() async {
    final pairUri = await widget.controller.consumePendingPairUri();
    if (!mounted) return;
    if (pairUri != null && pairUri.isNotEmpty) {
      final i18n = AppLocalizations.of(context);
      final colors = AppThemeColors.of(context);
      final ok = await widget.controller.pairWithQrUri(pairUri);
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text(
            ok
                ? i18n.tr('qr_paired_success')
                : (widget.controller.lastError ?? i18n.tr('qr_invalid_code')),
          ),
          backgroundColor: ok ? colors.pulseGreen : colors.coralRed,
        ),
      );
    }

    final shared = await widget.controller.consumeSharedItems();
    if (!mounted) return;
    if (shared.files.isEmpty && shared.text.isEmpty) return;

    _openFileShareSheet(
      initialClipboardText: shared.text.isNotEmpty ? shared.text : null,
    );
    if (shared.files.isNotEmpty) {
      final i18n = AppLocalizations.of(context);
      final colors = AppThemeColors.of(context);
      final messenger = ScaffoldMessenger.maybeOf(context);
      messenger?.showSnackBar(
        SnackBar(content: Text(i18n.tr('shared_intent_sending'))),
      );
      final err = await widget.controller.sendFiles(shared.files);
      if (!mounted) return;
      messenger?.showSnackBar(
        SnackBar(
          content: Text(err ?? i18n.tr('file_share_sent_notice')),
          backgroundColor: err == null ? colors.pulseGreen : colors.coralRed,
        ),
      );
    }
  }

  void _onControllerChanged() {
    if (!mounted) return;
    final i18n = AppLocalizations.of(context);
    final seq = widget.controller.clipboardNoticeSeq;
    if (seq != _lastClipboardSeq) {
      _lastClipboardSeq = seq;
      final notice = widget.controller.lastClipboardNotice;
      if (notice != null) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(
            content: Text(
              '${i18n.tr('clipboard_received_notice')} ${notice.peerName}',
            ),
          ),
        );
      }
    }

    final active = widget.controller.activeTransfer;
    if (active != null &&
        active.direction == 'receiving' &&
        active.state == 'awaiting_confirmation' &&
        active.transferId != _promptedTransferId) {
      _promptedTransferId = active.transferId;
      _showIncomingTransferDialog(active);
    } else if (active == null) {
      _promptedTransferId = null;
    }

    final doneSeq = widget.controller.completedTransferSeq;
    if (doneSeq != _lastCompletedTransferSeq) {
      _lastCompletedTransferSeq = doneSeq;
      final done = widget.controller.lastCompletedTransfer;
      if (done != null && done.direction == 'receiving') {
        final dest = widget.controller.lastSavedDisplayPath ??
            i18n.tr('file_share_dest_android');
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(
            content: Text(
              '${i18n.tr('transfer_completed_received')} ${done.peerName}: ${done.currentFileName} ($dest)',
            ),
            action: SnackBarAction(
              label: i18n.tr('open_downloads_btn'),
              onPressed: widget.controller.openDownloadsFolder,
            ),
          ),
        );
      }
    }
  }

  String _formatBytes(BigInt bytes) {
    final b = bytes.toDouble();
    if (b >= 1024 * 1024) return '${(b / (1024 * 1024)).toStringAsFixed(1)} MB';
    if (b >= 1024) return '${(b / 1024).toStringAsFixed(0)} KB';
    return '${bytes.toInt()} B';
  }

  void _showIncomingTransferDialog(FfiTransferProgress transfer) {
    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context);
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: Text(i18n.tr('incoming_transfer_dialog_title')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              i18n.tr(
                'incoming_transfer_prompt',
                params: {
                  'peer': transfer.peerName,
                  'file': transfer.currentFileName,
                  'size': _formatBytes(transfer.totalBytes),
                },
              ),
              style: TextStyle(color: colors.textMain, fontSize: 13.5),
            ),
            const SizedBox(height: 8),
            Text(
              i18n.tr('file_share_dest_android'),
              style: TextStyle(color: colors.textMuted, fontSize: 11.5),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.of(ctx).pop();
              widget.controller
                  .respondIncomingTransfer(transfer.transferId, false);
            },
            child: Text(
              i18n.tr('incoming_transfer_reject'),
              style: TextStyle(color: colors.coralRed),
            ),
          ),
          FilledButton(
            onPressed: () {
              Navigator.of(ctx).pop();
              widget.controller
                  .respondIncomingTransfer(transfer.transferId, true);
            },
            child: Text(i18n.tr('incoming_transfer_accept')),
          ),
        ],
      ),
    );
  }

  Future<void> _openQrScanner() async {
    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context);
    final messenger = ScaffoldMessenger.of(context);

    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => NativeQrScannerPage(
          onQrDetected: (raw) async {
            final ok = await widget.controller.pairWithQrUri(raw);
            messenger.showSnackBar(
              SnackBar(
                content: Text(
                  ok
                      ? i18n.tr('qr_paired_success')
                      : (widget.controller.lastError ??
                          i18n.tr('qr_invalid_code')),
                ),
                backgroundColor: ok ? colors.pulseGreen : colors.coralRed,
              ),
            );
          },
          onManualPin: (pin) async {
            final ok = await widget.controller.authorizePin(pin);
            messenger.showSnackBar(
              SnackBar(
                content: Text(
                  ok
                      ? i18n.tr('pairing_code_authorized')
                      : (widget.controller.lastError ??
                          i18n.tr('qr_invalid_code')),
                ),
                backgroundColor: ok ? colors.pulseGreen : colors.coralRed,
              ),
            );
          },
        ),
      ),
    );
    if (mounted) {
      widget.controller.resumeNativeCaptureIfRunning();
    }
  }

  String _presetLabel(AppLocalizations i18n, StreamPreset preset) {
    return switch (preset) {
      StreamPreset.videoCall => i18n.tr('preset_call'),
      StreamPreset.rtspLowLatency => i18n.tr('preset_rtsp'),
      StreamPreset.obsBroadcast => i18n.tr('preset_obs'),
      StreamPreset.batterySaver => i18n.tr('preset_eco'),
      StreamPreset.audioOnly => i18n.tr('preset_audio_only'),
    };
  }

  String _activeProfileSummary(FfiStreamConfig cfg) {
    final proto = switch (cfg.protocol) {
      FfiStreamingProtocol.webRtc => 'WebRTC',
      FfiStreamingProtocol.rtsp => 'RTSP',
      FfiStreamingProtocol.srt => 'SRT',
    };
    if (cfg.audioOnly) {
      final kbps = (cfg.audioBitrateBps / 1000).round();
      return 'Audio · $kbps kbps · $proto';
    }
    return '${cfg.height}p · ${cfg.fps} fps · $proto';
  }

  Future<void> _showSaveCustomPresetDialog() async {
    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context);
    final messenger = ScaffoldMessenger.of(context);

    final name = await showDialog<String>(
      context: context,
      builder: (_) => _SaveCustomPresetDialog(i18n: i18n),
    );
    if (name != null && name.trim().isNotEmpty) {
      await widget.controller.saveCurrentAsCustomPreset(name);
      messenger.showSnackBar(
        SnackBar(
          content: Text('${i18n.tr("custom_preset_saved")}: ${name.trim()}'),
          backgroundColor: colors.pulseGreen,
        ),
      );
    }
  }

  void _openPresetsSheet() {
    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context);
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.65,
        minChildSize: 0.4,
        maxChildSize: 0.9,
        builder: (context, scrollController) => ListenableBuilder(
          listenable: widget.controller,
          builder: (context, _) {
            final ctrl = widget.controller;
            final items = [
              (
                StreamPreset.videoCall,
                Icons.video_call_outlined,
                i18n.tr('preset_call'),
                i18n.tr('preset_call_desc'),
              ),
              (
                StreamPreset.rtspLowLatency,
                Icons.bolt_outlined,
                i18n.tr('preset_rtsp'),
                i18n.tr('preset_rtsp_desc'),
              ),
              (
                StreamPreset.obsBroadcast,
                Icons.live_tv_outlined,
                i18n.tr('preset_obs'),
                i18n.tr('preset_obs_desc'),
              ),
              (
                StreamPreset.batterySaver,
                Icons.battery_saver_outlined,
                i18n.tr('preset_eco'),
                i18n.tr('preset_eco_desc'),
              ),
              (
                StreamPreset.audioOnly,
                Icons.mic_none_outlined,
                i18n.tr('preset_audio_only'),
                i18n.tr('preset_audio_only_desc'),
              ),
            ];
            return ListView(
              controller: scrollController,
              padding: const EdgeInsets.only(bottom: 20),
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                  child: Text(
                    i18n.tr('presets_title'),
                    style: KoeStreamTheme.heading(
                      context: context,
                      fontSize: 16,
                    ),
                  ),
                ),
                Divider(color: colors.border, height: 1),
                ...items.map((item) {
                  final selected = ctrl.activeCustomPresetId == null &&
                      ctrl.activePreset == item.$1;
                  return ListTile(
                    leading: Icon(
                      item.$2,
                      color: selected ? colors.primaryAccent : colors.textMuted,
                    ),
                    title: Text(
                      item.$3,
                      style: TextStyle(
                        color: colors.textMain,
                        fontSize: 14,
                        fontWeight: selected
                            ? KoeStreamTheme.weightW590
                            : KoeStreamTheme.weightRegular,
                      ),
                    ),
                    subtitle: Text(
                      item.$4,
                      style: TextStyle(color: colors.textMuted, fontSize: 12),
                    ),
                    trailing: selected
                        ? Icon(Icons.check_rounded, color: colors.primaryAccent)
                        : null,
                    onTap: () {
                      ctrl.applyPreset(item.$1);
                      Navigator.of(ctx).pop();
                    },
                  );
                }),
                if (ctrl.customPresets.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Divider(color: colors.border, height: 1),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 14, 20, 6),
                    child: Text(
                      i18n.tr('custom_presets_section'),
                      style: TextStyle(
                        color: colors.textMuted,
                        fontSize: 11.5,
                        fontWeight: KoeStreamTheme.weightW590,
                        letterSpacing: 0.4,
                      ),
                    ),
                  ),
                  ...ctrl.customPresets.map((preset) {
                    final selected = ctrl.activeCustomPresetId == preset.id;
                    return ListTile(
                      leading: Icon(
                        Icons.tune_rounded,
                        color:
                            selected ? colors.primaryAccent : colors.textMuted,
                      ),
                      title: Text(
                        preset.name,
                        style: TextStyle(
                          color: colors.textMain,
                          fontSize: 14,
                          fontWeight: selected
                              ? KoeStreamTheme.weightW590
                              : KoeStreamTheme.weightRegular,
                        ),
                      ),
                      subtitle: Text(
                        preset.summaryLabel(),
                        style: KoeStreamTheme.mono(
                          context: context,
                          fontSize: 11,
                          color: colors.textMuted,
                        ),
                      ),
                      trailing: IconButton(
                        icon: Icon(
                          Icons.delete_outline_rounded,
                          size: 18,
                          color: colors.textAsh,
                        ),
                        onPressed: () => ctrl.deleteCustomPreset(preset.id),
                      ),
                      onTap: () {
                        ctrl.applyCustomPreset(preset);
                        Navigator.of(ctx).pop();
                      },
                    );
                  }),
                ],
                const SizedBox(height: 8),
                Divider(color: colors.border, height: 1),
                ListTile(
                  key: const Key('save_custom_preset_btn'),
                  leading: Icon(
                    Icons.add_circle_outline_rounded,
                    color: colors.primaryAccent,
                  ),
                  title: Text(
                    i18n.tr('save_custom_preset_btn'),
                    style: TextStyle(
                      color: colors.primaryAccent,
                      fontSize: 13.5,
                      fontWeight: KoeStreamTheme.weightW510,
                    ),
                  ),
                  onTap: () async {
                    Navigator.of(ctx).pop();
                    await _showSaveCustomPresetDialog();
                  },
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildStudioPowerDial({
    required BuildContext context,
    required AppLocalizations i18n,
    required MobileController ctrl,
  }) {
    final colors = AppThemeColors.of(context);
    final isRunning = ctrl.serverRunning;
    final isStandby = ctrl.isInStandby;
    final ringColor = isRunning
        ? (isStandby ? colors.signalTeal : colors.coralRed)
        : colors.border;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: 228,
          height: 228,
          child: Stack(
            alignment: Alignment.center,
            children: [
              // Outer precision hairline ring
              AnimatedContainer(
                duration: const Duration(milliseconds: 220),
                width: 228,
                height: 228,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: ringColor.withValues(alpha: isRunning ? 0.30 : 0.45),
                    width: 1,
                  ),
                ),
              ),
              // Middle precision hairline ring
              AnimatedContainer(
                duration: const Duration(milliseconds: 220),
                width: 184,
                height: 184,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: ringColor.withValues(alpha: isRunning ? 0.55 : 0.75),
                    width: 1,
                  ),
                ),
              ),
              // Interactive Core Trigger
              Material(
                color: Colors.transparent,
                shape: const CircleBorder(),
                child: InkWell(
                  key: const Key('mobile_server_toggle_btn'),
                  customBorder: const CircleBorder(),
                  onTap: ctrl.toggleServer,
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 220),
                    width: 144,
                    height: 144,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: isRunning
                          ? const Color(0xFF0E1012)
                          : colors.primaryAccent,
                      border: isRunning
                          ? Border.all(
                              color: isStandby
                                  ? colors.signalTeal
                                  : colors.coralRed,
                              width: 2,
                            )
                          : null,
                      boxShadow: [
                        BoxShadow(
                          color: (isRunning
                                  ? (isStandby
                                      ? colors.signalTeal
                                      : colors.coralRed)
                                  : colors.primaryAccent)
                              .withValues(alpha: isRunning ? 0.20 : 0.16),
                          blurRadius: 34,
                          spreadRadius: 2,
                        ),
                      ],
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          isRunning
                              ? Icons.stop_rounded
                              : Icons.play_arrow_rounded,
                          size: isRunning ? 40 : 44,
                          color: isRunning
                              ? Colors.white
                              : colors.onPrimaryAccent,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          isRunning
                              ? i18n.tr('server_stop')
                              : i18n.tr('server_start'),
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: KoeStreamTheme.weightW590,
                            letterSpacing: -0.1,
                            color: isRunning
                                ? Colors.white
                                : colors.onPrimaryAccent,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        Text(
          _activeProfileSummary(ctrl.config),
          style: KoeStreamTheme.mono(
            context: context,
            fontSize: 12,
            color: isRunning
                ? (isStandby ? colors.signalTeal : colors.pulseGreen)
                : colors.textMuted,
          ),
        ),
        if (isRunning) ...[
          const SizedBox(height: 4),
          Text(
            isStandby
                ? i18n.tr('mobile_standby_dial_sub')
                : i18n.tr('mobile_streaming_live'),
            style: TextStyle(
              fontSize: 11.5,
              color: isStandby ? colors.signalTeal : colors.pulseGreen,
            ),
          ),
        ],
      ],
    );
  }

  void _openFileShareSheet({String? initialClipboardText}) {
    final i18n = AppLocalizations.of(context);
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.78,
        minChildSize: 0.45,
        maxChildSize: 0.94,
        builder: (context, _) => ListenableBuilder(
          listenable: widget.controller,
          builder: (context, _) {
            final ctrl = widget.controller;
            return FileShareScreen(
              hasConnectedPeer: ctrl.canShareFiles,
              peerLabel: ctrl.fileShareTargetLabel,
              activeTransfer: ctrl.activeTransfer,
              lastCompletedTransfer: ctrl.lastCompletedTransfer,
              lastSavedPath: ctrl.lastSavedDisplayPath,
              onDismissCompleted: ctrl.dismissLastCompletedTransfer,
              onOpenDownloads: ctrl.openDownloadsFolder,
              downloadsHint: i18n.tr('file_share_dest_android'),
              initialClipboardText: initialClipboardText,
              onSendClipboard: ctrl.sendClipboard,
              onCancelTransfer: ctrl.cancelTransfer,
              onPickFiles: ctrl.pickAndSendFiles,
              onPickFolder: ctrl.pickAndSendFolder,
            );
          },
        ),
      ),
    );
  }

  String _advancedSummary(FfiStreamConfig cfg) {
    final proto = switch (cfg.protocol) {
      FfiStreamingProtocol.webRtc => 'WebRTC',
      FfiStreamingProtocol.rtsp => 'RTSP',
      FfiStreamingProtocol.srt => 'SRT',
    };
    final vCodec = switch (cfg.videoCodec) {
      FfiVideoCodec.h264 => 'H.264',
      FfiVideoCodec.h265 => 'H.265',
      FfiVideoCodec.av1 => 'AV1',
    };
    final mbps = (cfg.videoBitrateBps / 1000000).round();
    final aCodec = cfg.audioCodec == FfiAudioCodec.opus ? 'Opus' : 'PCM';
    if (cfg.audioOnly) {
      return '$proto · $aCodec';
    }
    return '$proto · $vCodec · $mbps Mbps · $aCodec';
  }

  void _openConfigSheet() {
    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context);
    bool advancedExpanded = false;

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) => DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.80,
          minChildSize: 0.45,
          maxChildSize: 0.94,
          builder: (context, scrollController) => ListenableBuilder(
            listenable:
                Listenable.merge([widget.prefsController, widget.controller]),
            builder: (context, _) {
              final ctrl = widget.controller;
              return ListView(
                controller: scrollController,
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 28),
                children: [
                  Row(
                    children: [
                      Text(
                        i18n.tr('menu_title'),
                        style: KoeStreamTheme.heading(
                          context: context,
                          fontSize: 16,
                        ),
                      ),
                      const Spacer(),
                      IconButton(
                        tooltip: i18n.tr('settings_theme_label'),
                        icon: Icon(
                          widget.prefsController.themeMode == ThemeMode.dark
                              ? Icons.light_mode_outlined
                              : Icons.dark_mode_outlined,
                          size: 20,
                          color: colors.textMuted,
                        ),
                        onPressed: widget.prefsController.toggleThemeMode,
                      ),
                      IconButton(
                        icon: Icon(Icons.close_rounded, color: colors.textMuted),
                        onPressed: () => Navigator.of(ctx).pop(),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),

                  // Essential Controls (always visible, zero pills)
                  EssentialMediaConfigPanel(
                    config: ctrl.config,
                    onChanged: ctrl.updateConfig,
                  ),
                  const SizedBox(height: 14),
                  KoeSectionHeader(
                    title: i18n.tr('security_mode_title'),
                  ),
                  const SizedBox(height: 10),
                  SecurityPqcPanel(
                    config: ctrl.config,
                    fingerprint: ctrl.identity?.fingerprint,
                    onConfigChanged: ctrl.updateConfig,
                    onAuthorizePin: ctrl.authorizePin,
                    showAdvancedAuth: false,
                  ),
                  const SizedBox(height: 6),
                  Divider(color: colors.border, height: 1),
                  InkWell(
                    key: const Key('mobile_trusted_peers_row'),
                    onTap: () => TrustedPeersSheet.show(
                      context,
                      peers: ctrl.trustedPeers,
                      onRevoke: ctrl.revokePeer,
                      onPairNewPc: _openQrScanner,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      child: Row(
                        children: [
                          Icon(
                            Icons.devices_rounded,
                            size: 20,
                            color: colors.textMuted,
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  i18n.tr('paired_devices_btn'),
                                  style: TextStyle(
                                    color: colors.textMain,
                                    fontSize: 14,
                                    fontWeight: KoeStreamTheme.weightW510,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  ctrl.trustedPeers.isEmpty
                                      ? i18n.tr('paired_devices_subtitle')
                                      : (ctrl.trustedPeers.length == 1
                                          ? i18n.tr('paired_pcs_count_one')
                                          : i18n.tr(
                                              'paired_pcs_count_many',
                                              params: {
                                                'count':
                                                    '${ctrl.trustedPeers.length}',
                                              },
                                            )),
                                  style: TextStyle(
                                    color: colors.textMuted,
                                    fontSize: 12,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Icon(
                            Icons.chevron_right_rounded,
                            size: 18,
                            color: colors.textAsh,
                          ),
                        ],
                      ),
                    ),
                  ),
                  Divider(color: colors.border, height: 1),
                  const SizedBox(height: 6),
                  KoeHairlineSwitch(
                    key: const Key('mobile_confirm_incoming_switch'),
                    title: i18n.tr('confirm_before_receiving_toggle'),
                    value: ctrl.confirmIncomingTransfers,
                    onChanged: ctrl.setConfirmIncomingTransfers,
                  ),
                  KoeHairlineSwitch(
                    key: const Key('mobile_auto_check_updates_switch'),
                    title: i18n.tr('settings_auto_check_updates'),
                    subtitle: i18n.tr('settings_auto_check_updates_desc'),
                    value: ctrl.updateController.autoCheckEnabled,
                    onChanged: ctrl.updateController.setAutoCheckEnabled,
                  ),
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        OutlinedButton.icon(
                          onPressed: ctrl.updateController.state ==
                                  UpdateCheckState.checking
                              ? null
                              : () => ctrl.updateController.checkNow(),
                          icon: const Icon(
                            Icons.system_update_outlined,
                            size: 15,
                          ),
                          label: Text(i18n.tr('settings_check_updates')),
                        ),
                        Text(
                          'v$kKoeStreamAppVersion',
                          style: KoeStreamTheme.mono(
                            context: context,
                            fontSize: 11,
                            color: colors.textAsh,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                  KoeSectionHeader(
                    title: i18n.tr('settings_language_section'),
                  ),
                  const SizedBox(height: 8),
                  KoeHairlineStrip<String>(
                    key: const Key('mobile_language_strip'),
                    options: [
                      KoeStripOption(
                        value: 'auto',
                        label: i18n.tr('lang_auto'),
                      ),
                      KoeStripOption(
                        value: 'en',
                        label: i18n.tr('lang_en'),
                      ),
                      KoeStripOption(
                        value: 'es',
                        label: i18n.tr('lang_es'),
                      ),
                    ],
                    selected:
                        widget.prefsController.overrideLocale?.languageCode ??
                            'auto',
                    onSelected: widget.prefsController.setLanguage,
                  ),
                  const SizedBox(height: 14),

                  // Collapsible Advanced Accordion (100% of options preserved)
                  InkWell(
                    key: const Key('mobile_advanced_accordion'),
                    onTap: () => setSheetState(
                      () => advancedExpanded = !advancedExpanded,
                    ),
                    child: Container(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      decoration: BoxDecoration(
                        border: Border(
                          top: BorderSide(color: colors.border),
                          bottom: BorderSide(
                            color: advancedExpanded
                                ? colors.primaryAccent.withValues(alpha: 0.6)
                                : colors.border,
                          ),
                        ),
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 2,
                            height: 22,
                            color: colors.primaryAccent,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  i18n.tr('config_advanced_title').toUpperCase(),
                                  style: TextStyle(
                                    fontFamily: KoeStreamTheme.monoFontFamily,
                                    fontSize: 11,
                                    letterSpacing: 0.7,
                                    fontWeight: KoeStreamTheme.weightW590,
                                    color: colors.textMain,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  _advancedSummary(ctrl.config),
                                  style: KoeStreamTheme.mono(
                                    context: context,
                                    fontSize: 10.5,
                                    color: colors.textAsh,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Icon(
                            advancedExpanded
                                ? Icons.expand_less_rounded
                                : Icons.expand_more_rounded,
                            color: colors.textMuted,
                            size: 20,
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (advancedExpanded) ...[
                    const SizedBox(height: 14),
                    ProtocolConfigPanel(
                      config: ctrl.config,
                      onChanged: ctrl.updateConfig,
                      supportedVideoCodecs: ctrl.supportedVideoCodecs,
                    ),
                    const SizedBox(height: 16),
                    Divider(color: colors.border, height: 1),
                    const SizedBox(height: 12),
                    Text(
                      i18n.tr('config_network_tools'),
                      style: TextStyle(
                        color: colors.textMain,
                        fontSize: 12.5,
                        fontWeight: KoeStreamTheme.weightW590,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: SelectableText(
                            ctrl.activeUri,
                            key: const Key('mobile_active_uri_text'),
                            style: KoeStreamTheme.mono(
                              context: context,
                              fontSize: 11.5,
                              color: colors.textBody,
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: i18n.tr('copy_uri_btn'),
                          icon: Icon(
                            Icons.copy_rounded,
                            size: 16,
                            color: colors.textMuted,
                          ),
                          onPressed: () {
                            Clipboard.setData(
                              ClipboardData(text: ctrl.activeUri),
                            );
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(i18n.tr('uri_copied_notice')),
                              ),
                            );
                          },
                        ),
                      ],
                    ),
                    if (ctrl.identity?.fingerprint != null &&
                        ctrl.identity!.fingerprint.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        '${i18n.tr('security_fingerprint')}: ${ctrl.identity!.fingerprint}',
                        style: KoeStreamTheme.mono(
                          context: context,
                          fontSize: 11,
                          color: colors.textAsh,
                        ),
                      ),
                    ],
                    if (ctrl.config.securityMode ==
                        FfiSecurityMode.zeroTrustPqc) ...[
                      const SizedBox(height: 10),
                      ManualPinAuthorizeRow(
                        onAuthorizePin: ctrl.authorizePin,
                      ),
                    ],
                    const SizedBox(height: 12),
                    KoeHairlineSwitch(
                      key: const Key('mobile_standby_when_idle_switch'),
                      title: i18n.tr('mobile_standby_toggle_title'),
                      subtitle: i18n.tr('mobile_standby_toggle_desc'),
                      value: ctrl.standbyWhenIdle,
                      onChanged: ctrl.setStandbyWhenIdle,
                    ),
                    const SizedBox(height: 4),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        key: const Key('oled_curtain_btn'),
                        style: TextButton.styleFrom(
                          foregroundColor: colors.textMuted,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 8,
                          ),
                        ),
                        onPressed: () {
                          Navigator.of(ctx).pop();
                          ctrl.setOledCurtain(true);
                        },
                        icon: const Icon(Icons.bedtime_outlined, size: 16),
                        label: Text(
                          i18n.tr('oled_curtain_btn'),
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                    ),
                  ],
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _actionRow({
    Key? key,
    required BuildContext context,
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
    Widget? trailing,
  }) {
    final colors = AppThemeColors.of(context);
    return InkWell(
      key: key,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 15),
        child: Row(
          children: [
            Icon(icon, size: 20, color: colors.textMuted),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      color: colors.textMain,
                      fontSize: 14,
                      fontWeight: KoeStreamTheme.weightW510,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: TextStyle(
                      color: colors.textMuted,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
            trailing ??
                Icon(
                  Icons.chevron_right_rounded,
                  size: 18,
                  color: colors.textAsh,
                ),
          ],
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
        final isPqc = ctrl.config.securityMode == FfiSecurityMode.zeroTrustPqc;
        final isAudioOnly = ctrl.config.audioOnly;

        return Stack(
          children: [
            Scaffold(
              backgroundColor: colors.canvas,
              appBar: AppBar(
                titleSpacing: 20,
                title: Row(
                  children: [
                    Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        color: isRunning
                            ? (ctrl.isInStandby
                                ? colors.signalTeal
                                : colors.pulseGreen)
                            : colors.textMuted,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      i18n.tr('app_name'),
                      style: KoeStreamTheme.heading(
                        context: context,
                        fontSize: 16,
                      ),
                    ),
                    if (isPqc) ...[
                      const SizedBox(width: 8),
                      Icon(
                        Icons.lock_outline,
                        key: const Key('mobile_encrypted_lock_icon'),
                        size: 16,
                        color: colors.pulseGreen,
                      ),
                    ],
                  ],
                ),
              ),
              body: SafeArea(
                child: LayoutBuilder(
                  builder: (context, constraints) => SingleChildScrollView(
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        minHeight: constraints.maxHeight,
                      ),
                      child: IntrinsicHeight(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Padding(
                              padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                              child: UpdateBanner(
                                controller: ctrl.updateController,
                              ),
                            ),
                            // Minimal Connection Status Header (no IP/URI, no E2EE text)
                            Padding(
                              padding:
                                  const EdgeInsets.fromLTRB(20, 12, 20, 18),
                              child: Row(
                                children: [
                                  Icon(
                                    ctrl.connectedClients > 0
                                        ? Icons.computer
                                        : (ctrl.isInStandby
                                            ? Icons.hourglass_top_rounded
                                            : Icons
                                                .portable_wifi_off_outlined),
                                    size: 16,
                                    color: ctrl.connectedClients > 0
                                        ? colors.pulseGreen
                                        : (ctrl.isInStandby
                                            ? colors.signalTeal
                                            : colors.textMuted),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      ctrl.connectedClients > 0
                                          ? '${i18n.tr("connected_clients")}: ${ctrl.connectedClients}'
                                          : (ctrl.isInStandby
                                              ? i18n.tr('mobile_standby_status')
                                              : i18n.tr('waiting_clients')),
                                      key: ctrl.isInStandby &&
                                              ctrl.connectedClients == 0
                                          ? const Key(
                                              'mobile_standby_status_text')
                                          : null,
                                      style: TextStyle(
                                        fontSize: 13,
                                        color: ctrl.connectedClients > 0
                                            ? colors.pulseGreen
                                            : (ctrl.isInStandby
                                                ? colors.signalTeal
                                                : colors.textMuted),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),

                            // Hairline Mode Strip (Camera + Audio | Audio Only) — preserves active protocol
                            Padding(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 20),
                              child: KoeHairlineStrip<bool>(
                                options: [
                                  KoeStripOption(
                                    value: false,
                                    label: i18n.tr('mode_video_audio'),
                                    icon: Icons.videocam_outlined,
                                  ),
                                  KoeStripOption(
                                    value: true,
                                    label: i18n.tr('mode_audio_only'),
                                    icon: Icons.mic_none_outlined,
                                  ),
                                ],
                                selected: isAudioOnly,
                                onSelected: (audioOnly) {
                                  if (audioOnly != isAudioOnly) {
                                    ctrl.updateConfig(
                                      StreamConfigHelpers.copyWith(
                                        ctrl.config,
                                        audioOnly: audioOnly,
                                        micEnabled: true,
                                      ),
                                    );
                                  }
                                },
                              ),
                            ),

                            const SizedBox(height: 14),

                            // Centered Precision Studio Power Dial using middle canvas
                            Expanded(
                              child: Center(
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 20,
                                    vertical: 16,
                                  ),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      _buildStudioPowerDial(
                                        context: context,
                                        i18n: i18n,
                                        ctrl: ctrl,
                                      ),
                                      if (ctrl.lastError != null) ...[
                                        const SizedBox(height: 14),
                                        Container(
                                          width: double.infinity,
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 12,
                                            vertical: 10,
                                          ),
                                          decoration: BoxDecoration(
                                            color: colors.coralRed
                                                .withValues(alpha: 0.12),
                                            border: Border(
                                              left: BorderSide(
                                                color: colors.coralRed,
                                                width: 2,
                                              ),
                                            ),
                                          ),
                                          child: Text(
                                            ctrl.lastError!,
                                            style: TextStyle(
                                              color: colors.coralRed,
                                              fontSize: 12,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ),
                            ),

                            if (ctrl.activeTransfer != null)
                              Padding(
                                padding:
                                    const EdgeInsets.fromLTRB(20, 4, 20, 8),
                                child: TransferProgressBanner(
                                  progress: ctrl.activeTransfer!,
                                  onCancel: ctrl.cancelTransfer,
                                ),
                              ),

                            // Primary Quick Actions (Pairing & File Sharing)
                            Padding(
                              padding:
                                  const EdgeInsets.fromLTRB(20, 8, 20, 14),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: ctrl.trustedPeers.isEmpty
                                        ? FilledButton.icon(
                                            key: const Key('mobile_pair_qr_btn'),
                                            style: FilledButton.styleFrom(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 12,
                                                vertical: 14,
                                              ),
                                              shape: RoundedRectangleBorder(
                                                borderRadius:
                                                    BorderRadius.circular(2),
                                              ),
                                            ),
                                            onPressed: _openQrScanner,
                                            icon: const Icon(
                                              Icons.qr_code_scanner_rounded,
                                              size: 18,
                                            ),
                                            label: Text(
                                              i18n.tr('mobile_scan_qr_btn'),
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          )
                                        : OutlinedButton.icon(
                                            key: const Key('mobile_pair_qr_btn'),
                                            style: OutlinedButton.styleFrom(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 12,
                                                vertical: 14,
                                              ),
                                              shape: RoundedRectangleBorder(
                                                borderRadius:
                                                    BorderRadius.circular(2),
                                              ),
                                            ),
                                            onPressed: _openQrScanner,
                                            icon: const Icon(
                                              Icons.qr_code_scanner_rounded,
                                              size: 18,
                                            ),
                                            label: Text(
                                              i18n.tr('mobile_scan_qr_btn'),
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: ctrl.trustedPeers.isNotEmpty
                                        ? FilledButton.icon(
                                            key: const Key(
                                              'mobile_file_share_row',
                                            ),
                                            style: FilledButton.styleFrom(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 12,
                                                vertical: 14,
                                              ),
                                              shape: RoundedRectangleBorder(
                                                borderRadius:
                                                    BorderRadius.circular(2),
                                              ),
                                            ),
                                            onPressed: _openFileShareSheet,
                                            icon: const Icon(
                                              Icons.swap_horiz_rounded,
                                              size: 18,
                                            ),
                                            label: Text(
                                              i18n.tr('quick_send_files_btn'),
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          )
                                        : OutlinedButton.icon(
                                            key: const Key(
                                              'mobile_file_share_row',
                                            ),
                                            style: OutlinedButton.styleFrom(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 12,
                                                vertical: 14,
                                              ),
                                              shape: RoundedRectangleBorder(
                                                borderRadius:
                                                    BorderRadius.circular(2),
                                              ),
                                            ),
                                            onPressed: _openFileShareSheet,
                                            icon: const Icon(
                                              Icons.swap_horiz_rounded,
                                              size: 18,
                                            ),
                                            label: Text(
                                              i18n.tr('quick_send_files_btn'),
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                  ),
                                ],
                              ),
                            ),

                            Divider(color: colors.border, height: 1),

                            // Secondary Hairline Action Rows anchored to bottom thumb zone
                            _actionRow(
                              key: const Key('mobile_presets_row'),
                              context: context,
                              icon: Icons.auto_awesome_outlined,
                              title: i18n.tr('presets_title'),
                              subtitle: ctrl.activeCustomPreset?.name ??
                                  _presetLabel(i18n, ctrl.activePreset),
                              onTap: _openPresetsSheet,
                            ),
                            Divider(color: colors.border, height: 1),
                            _actionRow(
                              key: const Key('mobile_advanced_config_row'),
                              context: context,
                              icon: Icons.tune_outlined,
                              title: i18n.tr('menu_title'),
                              subtitle: i18n.tr('protocol_label'),
                              onTap: _openConfigSheet,
                            ),
                          ],
                        ),
                      ),
                    ),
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

class _SaveCustomPresetDialog extends StatefulWidget {
  final AppLocalizations i18n;

  const _SaveCustomPresetDialog({required this.i18n});

  @override
  State<_SaveCustomPresetDialog> createState() =>
      _SaveCustomPresetDialogState();
}

class _SaveCustomPresetDialogState extends State<_SaveCustomPresetDialog> {
  final TextEditingController _nameController = TextEditingController();
  final FocusNode _focusNode = FocusNode();
  bool _canSave = false;

  @override
  void initState() {
    super.initState();
    _nameController.addListener(() {
      final hasText = _nameController.text.trim().isNotEmpty;
      if (hasText != _canSave) {
        setState(() => _canSave = hasText);
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _focusNode.requestFocus();
      }
    });
  }

  @override
  void dispose() {
    _focusNode.dispose();
    _nameController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final i18n = widget.i18n;
    return AlertDialog(
      title: Text(i18n.tr('save_custom_preset_title')),
      content: TextField(
        key: const Key('custom_preset_name_input'),
        controller: _nameController,
        focusNode: _focusNode,
        autofocus: true,
        textInputAction: TextInputAction.done,
        decoration: InputDecoration(
          hintText: i18n.tr('save_custom_preset_hint'),
        ),
        onSubmitted: (v) {
          if (v.trim().isNotEmpty) {
            Navigator.of(context).pop(v.trim());
          }
        },
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(i18n.tr('cancel_btn')),
        ),
        FilledButton(
          key: const Key('confirm_save_custom_preset_btn'),
          onPressed: _canSave
              ? () => Navigator.of(context).pop(_nameController.text.trim())
              : null,
          child: Text(i18n.tr('save_btn')),
        ),
      ],
    );
  }
}

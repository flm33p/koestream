// ignore_for_file: deprecated_member_use
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../core/i18n/app_localizations.dart';
import '../../core/theme/koestream_theme.dart';
import '../../protocol/crypto_pairing_service.dart';
import '../../protocol/discovery_service.dart';
import '../../protocol/file_transfer_service.dart';
import '../../protocol/models.dart';

/// KoeStream Android Mobile Server Screen.
/// Linear Design System ("Midnight Precision Instrument").
/// Supports seamless Dark and Light modes with the theme toggle in the top-right app bar.
class MobileServerScreen extends StatefulWidget {
  final AppPreferencesController prefsController;
  final CryptoPairingService cryptoService;
  final DiscoveryService discoveryService;

  const MobileServerScreen({
    super.key,
    required this.prefsController,
    required this.cryptoService,
    required this.discoveryService,
  });

  @override
  State<MobileServerScreen> createState() => _MobileServerScreenState();
}

class _MobileServerScreenState extends State<MobileServerScreen>
    with WidgetsBindingObserver {
  static const MethodChannel _nativeChannel =
      MethodChannel('com.koestream.server/native');

  late final FileTransferService _fileTransferService;
  StreamSubscription<TransferCompletionNotice>? _transferDoneSub;
  StreamSubscription<ClipboardReceivedNotice>? _clipboardSub;
  String? _selectedTargetPeerId;

  bool _isServerRunning = false;
  bool _isOledCurtainActive = false;
  bool _isPairingDialogShowing = false;
  StreamSubscription<IncomingPairingRequest>? _pairingRequestSub;
  StreamSubscription<int>? _clientsCountSub;
  int _connectedClients = 0;
  String _localIp = '192.168.1.50';
  String _publicKeyFingerprint = '...';
  ScenarioPreset _activePreset = ScenarioPreset.videoCall;
  StreamSettings _settings = StreamSettings.fromPreset(ScenarioPreset.videoCall);
  Set<VideoCodec> _supportedVideoCodecs = {VideoCodec.h264};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _fileTransferService = FileTransferService(
      cryptoService: widget.cryptoService,
      onConfirmIncomingTransfer: _promptIncomingTransferConfirmation,
    );
    widget.discoveryService.fileTransferService = _fileTransferService;
    _transferDoneSub = _fileTransferService.onTransferCompleted.listen((notice) {
      if (!mounted) return;
      final i18n = AppLocalizations.of(context);
      final colors = AppThemeColors.of(context);
      final label = notice.direction == TransferDirection.receiving
          ? '${i18n.tr("transfer_completed_received")} ${notice.peerName}: ${notice.primaryFileName}'
          : '${i18n.tr("transfer_completed_sent")} ${notice.peerName}: ${notice.primaryFileName}';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(label),
          backgroundColor: colors.pulseGreen,
          action: notice.direction == TransferDirection.receiving
              ? SnackBarAction(
                  label: i18n.tr('open_downloads_btn'),
                  textColor: Colors.black,
                  onPressed: () {
                    _fileTransferService.openDownloadsFolder(
                      highlightFilePath: notice.lastSavedFilePath,
                    );
                  },
                )
              : null,
        ),
      );
    });
    _clipboardSub = _fileTransferService.onClipboardReceived.listen((notice) {
      if (!mounted) return;
      final i18n = AppLocalizations.of(context);
      final colors = AppThemeColors.of(context);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('${i18n.tr("clipboard_received_notice")} ${notice.peerName}'),
          backgroundColor: colors.pulseGreen,
        ),
      );
    });

    SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
      DeviceOrientation.portraitDown,
    ]);
    _initNodeIdentity();
    widget.discoveryService.onMobilePeerConnected = ({
      required String peerId,
      required String computerName,
      required String publicKeyHex,
      required String pairingCode,
      String hostIp = '',
      int signalingPort = 8767,
    }) async {
      await widget.cryptoService.pairAndTrustPeer(
        peerId: peerId,
        computerName: computerName,
        remotePublicKeyHex: publicKeyHex,
        pairingCode: pairingCode,
        hostIp: hostIp,
        signalingPort: signalingPort,
      );
      _selectedTargetPeerId ??= peerId;
      if (mounted) setState(() {});
    };
    _clientsCountSub =
        widget.discoveryService.connectedClientsCountStream.listen((count) {
      if (mounted) setState(() => _connectedClients = count);
    });
    _pairingRequestSub = widget.discoveryService.onPairingRequest.listen((req) {
      if (mounted) {
        _handleIncomingPairingRequest(req);
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _checkAndroidSharedIntent();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _transferDoneSub?.cancel();
    _clipboardSub?.cancel();
    _pairingRequestSub?.cancel();
    _clientsCountSub?.cancel();
    _fileTransferService.dispose();
    SystemChrome.setPreferredOrientations(DeviceOrientation.values);
    super.dispose();
  }

  Future<void> _initNodeIdentity() async {
    try {
      await _nativeChannel.invokeMethod('requestPermissions');
    } catch (_) {}
    await _querySupportedCodecs();
    await widget.cryptoService.initializeIdentity();
    final pubHex = await widget.cryptoService.getPublicKeyHex();
    final fp = await widget.cryptoService.computeFingerprint(pubHex);
    final ips = await widget.discoveryService.getLocalLanIps();
    if (!mounted) return;
    setState(() {
      _publicKeyFingerprint = fp;
      if (ips.isNotEmpty) _localIp = ips.first;
    });
    // Auto-start server so it is immediately reachable for incoming connections & pairing
    await _ensureServerStarted();
    await _checkAndroidSharedIntent();
  }

  Future<void> _querySupportedCodecs() async {
    try {
      final res =
          await _nativeChannel.invokeMethod<List<dynamic>>('getSupportedCodecs');
      if (res != null && res.isNotEmpty) {
        final supported = <VideoCodec>{};
        for (final item in res) {
          final id = item.toString().toLowerCase();
          if (id == 'h264') supported.add(VideoCodec.h264);
          if (id == 'h265' || id == 'hevc') supported.add(VideoCodec.h265);
          if (id == 'av1') supported.add(VideoCodec.av1);
        }
        if (mounted && supported.isNotEmpty) {
          setState(() {
            _supportedVideoCodecs = supported;
            if (!supported.contains(_settings.videoCodec)) {
              _settings = _settings.copyWith(videoCodec: VideoCodec.h264);
            }
          });
        }
      }
    } catch (_) {}
  }

  String get _mobileDeviceId {
    final cleanFp = _publicKeyFingerprint.replaceAll(':', '').toLowerCase();
    final suffix = cleanFp.length >= 6 ? cleanFp.substring(0, 6) : 'node';
    return 'android-${_localIp.replaceAll(".", "-")}-$suffix';
  }

  void _updateSettings(StreamSettings next, {ScenarioPreset? preset}) {
    setState(() {
      if (preset != null) {
        _activePreset = preset;
      }
      _settings = next;
    });
    if (_isServerRunning) {
      widget.discoveryService.updateServerSettings(_settings);
    }
  }

  Future<void> _ensureServerStarted() async {
    if (_isServerRunning) return;
    await _toggleServer();
  }

  Future<void> _toggleServer() async {
    final nextState = !_isServerRunning;
    setState(() => _isServerRunning = nextState);
    if (nextState) {
      final ips = await widget.discoveryService.getLocalLanIps();
      if (ips.isNotEmpty && mounted) {
        setState(() => _localIp = ips.first);
      }
      final pubHex = await widget.cryptoService.getPublicKeyHex();
      await widget.discoveryService.startServerBeacon(
        deviceId: _mobileDeviceId,
        displayName: 'KoeStream Mobile ($_localIp)',
        settings: _settings,
        publicKeyHex: pubHex,
        cryptoService: widget.cryptoService,
      );
      try {
        await _nativeChannel.invokeMethod('startForegroundStreamService', {
          'port': _settings.listenPort,
          'protocol': _settings.protocol.id,
          'audioOnly': _settings.audioOnly,
        });
      } catch (_) {}
    } else {
      await widget.discoveryService.stopServerBeacon();
      try {
        await _nativeChannel.invokeMethod('stopForegroundStreamService');
      } catch (_) {}
    }
  }

  Future<void> _setOledCurtain(bool active) async {
    setState(() => _isOledCurtainActive = active);
    try {
      await _nativeChannel.invokeMethod('setOledDimmer', {'enabled': active});
    } catch (_) {}
  }

  void _applyPreset(ScenarioPreset preset) {
    final next = StreamSettings.fromPreset(
      preset,
      port: _settings.listenPort,
      encryptStreamE2E: _settings.encryptStreamE2E,
      requireMutualPairing: _settings.requireMutualPairing,
    );
    _updateSettings(next, preset: preset);
  }

  String _presetDisplayName(AppLocalizations i18n, ScenarioPreset preset) {
    switch (preset) {
      case ScenarioPreset.videoCall:
        return i18n.tr('preset_call');
      case ScenarioPreset.obsBroadcast:
        return i18n.tr('preset_obs');
      case ScenarioPreset.batterySaver:
        return i18n.tr('preset_eco');
      case ScenarioPreset.audioOnly:
        return i18n.tr('preset_audio_only');
      case ScenarioPreset.custom:
        return 'Personalizado / Custom';
    }
  }

  @override
  Widget build(BuildContext context) {
    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context, customAccent: widget.prefsController.accentColor);

    // Full-screen pure #000000 OLED Black Curtain mode
    if (_isOledCurtainActive) {
      return GestureDetector(
        onDoubleTap: () => _setOledCurtain(false),
        child: Scaffold(
          backgroundColor: colors.oledBlack,
          body: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.radio_button_checked,
                  color: colors.pulseGreen.withOpacity(0.3),
                  size: 20,
                ),
                const SizedBox(height: 8),
                Text(
                  i18n.tr('oled_curtain_hint'),
                  style: KoeStreamTheme.mono(
                    context: context,
                    fontSize: 11,
                    color: colors.textAsh,
                  ),
                  textAlign: TextAlign.center,
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: colors.canvas,
      appBar: AppBar(
        backgroundColor: colors.canvas,
        elevation: 0,
        scrolledUnderElevation: 0,
        titleSpacing: 20,
        iconTheme: IconThemeData(color: colors.textBody),
        title: Row(
          children: [
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                color: _isServerRunning
                    ? colors.pulseGreen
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
                fontWeight: KoeStreamTheme.weightW590,
                color: colors.textMain,
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: i18n.tr('menu_title'),
            icon: Icon(
              Icons.tune_outlined,
              size: 20,
              color: colors.textBody,
            ),
            onPressed: () => _openSystemSettingsSheet(i18n),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Status & Endpoint Hero Header
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 10, 20, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '$_localIp:${_settings.listenPort}',
                          style: KoeStreamTheme.mono(
                            context: context,
                            fontSize: 24,
                            fontWeight: KoeStreamTheme.weightW590,
                            color: colors.textMain,
                            letterSpacing: -0.5,
                          ),
                        ),
                      ),
                      if (_settings.encryptStreamE2E)
                        KoeStatusBadge(
                          label: 'E2EE',
                          color: colors.pulseGreen,
                          icon: Icons.lock_outline,
                        ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    _settings.buildExternalStreamUrl(_localIp),
                    style: KoeStreamTheme.mono(
                      context: context,
                      fontSize: 11.5,
                      color: colors.textMuted,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Icon(
                        _connectedClients > 0
                            ? Icons.computer
                            : Icons.portable_wifi_off_outlined,
                        size: 14,
                        color: _connectedClients > 0
                            ? colors.pulseGreen
                            : colors.textMuted,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        _connectedClients > 0
                            ? '${i18n.tr("connected_clients")}: $_connectedClients'
                            : i18n.tr('waiting_clients'),
                        style: TextStyle(
                          fontSize: 12,
                          color: _connectedClients > 0
                              ? colors.pulseGreen
                              : colors.textMuted,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),

            // Mode Toggle Bar (6px radius, theme-aware surface, hairline border)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Container(
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  color: colors.surface,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: colors.border, width: 1),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: InkWell(
                        borderRadius: BorderRadius.circular(4),
                        onTap: () {
                          _updateSettings(
                            _settings.copyWith(audioOnly: false),
                            preset: _activePreset == ScenarioPreset.audioOnly
                                ? ScenarioPreset.videoCall
                                : _activePreset,
                          );
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          decoration: BoxDecoration(
                            color: !_settings.audioOnly
                                ? colors.surfaceElevated
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(4),
                            border: Border.all(
                              color: !_settings.audioOnly
                                  ? colors.border
                                  : Colors.transparent,
                              width: 1,
                            ),
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(
                                Icons.videocam_outlined,
                                size: 16,
                                color: !_settings.audioOnly
                                    ? colors.pulseGreen
                                    : colors.textMuted,
                              ),
                              const SizedBox(width: 6),
                              Text(
                                i18n.tr('mode_video_audio'),
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: !_settings.audioOnly
                                      ? KoeStreamTheme.weightW590
                                      : KoeStreamTheme.weightRegular,
                                  color: !_settings.audioOnly
                                      ? colors.textMain
                                      : colors.textBody,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: InkWell(
                        borderRadius: BorderRadius.circular(4),
                        onTap: () {
                          _updateSettings(
                            _settings.copyWith(audioOnly: true, micEnabled: true),
                            preset: ScenarioPreset.audioOnly,
                          );
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          decoration: BoxDecoration(
                            color: _settings.audioOnly
                                ? colors.surfaceElevated
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(4),
                            border: Border.all(
                              color: _settings.audioOnly
                                  ? colors.border
                                  : Colors.transparent,
                              width: 1,
                            ),
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(
                                Icons.mic,
                                size: 16,
                                color: _settings.audioOnly
                                    ? colors.pulseGreen
                                    : colors.textMuted,
                              ),
                              const SizedBox(width: 6),
                              Text(
                                i18n.tr('mode_audio_only'),
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: _settings.audioOnly
                                      ? KoeStreamTheme.weightW590
                                      : KoeStreamTheme.weightRegular,
                                  color: _settings.audioOnly
                                      ? colors.textMain
                                      : colors.textBody,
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
            ),

            const SizedBox(height: 14),

            // Primary Action Button (Electric Acid Lime CTA)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: _isServerRunning
                          ? colors.coralRed
                          : colors.primaryAccent,
                      foregroundColor: _isServerRunning
                          ? Colors.white
                          : colors.onPrimaryAccent,
                      elevation: 0,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(6),
                        side: !_isServerRunning && Theme.of(context).brightness == Brightness.light
                            ? const BorderSide(color: Color(0xFFC4D200), width: 1)
                            : BorderSide.none,
                      ),
                    ),
                    onPressed: _toggleServer,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          _isServerRunning ? Icons.stop : Icons.play_arrow,
                          size: 18,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          _isServerRunning
                              ? i18n.tr('server_stop')
                              : i18n.tr('server_start'),
                          style: TextStyle(
                            fontFamily: KoeStreamTheme.uiFontFamily,
                            fontWeight: KoeStreamTheme.weightW590,
                            fontSize: 14,
                            letterSpacing: -0.165,
                            color: _isServerRunning
                                ? Colors.white
                                : colors.onPrimaryAccent,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (_isServerRunning) ...[
                    const SizedBox(height: 6),
                    TextButton.icon(
                      style: TextButton.styleFrom(
                        foregroundColor: colors.textMuted,
                      ),
                      onPressed: () => _setOledCurtain(true),
                      icon: const Icon(Icons.dark_mode_outlined, size: 16),
                      label: Text(
                        i18n.tr('oled_curtain_btn'),
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                  ],
                ],
              ),
            ),

            const SizedBox(height: 10),
            Divider(color: colors.border, height: 1),
            _buildActiveTransferBanner(i18n, colors),

            // Flat Configuration Menu Rows
            Expanded(
              child: ListView(
                padding: EdgeInsets.zero,
                children: [
                  ListTile(
                    leading: Icon(
                      Icons.folder_shared_outlined,
                      color: colors.pulseGreen,
                      size: 20,
                    ),
                    title: Text(
                      i18n.tr('file_share_title'),
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: KoeStreamTheme.weightW510,
                        color: colors.textMain,
                      ),
                    ),
                    subtitle: Text(
                      i18n.tr('file_share_subtitle'),
                      style: TextStyle(fontSize: 12, color: colors.textMuted),
                    ),
                    trailing: Icon(Icons.chevron_right, size: 18, color: colors.textAsh),
                    onTap: () => _openFileShareSheet(i18n),
                  ),
                  Divider(color: colors.border, height: 1, indent: 56),
                  ListTile(
                    leading: Icon(
                      Icons.qr_code_scanner_rounded,
                      color: colors.pulseGreen,
                      size: 20,
                    ),
                    title: Text(
                      i18n.tr('pair_new_pc_btn'),
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: KoeStreamTheme.weightW510,
                        color: colors.textMain,
                      ),
                    ),
                    subtitle: Text(
                      i18n.tr('pair_new_pc_subtitle'),
                      style: TextStyle(fontSize: 12, color: colors.textMuted),
                    ),
                    trailing: Icon(Icons.chevron_right, size: 18, color: colors.textAsh),
                    onTap: () => _openDirectMobilePairingSheet(i18n),
                  ),
                  Divider(color: colors.border, height: 1, indent: 56),
                  ListTile(
                    leading: Icon(
                      Icons.devices_other_outlined,
                      color: colors.pulseGreen,
                      size: 20,
                    ),
                    title: Text(
                      '${i18n.tr("paired_devices_btn")} (${widget.cryptoService.trustedPeers.length})',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: KoeStreamTheme.weightW510,
                        color: colors.textMain,
                      ),
                    ),
                    subtitle: Text(
                      i18n.tr('paired_devices_subtitle'),
                      style: TextStyle(fontSize: 12, color: colors.textMuted),
                    ),
                    trailing: Icon(Icons.chevron_right, size: 18, color: colors.textAsh),
                    onTap: () => _openPairedDevicesSheet(i18n),
                  ),
                  Divider(color: colors.border, height: 1, indent: 56),
                  if (!_settings.audioOnly) ...[
                    ListTile(
                      leading: Icon(
                        Icons.speed,
                        color: colors.pulseGreen,
                        size: 20,
                      ),
                      title: Text(
                        i18n.tr('menu_presets'),
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: KoeStreamTheme.weightW510,
                          color: colors.textMain,
                        ),
                      ),
                      subtitle: Text(
                        _presetDisplayName(i18n, _activePreset),
                        style: TextStyle(fontSize: 12, color: colors.textMuted),
                      ),
                      trailing: Icon(Icons.chevron_right, size: 18, color: colors.textAsh),
                      onTap: () => _openPresetsMenuSheet(i18n),
                    ),
                    Divider(color: colors.border, height: 1, indent: 56),
                    ListTile(
                      leading: Icon(
                        Icons.settings_input_antenna,
                        color: colors.pulseGreen,
                        size: 20,
                      ),
                      title: Text(
                        i18n.tr('protocol_label'),
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: KoeStreamTheme.weightW510,
                          color: colors.textMain,
                        ),
                      ),
                      subtitle: Text(
                        '${_settings.protocol.displayName} • ${_settings.protocol.typicalLatencyMs}',
                        style: TextStyle(fontSize: 12, color: colors.textMuted),
                      ),
                      trailing: Icon(Icons.chevron_right, size: 18, color: colors.textAsh),
                      onTap: () => _openProtocolMenuSheet(i18n),
                    ),
                    Divider(color: colors.border, height: 1, indent: 56),
                    ListTile(
                      leading: Icon(
                        Icons.videocam_outlined,
                        color: colors.pulseGreen,
                        size: 20,
                      ),
                      title: Text(
                        i18n.tr('video_settings'),
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: KoeStreamTheme.weightW510,
                          color: colors.textMain,
                        ),
                      ),
                      subtitle: Text(
                        '${_settings.resolution} • ${_settings.fps} FPS',
                        style: TextStyle(fontSize: 12, color: colors.textMuted),
                      ),
                      trailing: Icon(Icons.chevron_right, size: 18, color: colors.textAsh),
                      onTap: () => _openVideoMenuSheet(i18n),
                    ),
                    Divider(color: colors.border, height: 1, indent: 56),
                  ],
                  ListTile(
                    leading: Icon(
                      _settings.micEnabled
                          ? Icons.mic
                          : Icons.mic_off_outlined,
                      color: _settings.micEnabled
                          ? colors.pulseGreen
                          : colors.textMuted,
                      size: 20,
                    ),
                    title: Text(
                      i18n.tr('menu_audio'),
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: KoeStreamTheme.weightW510,
                        color: colors.textMain,
                      ),
                    ),
                    subtitle: Text(
                      '${_settings.micEnabled ? "MIC ON" : "MIC OFF"} • ${_settings.audioCodec.toUpperCase()} • ${_settings.noiseSuppression ? "NR ON" : "NR OFF"}',
                      style: TextStyle(fontSize: 12, color: colors.textMuted),
                    ),
                    trailing: Icon(Icons.chevron_right, size: 18, color: colors.textAsh),
                    onTap: () => _openAudioMenuSheet(i18n),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// System Configuration Modal Sheet (Replaces old Drawer)
  void _openSystemSettingsSheet(AppLocalizations i18n) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) {
        final colors = AppThemeColors.of(ctx, customAccent: widget.prefsController.accentColor);
        final langCode = widget.prefsController.overrideLocale?.languageCode ?? 'auto';
        final langName = langCode == 'auto'
            ? i18n.tr('lang_auto')
            : (langCode == 'es' ? i18n.tr('lang_es') : i18n.tr('lang_en'));

        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
                  child: Row(
                    children: [
                      Icon(Icons.tune_outlined, size: 18, color: colors.pulseGreen),
                      const SizedBox(width: 8),
                      Text(
                        i18n.tr('menu_title'),
                        style: KoeStreamTheme.heading(context: ctx, fontSize: 16),
                      ),
                    ],
                  ),
                ),
                Divider(color: colors.border, height: 1),
                ListTile(
                  leading: Icon(Icons.shield_outlined, color: colors.pulseGreen),
                  title: Text(
                    i18n.tr('menu_security'),
                    style: TextStyle(
                      color: colors.textMain,
                      fontSize: 13.5,
                      fontWeight: KoeStreamTheme.weightW510,
                    ),
                  ),
                  subtitle: Text(
                    _settings.encryptStreamE2E ? 'E2EE Zero-Trust • Activo' : 'Sin cifrado',
                    style: TextStyle(color: colors.textMuted, fontSize: 12),
                  ),
                  trailing: Icon(Icons.chevron_right, size: 18, color: colors.textAsh),
                  onTap: () {
                    Navigator.pop(ctx);
                    _openSecurityMenuSheet(i18n);
                  },
                ),
                Divider(color: colors.border, height: 1, indent: 56),
                ListTile(
                  leading: Icon(Icons.language_outlined, color: colors.pulseGreen),
                  title: Text(
                    i18n.tr('language_label'),
                    style: TextStyle(
                      color: colors.textMain,
                      fontSize: 13.5,
                      fontWeight: KoeStreamTheme.weightW510,
                    ),
                  ),
                  subtitle: Text(
                    langName,
                    style: TextStyle(color: colors.textMuted, fontSize: 12),
                  ),
                  trailing: Icon(Icons.chevron_right, size: 18, color: colors.textAsh),
                  onTap: () {
                    Navigator.pop(ctx);
                    _openLanguageMenuSheet(i18n);
                  },
                ),
                Divider(color: colors.border, height: 1, indent: 56),
                ListTile(
                  leading: Icon(Icons.palette_outlined, color: colors.pulseGreen),
                  title: Text(
                    i18n.tr('menu_appearance'),
                    style: TextStyle(
                      color: colors.textMain,
                      fontSize: 13.5,
                      fontWeight: KoeStreamTheme.weightW510,
                    ),
                  ),
                  subtitle: Text(
                    Theme.of(ctx).brightness == Brightness.dark
                        ? i18n.tr('theme_dark')
                        : i18n.tr('theme_light'),
                    style: TextStyle(color: colors.textMuted, fontSize: 12),
                  ),
                  trailing: Icon(Icons.chevron_right, size: 18, color: colors.textAsh),
                  onTap: () {
                    Navigator.pop(ctx);
                    _openAppearanceMenuSheet(i18n);
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// Menu 1: Quick Scenario Presets
  void _openPresetsMenuSheet(AppLocalizations i18n) {
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final colors = AppThemeColors.of(ctx);
          Widget buildOption(
            ScenarioPreset preset,
            IconData icon,
            String title,
            String subtitle,
          ) {
            final selected = _activePreset == preset;
            return RadioListTile<ScenarioPreset>(
              value: preset,
              groupValue: _activePreset,
              activeColor: colors.primaryAccent,
              secondary: Icon(
                icon,
                color: selected ? colors.primaryAccent : colors.textMuted,
              ),
              title: Text(
                title,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: selected ? KoeStreamTheme.weightW590 : KoeStreamTheme.weightRegular,
                  color: selected ? colors.textMain : colors.textBody,
                ),
              ),
              subtitle: Text(
                subtitle,
                style: TextStyle(fontSize: 12, color: colors.textMuted),
              ),
              onChanged: (val) {
                if (val != null) {
                  _applyPreset(val);
                  setSheetState(() {});
                  Navigator.pop(ctx);
                }
              },
            );
          }

          return SafeArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                  child: Text(
                    i18n.tr('presets_title'),
                    style: KoeStreamTheme.heading(context: ctx, fontSize: 15),
                  ),
                ),
                buildOption(
                  ScenarioPreset.videoCall,
                  Icons.videocam_outlined,
                  i18n.tr('preset_call'),
                  i18n.tr('preset_call_desc'),
                ),
                buildOption(
                  ScenarioPreset.obsBroadcast,
                  Icons.podcasts,
                  i18n.tr('preset_obs'),
                  i18n.tr('preset_obs_desc'),
                ),
                buildOption(
                  ScenarioPreset.batterySaver,
                  Icons.battery_saver,
                  i18n.tr('preset_eco'),
                  i18n.tr('preset_eco_desc'),
                ),
                buildOption(
                  ScenarioPreset.audioOnly,
                  Icons.mic,
                  i18n.tr('preset_audio_only'),
                  i18n.tr('preset_audio_only_desc'),
                ),
                const SizedBox(height: 8),
              ],
            ),
          );
        },
      ),
    );
  }

  /// Menu: Audio & Microphone Menu
  void _openAudioMenuSheet(AppLocalizations i18n) {
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final colors = AppThemeColors.of(ctx);
          return SafeArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                  child: Text(
                    i18n.tr('audio_settings'),
                    style: KoeStreamTheme.heading(context: ctx, fontSize: 15),
                  ),
                ),
                SwitchListTile(
                  secondary: Icon(Icons.mic_none_outlined, color: colors.textMuted),
                  title: Text(
                    i18n.tr('mic_enabled'),
                    style: TextStyle(fontSize: 13.5, color: colors.textMain),
                  ),
                  value: _settings.micEnabled,
                  onChanged: (v) {
                    _updateSettings(_settings.copyWith(micEnabled: v));
                    setSheetState(() {});
                  },
                ),
                SwitchListTile(
                  secondary: Icon(Icons.graphic_eq, color: colors.textMuted),
                  title: Text(
                    i18n.tr('noise_suppression'),
                    style: TextStyle(fontSize: 13.5, color: colors.textMain),
                  ),
                  value: _settings.noiseSuppression,
                  onChanged: (v) {
                    _updateSettings(_settings.copyWith(noiseSuppression: v));
                    setSheetState(() {});
                  },
                ),
                ListTile(
                  leading: Icon(Icons.audiotrack_outlined, color: colors.textMuted),
                  title: Text(
                    i18n.tr('audio_codec'),
                    style: TextStyle(fontSize: 13.5, color: colors.textMain),
                  ),
                  trailing: DropdownButton<String>(
                    value: _settings.audioCodec,
                    dropdownColor: colors.surfaceElevated,
                    underline: const SizedBox.shrink(),
                    items: [
                      DropdownMenuItem(value: 'opus', child: Text('Opus (Low Latency)', style: TextStyle(fontSize: 13, color: colors.textMain))),
                      DropdownMenuItem(value: 'aac', child: Text('AAC-LC', style: TextStyle(fontSize: 13, color: colors.textMain))),
                      DropdownMenuItem(value: 'pcm', child: Text('PCM 16-bit Raw', style: TextStyle(fontSize: 13, color: colors.textMain))),
                    ],
                    onChanged: (v) {
                      if (v != null) {
                        _updateSettings(_settings.copyWith(audioCodec: v));
                        setSheetState(() {});
                      }
                    },
                  ),
                ),
                const SizedBox(height: 12),
              ],
            ),
          );
        },
      ),
    );
  }

  /// Menu 3: Streaming Protocol Menu
  void _openProtocolMenuSheet(AppLocalizations i18n) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final colors = AppThemeColors.of(ctx);
          return SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.only(bottom: 12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                    child: Text(
                      i18n.tr('protocol_label'),
                      style: KoeStreamTheme.heading(context: ctx, fontSize: 15),
                    ),
                  ),
                  ...StreamingProtocol.values.map((proto) {
                    final selected = _settings.protocol == proto;
                    return RadioListTile<StreamingProtocol>(
                      value: proto,
                      groupValue: _settings.protocol,
                      activeColor: colors.primaryAccent,
                      title: Text(
                        proto.displayName,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: selected
                              ? KoeStreamTheme.weightW590
                              : KoeStreamTheme.weightRegular,
                          color: selected ? colors.textMain : colors.textBody,
                        ),
                      ),
                      subtitle: Text(
                        '${proto.typicalLatencyMs} • ${proto.encryptionScheme}',
                        style: TextStyle(fontSize: 12, color: colors.textMuted),
                      ),
                      onChanged: (val) {
                        if (val != null) {
                          final nextBitrate = StreamSettings.defaultBitrateFor(
                            _settings.resolution,
                            _settings.fps,
                            protocol: val,
                            videoCodec: _settings.videoCodec,
                          );
                          _updateSettings(
                            _settings.copyWith(
                              protocol: val,
                              videoBitrateBps: nextBitrate,
                            ),
                            preset: ScenarioPreset.custom,
                          );
                          setSheetState(() {});
                          Navigator.pop(ctx);
                        }
                      },
                    );
                  }),
                  const SizedBox(height: 8),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  /// Menu 4: Video & Optics Menu
  void _openVideoMenuSheet(AppLocalizations i18n) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final colors = AppThemeColors.of(ctx);
          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                    child: Text(
                      i18n.tr('video_settings'),
                      style: KoeStreamTheme.heading(context: ctx, fontSize: 15),
                    ),
                  ),
                  ListTile(
                    enabled: !_settings.audioOnly,
                    leading: Icon(Icons.memory_rounded, color: colors.textMuted),
                    title: Text(
                      i18n.tr('video_codec_rtp'),
                      style: TextStyle(fontSize: 13.5, color: colors.textMain),
                    ),
                    subtitle: Text(
                      _settings.videoCodec.rfcSpecification,
                      style: TextStyle(fontSize: 11.5, color: colors.textMuted),
                    ),
                    trailing: DropdownButton<VideoCodec>(
                      value: _supportedVideoCodecs.contains(_settings.videoCodec)
                          ? _settings.videoCodec
                          : VideoCodec.h264,
                      dropdownColor: colors.surfaceElevated,
                      underline: const SizedBox.shrink(),
                      items: VideoCodec.values
                          .map(
                            (codec) {
                              final isSupported =
                                  _supportedVideoCodecs.contains(codec);
                              return DropdownMenuItem<VideoCodec>(
                                value: codec,
                                enabled: isSupported,
                                child: Text(
                                  isSupported
                                      ? codec.displayName
                                      : '${codec.displayName} (No compatible)',
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: isSupported
                                        ? colors.textMain
                                        : colors.textMuted.withValues(alpha: 0.45),
                                  ),
                                ),
                              );
                            },
                          )
                          .toList(),
                      onChanged: _settings.audioOnly
                          ? null
                          : (codec) {
                              if (codec != null &&
                                  _supportedVideoCodecs.contains(codec)) {
                                final nextBitrate =
                                    StreamSettings.defaultBitrateFor(
                                  _settings.resolution,
                                  _settings.fps,
                                  protocol: _settings.protocol,
                                  videoCodec: codec,
                                );
                                _updateSettings(
                                  _settings.copyWith(
                                    videoCodec: codec,
                                    videoBitrateBps: nextBitrate,
                                  ),
                                  preset: ScenarioPreset.custom,
                                );
                                setSheetState(() {});
                              }
                            },
                    ),
                  ),
                  ListTile(
                    enabled: !_settings.audioOnly,
                    leading: Icon(Icons.aspect_ratio, color: colors.textMuted),
                    title: Text(
                      i18n.tr('resolution'),
                      style: TextStyle(fontSize: 13.5, color: colors.textMain),
                    ),
                    trailing: DropdownButton<String>(
                      value: _settings.resolution,
                      dropdownColor: colors.surfaceElevated,
                      underline: const SizedBox.shrink(),
                      items: [
                        DropdownMenuItem(value: '3840x2160', child: Text('4K UHD', style: TextStyle(fontSize: 13, color: colors.textMain))),
                        DropdownMenuItem(value: '1920x1080', child: Text('1080p FHD', style: TextStyle(fontSize: 13, color: colors.textMain))),
                        DropdownMenuItem(value: '1280x720', child: Text('720p HD', style: TextStyle(fontSize: 13, color: colors.textMain))),
                        DropdownMenuItem(value: '960x540', child: Text('540p qHD', style: TextStyle(fontSize: 13, color: colors.textMain))),
                      ],
                      onChanged: _settings.audioOnly
                          ? null
                          : (v) {
                              if (v != null) {
                                final nextBitrate =
                                    StreamSettings.defaultBitrateFor(
                                  v,
                                  _settings.fps,
                                  protocol: _settings.protocol,
                                  videoCodec: _settings.videoCodec,
                                );
                                _updateSettings(
                                  _settings.copyWith(
                                    resolution: v,
                                    videoBitrateBps: nextBitrate,
                                  ),
                                  preset: ScenarioPreset.custom,
                                );
                                setSheetState(() {});
                              }
                            },
                    ),
                  ),
                  ListTile(
                    enabled: !_settings.audioOnly,
                    leading: Icon(Icons.shutter_speed, color: colors.textMuted),
                    title: Text(
                      i18n.tr('fps'),
                      style: TextStyle(fontSize: 13.5, color: colors.textMain),
                    ),
                    trailing: DropdownButton<int>(
                      value: [15, 24, 30, 60].contains(_settings.fps) ? _settings.fps : 30,
                      dropdownColor: colors.surfaceElevated,
                      underline: const SizedBox.shrink(),
                      items: [
                        DropdownMenuItem(value: 30, child: Text(i18n.tr('fps_30_rec'), style: TextStyle(fontSize: 13, color: colors.textMain))),
                        DropdownMenuItem(value: 60, child: Text(i18n.tr('fps_60_pro'), style: TextStyle(fontSize: 13, color: colors.textMain))),
                        DropdownMenuItem(value: 24, child: Text(i18n.tr('fps_24_cine'), style: TextStyle(fontSize: 13, color: colors.textMain))),
                        DropdownMenuItem(value: 15, child: Text(i18n.tr('fps_15_eco'), style: TextStyle(fontSize: 13, color: colors.textMain))),
                      ],
                      onChanged: _settings.audioOnly
                          ? null
                          : (v) {
                              if (v != null) {
                                final nextBitrate =
                                    StreamSettings.defaultBitrateFor(
                                  _settings.resolution,
                                  v,
                                  protocol: _settings.protocol,
                                  videoCodec: _settings.videoCodec,
                                );
                                _updateSettings(
                                  _settings.copyWith(
                                    fps: v,
                                    videoBitrateBps: nextBitrate,
                                  ),
                                  preset: ScenarioPreset.custom,
                                );
                                setSheetState(() {});
                              }
                            },
                    ),
                  ),
                  ListTile(
                    enabled: !_settings.audioOnly,
                    leading: Icon(Icons.speed_rounded, color: colors.textMuted),
                    title: Text(
                      i18n.tr('video_bitrate_vbr'),
                      style: TextStyle(fontSize: 13.5, color: colors.textMain),
                    ),
                    subtitle: Text(
                      '${(_settings.videoBitrateBps / 1000000).toStringAsFixed(1)} Mbps VBR',
                      style: TextStyle(fontSize: 11.5, color: colors.textMuted),
                    ),
                    trailing: DropdownButton<int>(
                      value: [2000000, 4000000, 5000000, 6000000, 8000000, 12000000, 16000000]
                              .contains(_settings.videoBitrateBps)
                          ? _settings.videoBitrateBps
                          : 5000000,
                      dropdownColor: colors.surfaceElevated,
                      underline: const SizedBox.shrink(),
                      items: [
                        DropdownMenuItem(value: 2000000, child: Text(i18n.tr('bitrate_2m'), style: TextStyle(fontSize: 13, color: colors.textMain))),
                        DropdownMenuItem(value: 4000000, child: Text(i18n.tr('bitrate_4m'), style: TextStyle(fontSize: 13, color: colors.textMain))),
                        DropdownMenuItem(value: 5000000, child: Text(i18n.tr('bitrate_5m'), style: TextStyle(fontSize: 13, color: colors.textMain))),
                        DropdownMenuItem(value: 6000000, child: Text(i18n.tr('bitrate_6m'), style: TextStyle(fontSize: 13, color: colors.textMain))),
                        DropdownMenuItem(value: 8000000, child: Text(i18n.tr('bitrate_8m'), style: TextStyle(fontSize: 13, color: colors.textMain))),
                        DropdownMenuItem(value: 12000000, child: Text(i18n.tr('bitrate_12m'), style: TextStyle(fontSize: 13, color: colors.textMain))),
                        DropdownMenuItem(value: 16000000, child: Text(i18n.tr('bitrate_16m'), style: TextStyle(fontSize: 13, color: colors.textMain))),
                      ],
                      onChanged: _settings.audioOnly
                          ? null
                          : (v) {
                              if (v != null) {
                                _updateSettings(
                                  _settings.copyWith(videoBitrateBps: v),
                                  preset: ScenarioPreset.custom,
                                );
                                setSheetState(() {});
                              }
                            },
                    ),
                  ),
                  ListTile(
                    enabled: !_settings.audioOnly,
                    leading: Icon(Icons.cameraswitch_outlined, color: colors.textMuted),
                    title: Text(
                      i18n.tr('camera_lens'),
                      style: TextStyle(fontSize: 13.5, color: colors.textMain),
                    ),
                    trailing: DropdownButton<String>(
                      value: _settings.cameraLens,
                      dropdownColor: colors.surfaceElevated,
                      underline: const SizedBox.shrink(),
                      items: [
                        DropdownMenuItem(
                          value: 'back_main',
                          child: Text(i18n.tr('lens_back_main'), style: TextStyle(fontSize: 13, color: colors.textMain)),
                        ),
                        DropdownMenuItem(
                          value: 'back_ultrawide',
                          child: Text(i18n.tr('lens_back_ultrawide'), style: TextStyle(fontSize: 13, color: colors.textMain)),
                        ),
                        DropdownMenuItem(
                          value: 'front',
                          child: Text(i18n.tr('lens_front'), style: TextStyle(fontSize: 13, color: colors.textMain)),
                        ),
                      ],
                      onChanged: _settings.audioOnly
                          ? null
                          : (v) {
                              if (v != null) {
                                _updateSettings(_settings.copyWith(cameraLens: v));
                                setSheetState(() {});
                              }
                            },
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  /// Menu 4: Encryption & Zero-Trust
  void _openSecurityMenuSheet(AppLocalizations i18n) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final colors = AppThemeColors.of(ctx);
          final peers = widget.cryptoService.trustedPeers;
          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
                    child: Text(
                      i18n.tr('menu_security'),
                      style: KoeStreamTheme.heading(context: ctx, fontSize: 15),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: Text(
                      '${i18n.tr("security_fingerprint")}: $_publicKeyFingerprint',
                      style: KoeStreamTheme.mono(
                        context: ctx,
                        fontSize: 11,
                        color: colors.textMuted,
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  SwitchListTile(
                    secondary: Icon(Icons.enhanced_encryption_outlined, color: colors.textMuted),
                    title: Text(
                      i18n.tr('security_e2ee_toggle'),
                      style: TextStyle(fontSize: 13.5, color: colors.textMain),
                    ),
                    value: _settings.encryptStreamE2E,
                    onChanged: (v) {
                      _updateSettings(_settings.copyWith(encryptStreamE2E: v));
                      setSheetState(() {});
                    },
                  ),
                  SwitchListTile(
                    secondary: Icon(Icons.verified_user_outlined, color: colors.textMuted),
                    title: Text(
                      i18n.tr('security_require_pairing'),
                      style: TextStyle(fontSize: 13.5, color: colors.textMain),
                    ),
                    value: _settings.requireMutualPairing,
                    onChanged: (v) {
                      _updateSettings(
                        _settings.copyWith(requireMutualPairing: v),
                      );
                      setSheetState(() {});
                    },
                  ),
                  Divider(color: colors.border),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
                    child: Text(
                      i18n.tr('trusted_pcs_title'),
                      style: KoeStreamTheme.heading(context: ctx, fontSize: 14),
                    ),
                  ),
                  if (peers.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 12,
                      ),
                      child: Text(
                        i18n.tr('trusted_pcs_empty'),
                        style: TextStyle(fontSize: 12.5, color: colors.textMuted),
                      ),
                    )
                  else
                    ...peers.map(
                      (peer) => ListTile(
                        leading: Icon(
                          Icons.computer,
                          color: colors.pulseGreen,
                        ),
                        title: Text(
                          peer.computerName,
                          style: TextStyle(color: colors.textMain, fontSize: 13.5),
                        ),
                        subtitle: Text(
                          peer.fingerprint,
                          style: KoeStreamTheme.mono(context: ctx, fontSize: 10.5, color: colors.textMuted),
                        ),
                        trailing: TextButton(
                          onPressed: () {
                            setState(() {
                              widget.cryptoService.revokeTrustedPeer(peer.peerId);
                              widget.discoveryService.syncTrustedPeersOnMobile(
                                widget.cryptoService.trustedPeers
                                    .map((p) => p.peerId),
                                widget.cryptoService.authorizedQrCodes,
                              );
                            });
                            setSheetState(() {});
                          },
                          child: Text(
                            i18n.tr('revoke_access'),
                            style: TextStyle(color: colors.coralRed, fontSize: 12.5),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  /// Dedicated Language Menu Sheet (Extensible for future languages in 1 tap)
  void _openLanguageMenuSheet(AppLocalizations i18n) {
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      builder: (ctx) {
        final colors = AppThemeColors.of(ctx, customAccent: widget.prefsController.accentColor);
        final currentCode = widget.prefsController.overrideLocale?.languageCode ?? 'auto';

        final options = [
          {'code': 'auto', 'name': i18n.tr('lang_auto'), 'flag': '🌐'},
          {'code': 'es', 'name': i18n.tr('lang_es'), 'flag': '🇪🇸'},
          {'code': 'en', 'name': i18n.tr('lang_en'), 'flag': '🇬🇧'},
        ];

        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
                  child: Row(
                    children: [
                      Icon(Icons.language_outlined, size: 18, color: colors.pulseGreen),
                      const SizedBox(width: 8),
                      Text(
                        i18n.tr('language_label'),
                        style: KoeStreamTheme.heading(context: ctx, fontSize: 16),
                      ),
                    ],
                  ),
                ),
                Divider(color: colors.border, height: 1),
                ...options.map((opt) {
                  final isSelected = currentCode == opt['code'];
                  return RadioListTile<String>(
                    value: opt['code']!,
                    groupValue: currentCode,
                    activeColor: colors.pulseGreen,
                    secondary: Text(opt['flag']!, style: const TextStyle(fontSize: 20)),
                    title: Text(
                      opt['name']!,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: isSelected ? KoeStreamTheme.weightW590 : KoeStreamTheme.weightRegular,
                        color: isSelected ? colors.textMain : colors.textBody,
                      ),
                    ),
                    onChanged: (code) {
                      if (code != null) {
                        widget.prefsController.setLanguage(code);
                        Navigator.pop(ctx);
                      }
                    },
                  );
                }),
              ],
            ),
          ),
        );
      },
    );
  }

  /// Appearance Menu Sheet (Studio Theme & Primary Icon Color)
  void _openAppearanceMenuSheet(AppLocalizations i18n) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final colors = AppThemeColors.of(ctx, customAccent: widget.prefsController.accentColor);
          final isDark = Theme.of(ctx).brightness == Brightness.dark;

          final studioColors = [
            const Color(0xFF27A644), // Pulse Green
            const Color(0xFFE4F222), // Acid Lime
            const Color(0xFF02B8CC), // Signal Teal
            const Color(0xFF6366F1), // Iris Violet
            const Color(0xFFF59E0B), // Amber
            const Color(0xFFEB5757), // Coral Red
            const Color(0xFF3B82F6), // Electric Blue
          ];

          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
                    child: Row(
                      children: [
                        Icon(Icons.palette_outlined, size: 18, color: colors.pulseGreen),
                        const SizedBox(width: 8),
                        Text(
                          i18n.tr('menu_appearance'),
                          style: KoeStreamTheme.heading(context: ctx, fontSize: 16),
                        ),
                      ],
                    ),
                  ),
                  Divider(color: colors.border, height: 1),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 14, 20, 8),
                    child: Text(
                      i18n.tr('theme_label'),
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: KoeStreamTheme.weightW510,
                        color: colors.textMuted,
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: Container(
                      padding: const EdgeInsets.all(4),
                      decoration: BoxDecoration(
                        color: colors.surface,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: colors.border, width: 1),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: InkWell(
                              borderRadius: BorderRadius.circular(6),
                              onTap: () {
                                if (isDark) {
                                  widget.prefsController.setThemeMode(ThemeMode.light);
                                  setSheetState(() {});
                                }
                              },
                              child: Container(
                                padding: const EdgeInsets.symmetric(vertical: 8),
                                decoration: BoxDecoration(
                                  color: !isDark ? colors.surfaceHighlight : Colors.transparent,
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Icon(
                                      Icons.light_mode_outlined,
                                      size: 16,
                                      color: !isDark ? colors.pulseGreen : colors.textMuted,
                                    ),
                                    const SizedBox(width: 6),
                                    Text(
                                      i18n.tr('theme_light'),
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: !isDark ? KoeStreamTheme.weightW590 : KoeStreamTheme.weightRegular,
                                        color: !isDark ? colors.textMain : colors.textBody,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          Expanded(
                            child: InkWell(
                              borderRadius: BorderRadius.circular(6),
                              onTap: () {
                                if (!isDark) {
                                  widget.prefsController.setThemeMode(ThemeMode.dark);
                                  setSheetState(() {});
                                }
                              },
                              child: Container(
                                padding: const EdgeInsets.symmetric(vertical: 8),
                                decoration: BoxDecoration(
                                  color: isDark ? colors.surfaceHighlight : Colors.transparent,
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Icon(
                                      Icons.dark_mode_outlined,
                                      size: 16,
                                      color: isDark ? colors.pulseGreen : colors.textMuted,
                                    ),
                                    const SizedBox(width: 6),
                                    Text(
                                      i18n.tr('theme_dark'),
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: isDark ? KoeStreamTheme.weightW590 : KoeStreamTheme.weightRegular,
                                        color: isDark ? colors.textMain : colors.textBody,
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
                  ),
                  const SizedBox(height: 18),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
                    child: Text(
                      i18n.tr('accent_color_label'),
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: KoeStreamTheme.weightW510,
                        color: colors.textMuted,
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: studioColors.map((c) {
                        final isSelected = widget.prefsController.accentColor.value == c.value;
                        final isLightColor = c == const Color(0xFFE4F222);
                        return GestureDetector(
                          onTap: () {
                            widget.prefsController.setAccentColor(c);
                            setSheetState(() {});
                          },
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 150),
                            width: 38,
                            height: 38,
                            decoration: BoxDecoration(
                              color: c,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: isSelected
                                    ? (isDark ? Colors.white : Colors.black87)
                                    : colors.border,
                                width: isSelected ? 2.5 : 1,
                              ),
                              boxShadow: isSelected
                                  ? [
                                      BoxShadow(
                                        color: c.withOpacity(0.4),
                                        blurRadius: 8,
                                        spreadRadius: 1,
                                      ),
                                    ]
                                  : null,
                            ),
                            child: isSelected
                                ? Icon(
                                    Icons.check,
                                    size: 18,
                                    color: isLightColor ? Colors.black87 : Colors.white,
                                  )
                                : null,
                          ),
                        );
                      }).toList(),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  /// Linear Pairing Request Dialog
  Future<void> _handleIncomingPairingRequest(IncomingPairingRequest req) async {
    if (!mounted) return;
    if (_isPairingDialogShowing) return;
    _isPairingDialogShowing = true;

    if (_isOledCurtainActive) {
      _setOledCurtain(false);
    }

    final isKnownTrusted = widget.cryptoService.trustedPeers.any(
      (p) =>
          p.peerId == req.peerId ||
          (req.publicKeyHex.isNotEmpty && p.publicKeyHex == req.publicKeyHex),
    );

    try {
      HapticFeedback.heavyImpact();
      final i18n = AppLocalizations.of(context);
      final colors = AppThemeColors.of(context);
      final pinCtrl = TextEditingController();

      final result = await showDialog<dynamic>(
        context: context,
        barrierDismissible: true,
        builder: (ctx) {
          final colors = AppThemeColors.of(ctx);
          return AlertDialog(
            backgroundColor: colors.surface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: colors.border, width: 1),
            ),
            title: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(6),
                  decoration: BoxDecoration(
                    color: colors.surfaceElevated,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: colors.border, width: 1),
                  ),
                  child: Icon(
                    Icons.phonelink_ring_rounded,
                    color: colors.primaryAccent,
                    size: 20,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        i18n.tr('auto_pair_dialog_title'),
                        style: KoeStreamTheme.heading(context: ctx, fontSize: 16),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        req.computerName.isNotEmpty
                            ? req.computerName
                            : req.remoteAddress,
                        style: KoeStreamTheme.mono(
                          context: ctx,
                          fontSize: 11,
                          color: colors.textMuted,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
              ],
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    i18n.tr('auto_pair_dialog_prompt'),
                    style: TextStyle(
                      fontSize: 12.5,
                      color: colors.textMuted,
                      height: 1.4,
                    ),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: pinCtrl,
                    autofocus: !isKnownTrusted,
                    keyboardType: TextInputType.number,
                    maxLength: 6,
                    textAlign: TextAlign.center,
                    style: KoeStreamTheme.mono(
                      context: ctx,
                      fontSize: 26,
                      fontWeight: KoeStreamTheme.weightW590,
                      letterSpacing: 4,
                      color: colors.textMain,
                    ),
                    decoration: InputDecoration(
                      labelText: i18n.tr('pin_label'),
                      hintText: '839201',
                      counterText: '',
                      prefixIcon: Icon(Icons.pin, color: colors.textMuted, size: 18),
                    ),
                    onSubmitted: (val) {
                      final clean = val.trim();
                      if (clean.length == 6) {
                        Navigator.pop(ctx, clean);
                      }
                    },
                  ),
                  const SizedBox(height: 14),
                  LinearGhostButton(
                    onPressed: () {
                      Navigator.pop(ctx, 'SCAN_QR');
                    },
                    icon: const Icon(Icons.qr_code_scanner, size: 18),
                    label: i18n.tr('scan_pc_qr'),
                  ),
                ],
              ),
            ),
            actions: [
              LinearGhostButton(
                onPressed: () => Navigator.pop(ctx, 'CANCEL'),
                label: i18n.tr('cancel_btn'),
              ),
              if (isKnownTrusted)
                LinearPrimaryButton(
                  onPressed: () => Navigator.pop(ctx, 'ALLOW_TRUSTED'),
                  icon: const Icon(Icons.check_circle_outline, size: 16),
                  label: i18n.tr('allow_connection_btn'),
                ),
              ValueListenableBuilder<TextEditingValue>(
                valueListenable: pinCtrl,
                builder: (context, val, _) {
                  final isPinComplete = val.text.trim().length == 6;
                  return LinearPrimaryButton(
                    onPressed: isPinComplete
                        ? () => Navigator.pop(ctx, val.text.trim())
                        : null,
                    icon: const Icon(Icons.link, size: 16),
                    label: i18n.tr('auto_pair_btn'),
                  );
                },
              ),
            ],
          );
        },
      );

      if (!mounted || result == null || result == 'CANCEL') return;
      if (result == 'SCAN_QR') {
        await _openCameraQrScanner();
      } else if (result == 'ALLOW_TRUSTED' || (result is String && result.length == 6)) {
        final trustedPeer = widget.cryptoService.trustedPeers
            .where((p) =>
                p.peerId == req.peerId ||
                (req.publicKeyHex.isNotEmpty && p.publicKeyHex == req.publicKeyHex))
            .firstOrNull;
        final pinCode = result == 'ALLOW_TRUSTED'
            ? ((trustedPeer?.pairingCode.isNotEmpty == true)
                ? trustedPeer!.pairingCode
                : widget.cryptoService.generateQrPairingCode())
            : (result as String);

        widget.cryptoService.authorizeQrPairingCode(pinCode);
        widget.discoveryService.authorizePairingCode(pinCode);
        if (req.publicKeyHex.isNotEmpty) {
          await widget.cryptoService.pairAndTrustPeer(
            peerId: req.peerId,
            computerName: req.computerName,
            remotePublicKeyHex: req.publicKeyHex,
            pairingCode: pinCode,
            hostIp: req.remoteAddress,
            signalingPort: req.signalingPort,
          );
          _selectedTargetPeerId ??= req.peerId;
        }
        await _ensureServerStarted();
        if (req.remoteAddress.isNotEmpty) {
          widget.discoveryService.sendReversePinAuthorization(
            remoteIp: req.remoteAddress,
            signalingPort: req.signalingPort,
            pinCode: pinCode,
            mobileDeviceId: _mobileDeviceId,
            mobileDisplayName: 'KoeStream Mobile ($_localIp)',
            mobileHostIp: _localIp,
            mobilePublicKeyHex: await widget.cryptoService.getPublicKeyHex(),
            mobileSettings: _settings,
          );
        }
        if (!mounted) return;
        setState(() {});
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '${i18n.tr("qr_paired_success")}: ${req.computerName} (#$pinCode)',
            ),
            backgroundColor: colors.pulseGreen,
          ),
        );
      }
    } finally {
      _isPairingDialogShowing = false;
    }
  }

  /// Opens the real Android Camera QR Scanner
  Future<void> _openCameraQrScanner() async {
    final i18n = AppLocalizations.of(context);
    await widget.discoveryService.pauseLocalMediaForQrScanner();
    if (!mounted) return;
    final rawQr = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (_) => _QrCameraScannerPage(
          i18n: i18n,
          discoveryService: widget.discoveryService,
        ),
      ),
    );
    await widget.discoveryService.resumeLocalMediaAfterQrScanner();
    if (rawQr == null || rawQr.trim().isEmpty || !mounted) return;
    await _handleScannedQrCode(rawQr.trim(), i18n);
  }

  Future<void> _handleScannedQrCode(String rawQr, AppLocalizations i18n) async {
    final colors = AppThemeColors.of(context);
    final cleanPin = rawQr.trim().replaceAll('#', '').replaceAll(' ', '');
    if (RegExp(r'^\d{6}$').hasMatch(cleanPin)) {
      HapticFeedback.mediumImpact();
      widget.cryptoService.authorizeQrPairingCode(cleanPin);
      widget.discoveryService.authorizePairingCode(cleanPin);
      await _ensureServerStarted();
      if (!mounted) return;
      setState(() {});
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '${i18n.tr("pairing_code_authorized")}: #$cleanPin',
          ),
          backgroundColor: colors.pulseGreen,
        ),
      );
      return;
    }

    final payload = QrPairingPayload.tryParse(rawQr);
    if (payload == null) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(i18n.tr('qr_invalid_code')),
          backgroundColor: colors.coralRed,
        ),
      );
      return;
    }

    HapticFeedback.mediumImpact();
    final primaryPcIp = payload.localIps.isNotEmpty ? payload.localIps.first : '';
    await widget.cryptoService.pairAndTrustPeer(
      peerId: payload.pcPeerId,
      computerName: payload.pcName,
      remotePublicKeyHex: payload.publicKeyHex,
      pairingCode: payload.otpToken,
      hostIp: primaryPcIp,
      signalingPort: payload.signalingPort,
    );
    _selectedTargetPeerId = payload.pcPeerId;
    widget.discoveryService.registerAcceptedQrPairing(payload);

    await _ensureServerStarted();

    final pubHex = await widget.cryptoService.getPublicKeyHex();
    await widget.discoveryService.sendQrReversePairing(
      qrPayload: payload,
      mobileDeviceId: _mobileDeviceId,
      mobileDisplayName: 'KoeStream Mobile ($_localIp)',
      mobileHostIp: _localIp,
      mobilePublicKeyHex: pubHex,
      mobileSettings: _settings,
    );

    if (!mounted) return;
    setState(() {});
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          '${i18n.tr("qr_paired_success")}: ${payload.pcName} (#${payload.otpToken})',
        ),
        backgroundColor: colors.pulseGreen,
      ),
    );
  }

  TrustedPeer? _resolveActiveTargetPeer() {
    final peers = widget.cryptoService.trustedPeers;
    if (peers.isEmpty) return null;
    if (_selectedTargetPeerId != null) {
      final match = peers.where((p) => p.peerId == _selectedTargetPeerId).firstOrNull;
      if (match != null) return match;
    }
    final withIp = peers.where((p) => p.hostIp.isNotEmpty).firstOrNull;
    return withIp ?? peers.first;
  }

  Future<void> _checkAndroidSharedIntent() async {
    final shared = await _fileTransferService.consumeAndroidSharedItems();
    if (!mounted) return;
    final peer = _resolveActiveTargetPeer();
    if (peer == null) return;
    final targetHost = peer.hostIp.isNotEmpty ? peer.hostIp : '127.0.0.1';
    if (shared.files.isNotEmpty) {
      await _fileTransferService.sendFilesAndDirectories(
        targetHost: targetHost,
        targetPort: peer.signalingPort,
        targetPeerId: peer.peerId,
        targetPeerName: peer.computerName,
        targetPublicKeyHex: peer.publicKeyHex,
        localPeerId: _mobileDeviceId,
        localDisplayName: 'KoeStream Mobile ($_localIp)',
        paths: shared.files,
        isStreamingActive: _connectedClients > 0,
      );
    } else if (shared.text.trim().isNotEmpty) {
      await _fileTransferService.sendClipboardText(
        targetHost: targetHost,
        targetPort: peer.signalingPort,
        targetPeerId: peer.peerId,
        targetPeerName: peer.computerName,
        targetPublicKeyHex: peer.publicKeyHex,
        localPeerId: _mobileDeviceId,
        localDisplayName: 'KoeStream Mobile ($_localIp)',
        explicitText: shared.text,
      );
    }
  }

  Future<bool> _promptIncomingTransferConfirmation(
    IncomingTransferRequest req,
  ) async {
    if (!mounted) return true;
    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context);
    final mb = (req.totalBytes / (1024 * 1024)).toStringAsFixed(2);
    final res = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: colors.surface,
        title: Text(
          i18n.tr('incoming_transfer_dialog_title'),
          style: KoeStreamTheme.heading(context: ctx, fontSize: 16),
        ),
        content: Text(
          '${req.peerName}: ${req.fileName} ($mb MB)',
          style: TextStyle(fontSize: 13, color: colors.textBody),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(
              i18n.tr('incoming_transfer_reject'),
              style: TextStyle(color: colors.coralRed),
            ),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(i18n.tr('incoming_transfer_accept')),
          ),
        ],
      ),
    );
    return res ?? false;
  }

  Widget _buildActiveTransferBanner(
    AppLocalizations i18n,
    AppThemeColors colors,
  ) {
    return ValueListenableBuilder<ActiveTransferProgress?>(
      valueListenable: _fileTransferService.activeTransfer,
      builder: (ctx, progress, _) {
        if (progress == null) return const SizedBox.shrink();
        final isSending = progress.direction == TransferDirection.sending;
        final dirLabel = isSending
            ? i18n.tr('transfer_sending_label')
            : i18n.tr('transfer_receiving_label');
        final sentMb =
            (progress.transferredBytes / (1024 * 1024)).toStringAsFixed(1);
        final totalMb =
            (progress.totalBytes / (1024 * 1024)).toStringAsFixed(1);
        final speedStr = progress.speedMbps.toStringAsFixed(1);
        final peer = _resolveActiveTargetPeer();

        return Container(
          margin: const EdgeInsets.fromLTRB(16, 10, 16, 4),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: colors.surfaceElevated,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: colors.pulseGreen.withValues(alpha: 0.45),
              width: 1,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    isSending ? Icons.upload_file : Icons.download_rounded,
                    size: 16,
                    color: colors.pulseGreen,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '$dirLabel ${progress.peerName} • ${progress.currentFileName}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: KoeStreamTheme.weightW590,
                        color: colors.textMain,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: () {
                      _fileTransferService.cancelActiveTransfer(
                        remoteHost: peer?.hostIp,
                        remotePort: peer?.signalingPort,
                      );
                    },
                    child: Text(
                      i18n.tr('transfer_cancel_btn'),
                      style: TextStyle(fontSize: 12, color: colors.coralRed),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              LinearProgressIndicator(
                value: progress.progressFraction,
                backgroundColor: colors.border,
                color: colors.pulseGreen,
                minHeight: 5,
                borderRadius: BorderRadius.circular(3),
              ),
              const SizedBox(height: 6),
              Text(
                '${progress.progressPercent}% • $sentMb / $totalMb MB • $speedStr MB/s',
                style: KoeStreamTheme.mono(
                  context: ctx,
                  fontSize: 11,
                  color: colors.textMuted,
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  /// Opens the Direct Pairing Sheet on Mobile (Scan PC QR or Enter 6-digit PIN)
  void _openDirectMobilePairingSheet(AppLocalizations i18n) {
    final pinCtrl = TextEditingController();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) {
        final colors = AppThemeColors.of(ctx);
        return SafeArea(
          child: Padding(
            padding: EdgeInsets.only(
              left: 20,
              right: 20,
              top: 4,
              bottom: MediaQuery.of(ctx).viewInsets.bottom + 20,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(Icons.qr_code_scanner, size: 18, color: colors.pulseGreen),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        i18n.tr('pair_new_pc_btn'),
                        style: KoeStreamTheme.heading(context: ctx, fontSize: 16),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  i18n.tr('pair_new_pc_subtitle'),
                  style: TextStyle(fontSize: 12.5, color: colors.textMuted),
                ),
                const SizedBox(height: 14),
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: colors.primaryAccent,
                    foregroundColor: colors.onPrimaryAccent,
                    padding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                  onPressed: () {
                    Navigator.pop(ctx);
                    _openCameraQrScanner();
                  },
                  icon: const Icon(Icons.qr_code_scanner, size: 18),
                  label: Text(i18n.tr('scan_pc_qr')),
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: pinCtrl,
                  keyboardType: TextInputType.number,
                  maxLength: 6,
                  style: KoeStreamTheme.mono(
                    context: ctx,
                    fontSize: 16,
                    color: colors.textMain,
                  ),
                  decoration: InputDecoration(
                    labelText: i18n.tr('enter_pairing_code_hint'),
                    counterText: '',
                    border: const OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: () {
                    final code = pinCtrl.text.trim();
                    if (code.isEmpty) return;
                    Navigator.pop(ctx);
                    _handleScannedQrCode(code, i18n);
                  },
                  icon: const Icon(Icons.check_circle_outline, size: 16),
                  label: Text(i18n.tr('authorize_code_btn')),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// Opens the Paired Devices Sheet on Mobile (List trusted PCs, send files/clipboard, revoke)
  void _openPairedDevicesSheet(AppLocalizations i18n) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final colors = AppThemeColors.of(ctx);
          final peers = widget.cryptoService.trustedPeers;
          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 18),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Icon(Icons.devices_other_outlined, size: 18, color: colors.pulseGreen),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '${i18n.tr("paired_devices_btn")} (${peers.length})',
                          style: KoeStreamTheme.heading(context: ctx, fontSize: 16),
                        ),
                      ),
                      TextButton.icon(
                        onPressed: () {
                          Navigator.pop(ctx);
                          _openDirectMobilePairingSheet(i18n);
                        },
                        icon: const Icon(Icons.add_link, size: 16),
                        label: Text(i18n.tr('pair_new_pc_btn')),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  if (peers.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      child: Text(
                        i18n.tr('trusted_pcs_empty'),
                        style: TextStyle(fontSize: 13, color: colors.textMuted),
                      ),
                    )
                  else
                    ...peers.map((peer) {
                      final isSelected =
                          (_selectedTargetPeerId ?? peers.first.peerId) == peer.peerId;
                      return Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: colors.surfaceElevated,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: isSelected ? colors.pulseGreen : colors.border,
                            width: 1,
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(Icons.computer, size: 18, color: colors.pulseGreen),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    peer.computerName,
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: KoeStreamTheme.weightW590,
                                      color: colors.textMain,
                                    ),
                                  ),
                                ),
                                TextButton(
                                  onPressed: () {
                                    setState(() {
                                      widget.cryptoService.revokeTrustedPeer(peer.peerId);
                                      widget.discoveryService.syncTrustedPeersOnMobile(
                                        widget.cryptoService.trustedPeers.map((p) => p.peerId),
                                        widget.cryptoService.authorizedQrCodes,
                                      );
                                    });
                                    setSheetState(() {});
                                  },
                                  child: Text(
                                    i18n.tr('revoke_access'),
                                    style: TextStyle(fontSize: 12, color: colors.coralRed),
                                  ),
                                ),
                              ],
                            ),
                            Text(
                              '${peer.fingerprint}${peer.hostIp.isNotEmpty ? " • ${peer.hostIp}:${peer.signalingPort}" : ""}',
                              style: KoeStreamTheme.mono(
                                context: ctx,
                                fontSize: 11,
                                color: colors.textMuted,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 8,
                              runSpacing: 6,
                              children: [
                                OutlinedButton.icon(
                                  onPressed: () {
                                    setState(() => _selectedTargetPeerId = peer.peerId);
                                    Navigator.pop(ctx);
                                    _pickAndSendFilesFromMobile(peer, i18n);
                                  },
                                  icon: const Icon(Icons.upload_file, size: 15),
                                  label: Text(i18n.tr('pick_files_btn')),
                                ),
                                OutlinedButton.icon(
                                  onPressed: () {
                                    setState(() => _selectedTargetPeerId = peer.peerId);
                                    Navigator.pop(ctx);
                                    _sendClipboardFromMobile(peer, i18n);
                                  },
                                  icon: const Icon(Icons.content_paste_go, size: 15),
                                  label: Text(i18n.tr('send_clipboard_btn')),
                                ),
                              ],
                            ),
                          ],
                        ),
                      );
                    }),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  /// Opens the Bidirectional File & Clipboard Share Sheet on Mobile
  void _openFileShareSheet(AppLocalizations i18n) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final colors = AppThemeColors.of(ctx);
          final peers = widget.cryptoService.trustedPeers;
          final targetPeer = _resolveActiveTargetPeer();

          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 18),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Icon(Icons.folder_shared_outlined, size: 18, color: colors.pulseGreen),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          i18n.tr('file_share_title'),
                          style: KoeStreamTheme.heading(context: ctx, fontSize: 16),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    i18n.tr('file_share_subtitle'),
                    style: TextStyle(fontSize: 12, color: colors.textMuted),
                  ),
                  const SizedBox(height: 12),
                  if (peers.isEmpty) ...[
                    Text(
                      i18n.tr('file_share_no_paired_target'),
                      style: TextStyle(fontSize: 12.5, color: colors.coralRed),
                    ),
                    const SizedBox(height: 10),
                    FilledButton.icon(
                      onPressed: () {
                        Navigator.pop(ctx);
                        _openDirectMobilePairingSheet(i18n);
                      },
                      icon: const Icon(Icons.qr_code_scanner, size: 16),
                      label: Text(i18n.tr('pair_new_pc_btn')),
                    ),
                  ] else ...[
                    DropdownButtonFormField<String>(
                      value: targetPeer?.peerId,
                      decoration: InputDecoration(
                        labelText: i18n.tr('file_share_target_device'),
                        border: const OutlineInputBorder(),
                        isDense: true,
                      ),
                      items: peers
                          .map((p) => DropdownMenuItem<String>(
                                value: p.peerId,
                                child: Text(p.computerName),
                              ))
                          .toList(),
                      onChanged: (val) {
                        setState(() => _selectedTargetPeerId = val);
                        setSheetState(() {});
                      },
                    ),
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: colors.primaryAccent,
                        foregroundColor: colors.onPrimaryAccent,
                        padding: const EdgeInsets.symmetric(vertical: 12),
                      ),
                      onPressed: targetPeer == null
                          ? null
                          : () {
                              Navigator.pop(ctx);
                              _pickAndSendFilesFromMobile(targetPeer, i18n);
                            },
                      icon: const Icon(Icons.upload_file, size: 18),
                      label: Text(i18n.tr('pick_files_btn')),
                    ),
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      onPressed: targetPeer == null
                          ? null
                          : () {
                              Navigator.pop(ctx);
                              _pickAndSendFolderFromMobile(targetPeer, i18n);
                            },
                      icon: const Icon(Icons.create_new_folder_outlined, size: 18),
                      label: Text(i18n.tr('pick_folder_btn')),
                    ),
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      onPressed: targetPeer == null
                          ? null
                          : () {
                              Navigator.pop(ctx);
                              _sendClipboardFromMobile(targetPeer, i18n);
                            },
                      icon: const Icon(Icons.content_paste_go, size: 18),
                      label: Text(i18n.tr('send_clipboard_btn')),
                    ),
                  ],
                  const SizedBox(height: 8),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      i18n.tr('confirm_before_receiving_toggle'),
                      style: TextStyle(fontSize: 12.5, color: colors.textMain),
                    ),
                    value: _fileTransferService.requireConfirmationBeforeReceiving,
                    onChanged: (v) {
                      setState(() {
                        _fileTransferService.requireConfirmationBeforeReceiving = v;
                      });
                      setSheetState(() {});
                    },
                  ),
                  TextButton.icon(
                    onPressed: () {
                      Navigator.pop(ctx);
                      _fileTransferService.openDownloadsFolder();
                    },
                    icon: const Icon(Icons.folder_open, size: 16),
                    label: Text(i18n.tr('open_downloads_btn')),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _pickAndSendFilesFromMobile(
    TrustedPeer targetPeer,
    AppLocalizations i18n,
  ) async {
    final paths = await _fileTransferService.pickFilesNative();
    if (paths.isEmpty) return;
    final targetHost =
        targetPeer.hostIp.isNotEmpty ? targetPeer.hostIp : '127.0.0.1';
    await _fileTransferService.sendFilesAndDirectories(
      targetHost: targetHost,
      targetPort: targetPeer.signalingPort,
      targetPeerId: targetPeer.peerId,
      targetPeerName: targetPeer.computerName,
      targetPublicKeyHex: targetPeer.publicKeyHex,
      localPeerId: _mobileDeviceId,
      localDisplayName: 'KoeStream Mobile ($_localIp)',
      paths: paths,
      isStreamingActive: _connectedClients > 0,
    );
  }

  Future<void> _pickAndSendFolderFromMobile(
    TrustedPeer targetPeer,
    AppLocalizations i18n,
  ) async {
    final dirPath = await _fileTransferService.pickDirectoryNative();
    if (dirPath == null || dirPath.isEmpty) return;
    final targetHost =
        targetPeer.hostIp.isNotEmpty ? targetPeer.hostIp : '127.0.0.1';
    await _fileTransferService.sendFilesAndDirectories(
      targetHost: targetHost,
      targetPort: targetPeer.signalingPort,
      targetPeerId: targetPeer.peerId,
      targetPeerName: targetPeer.computerName,
      targetPublicKeyHex: targetPeer.publicKeyHex,
      localPeerId: _mobileDeviceId,
      localDisplayName: 'KoeStream Mobile ($_localIp)',
      paths: [dirPath],
      isStreamingActive: _connectedClients > 0,
    );
  }

  Future<void> _sendClipboardFromMobile(
    TrustedPeer targetPeer,
    AppLocalizations i18n,
  ) async {
    final colors = AppThemeColors.of(context);
    final targetHost =
        targetPeer.hostIp.isNotEmpty ? targetPeer.hostIp : '127.0.0.1';
    final ok = await _fileTransferService.sendClipboardText(
      targetHost: targetHost,
      targetPort: targetPeer.signalingPort,
      targetPeerId: targetPeer.peerId,
      targetPeerName: targetPeer.computerName,
      targetPublicKeyHex: targetPeer.publicKeyHex,
      localPeerId: _mobileDeviceId,
      localDisplayName: 'KoeStream Mobile ($_localIp)',
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          ok
              ? '${i18n.tr("clipboard_sent_notice")} → ${targetPeer.computerName}'
              : i18n.tr('clipboard_empty_notice'),
        ),
        backgroundColor: ok ? colors.pulseGreen : colors.coralRed,
      ),
    );
  }
}

/// Full-Screen Native Camera2 + ZXing QR Scanner with Linear viewfinder
class _QrCameraScannerPage extends StatefulWidget {
  final AppLocalizations i18n;
  final DiscoveryService discoveryService;

  const _QrCameraScannerPage({
    required this.i18n,
    required this.discoveryService,
  });

  @override
  State<_QrCameraScannerPage> createState() => _QrCameraScannerPageState();
}

class _QrCameraScannerPageState extends State<_QrCameraScannerPage> {
  int? _textureId;
  bool _torchEnabled = false;
  bool _hasPopped = false;
  StreamSubscription<String>? _qrSub;

  @override
  void initState() {
    super.initState();
    _initNativeScanner();
  }

  Future<void> _initNativeScanner() async {
    _qrSub = widget.discoveryService.qrDetectedStream.listen(_onQrDetected);
    final tid = await widget.discoveryService.startNativeQrScanner();
    if (mounted) {
      setState(() => _textureId = tid);
    }
  }

  @override
  void dispose() {
    _qrSub?.cancel();
    widget.discoveryService.stopNativeQrScanner();
    super.dispose();
  }

  void _onQrDetected(String raw) {
    if (_hasPopped) return;
    if (raw.startsWith('koestream://pair') ||
        RegExp(r'^\d{6}$').hasMatch(raw.trim())) {
      _hasPopped = true;
      if (mounted) {
        Navigator.of(context).pop(raw);
      }
    }
  }

  void _showManualCodeDialog() {
    final ctrl = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) {
        final colors = AppThemeColors.of(ctx);
        return AlertDialog(
          backgroundColor: colors.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: colors.border, width: 1),
          ),
          title: Text(
            widget.i18n.tr('manual_pairing_code_dialog_title'),
            style: KoeStreamTheme.heading(context: ctx, fontSize: 15),
          ),
          content: TextField(
            controller: ctrl,
            autofocus: true,
            keyboardType: TextInputType.number,
            style: KoeStreamTheme.mono(context: ctx, fontSize: 22, color: colors.textMain),
            textAlign: TextAlign.center,
            decoration: InputDecoration(
              hintText: '839201',
              helperText: widget.i18n.tr('manual_pairing_code_dialog_hint'),
              helperStyle: TextStyle(fontSize: 11, color: colors.textMuted),
            ),
          ),
          actions: [
            LinearGhostButton(
              onPressed: () => Navigator.pop(ctx),
              label: 'Cancelar',
            ),
            LinearPrimaryButton(
              onPressed: () {
                final text = ctrl.text.trim();
                Navigator.pop(ctx);
                if (text.isNotEmpty && !_hasPopped) {
                  _hasPopped = true;
                  Navigator.of(context).pop(text);
                }
              },
              label: 'OK',
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = AppThemeColors.of(context);
    return Scaffold(
      backgroundColor: colors.oledBlack,
      appBar: AppBar(
        backgroundColor: colors.oledBlack,
        foregroundColor: Colors.white,
        title: Text(
          widget.i18n.tr('qr_scanner_title'),
          style: KoeStreamTheme.heading(context: context, fontSize: 16, color: Colors.white),
        ),
        actions: [
          IconButton(
            tooltip: widget.i18n.tr('torch_flash'),
            icon: Icon(
              _torchEnabled ? Icons.flash_on : Icons.flash_off_outlined,
              color: _torchEnabled ? colors.primaryAccent : Colors.white70,
            ),
            onPressed: () async {
              final next =
                  await widget.discoveryService.toggleNativeScannerTorch();
              if (mounted) setState(() => _torchEnabled = next);
            },
          ),
          IconButton(
            tooltip: widget.i18n.tr('camera_lens'),
            icon: const Icon(Icons.cameraswitch_outlined, color: Colors.white70),
            onPressed: () => widget.discoveryService.switchNativeScannerCamera(),
          ),
        ],
      ),
      body: Stack(
        fit: StackFit.expand,
        children: [
          if (_textureId != null)
            FittedBox(
              fit: BoxFit.cover,
              child: SizedBox(
                width: 480,
                height: 640,
                child: Texture(textureId: _textureId!),
              ),
            )
          else
            const Center(
              child: CircularProgressIndicator(),
            ),
          // Precision Viewfinder Frame Overlay (Acid Lime hairline edge)
          Center(
            child: Container(
              width: 250,
              height: 250,
              decoration: BoxDecoration(
                border: Border.all(color: colors.primaryAccent, width: 2),
                borderRadius: BorderRadius.circular(12),
              ),
            ),
          ),
          Positioned(
            left: 24,
            right: 24,
            bottom: 32,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                  decoration: BoxDecoration(
                    color: Colors.black87,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: Colors.white24, width: 1),
                  ),
                  child: Text(
                    widget.i18n.tr('qr_scanner_hint'),
                    style: const TextStyle(color: Colors.white, fontSize: 12.5),
                    textAlign: TextAlign.center,
                  ),
                ),
                const SizedBox(height: 12),
                LinearGhostButton(
                  textColor: Colors.white,
                  borderColor: Colors.white30,
                  onPressed: _showManualCodeDialog,
                  icon: const Icon(Icons.keyboard, size: 16, color: Colors.white),
                  label: widget.i18n.tr('qr_manual_input'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

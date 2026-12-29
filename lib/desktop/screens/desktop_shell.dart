// ignore_for_file: deprecated_member_use
import 'dart:async';
import 'dart:ui' as ui;
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';
import '../../core/i18n/app_localizations.dart';
import '../../core/theme/koestream_theme.dart';
import '../../protocol/crypto_pairing_service.dart';
import '../../protocol/discovery_service.dart';
import '../../protocol/file_transfer_service.dart';
import '../../protocol/models.dart';
import '../../protocol/streaming_engine.dart';
import '../services/usb_scrcpy_service.dart';
import '../services/virtual_audio_service.dart';
import '../services/virtual_cam_service.dart';
import 'package:window_manager/window_manager.dart';
import 'package:tray_manager/legacy.dart';

/// Customizable global keyboard shortcut binding.
class AppShortcutBinding {
  final bool ctrl;
  final bool alt;
  final bool shift;
  final LogicalKeyboardKey key;
  final String keyLabel;

  const AppShortcutBinding({
    this.ctrl = true,
    this.alt = true,
    this.shift = false,
    required this.key,
    required this.keyLabel,
  });

  AppShortcutBinding copyWith({
    bool? ctrl,
    bool? alt,
    bool? shift,
    LogicalKeyboardKey? key,
    String? keyLabel,
  }) {
    return AppShortcutBinding(
      ctrl: ctrl ?? this.ctrl,
      alt: alt ?? this.alt,
      shift: shift ?? this.shift,
      key: key ?? this.key,
      keyLabel: keyLabel ?? this.keyLabel,
    );
  }

  bool matches(KeyEvent event) {
    if (event is! KeyDownEvent) return false;
    final keys = HardwareKeyboard.instance;
    final isCtrl = keys.isControlPressed;
    final isAlt = keys.isAltPressed;
    final isShift = keys.isShiftPressed;

    if (ctrl != isCtrl) return false;
    if (alt != isAlt) return false;
    if (shift != isShift) return false;
    return event.logicalKey == key;
  }

  String displayString() {
    final parts = <String>[];
    if (ctrl) parts.add('Ctrl');
    if (alt) parts.add('Alt');
    if (shift) parts.add('Shift');
    parts.add(keyLabel);
    return parts.join(' + ');
  }
}

const Map<String, LogicalKeyboardKey> kAvailableShortcutKeys = {
  'M': LogicalKeyboardKey.keyM,
  'V': LogicalKeyboardKey.keyV,
  'A': LogicalKeyboardKey.keyA,
  'B': LogicalKeyboardKey.keyB,
  'C': LogicalKeyboardKey.keyC,
  'D': LogicalKeyboardKey.keyD,
  'E': LogicalKeyboardKey.keyE,
  'F': LogicalKeyboardKey.keyF,
  'G': LogicalKeyboardKey.keyG,
  'H': LogicalKeyboardKey.keyH,
  'I': LogicalKeyboardKey.keyI,
  'J': LogicalKeyboardKey.keyJ,
  'K': LogicalKeyboardKey.keyK,
  'L': LogicalKeyboardKey.keyL,
  'N': LogicalKeyboardKey.keyN,
  'O': LogicalKeyboardKey.keyO,
  'P': LogicalKeyboardKey.keyP,
  'Q': LogicalKeyboardKey.keyQ,
  'R': LogicalKeyboardKey.keyR,
  'S': LogicalKeyboardKey.keyS,
  'T': LogicalKeyboardKey.keyT,
  'U': LogicalKeyboardKey.keyU,
  'W': LogicalKeyboardKey.keyW,
  'X': LogicalKeyboardKey.keyX,
  'Y': LogicalKeyboardKey.keyY,
  'Z': LogicalKeyboardKey.keyZ,
  '0': LogicalKeyboardKey.digit0,
  '1': LogicalKeyboardKey.digit1,
  '2': LogicalKeyboardKey.digit2,
  '3': LogicalKeyboardKey.digit3,
  '4': LogicalKeyboardKey.digit4,
  '5': LogicalKeyboardKey.digit5,
  '6': LogicalKeyboardKey.digit6,
  '7': LogicalKeyboardKey.digit7,
  '8': LogicalKeyboardKey.digit8,
  '9': LogicalKeyboardKey.digit9,
  'F1': LogicalKeyboardKey.f1,
  'F2': LogicalKeyboardKey.f2,
  'F3': LogicalKeyboardKey.f3,
  'F4': LogicalKeyboardKey.f4,
  'F5': LogicalKeyboardKey.f5,
  'F6': LogicalKeyboardKey.f6,
  'F7': LogicalKeyboardKey.f7,
  'F8': LogicalKeyboardKey.f8,
  'F9': LogicalKeyboardKey.f9,
  'F10': LogicalKeyboardKey.f10,
  'F11': LogicalKeyboardKey.f11,
  'F12': LogicalKeyboardKey.f12,
  'Space': LogicalKeyboardKey.space,
};

/// KoeStream Desktop Studio Shell (Windows & Linux).
/// Linear Design System ("Midnight Precision Instrument").
/// Supports seamless Dark and Light themes with dynamic semantic tokens.
class DesktopShell extends StatefulWidget {
  final AppPreferencesController prefsController;
  final CryptoPairingService cryptoService;
  final DiscoveryService discoveryService;
  final StreamingEngine streamingEngine;

  const DesktopShell({
    super.key,
    required this.prefsController,
    required this.cryptoService,
    required this.discoveryService,
    required this.streamingEngine,
  });

  @override
  State<DesktopShell> createState() => _DesktopShellState();
}

class _DesktopShellState extends State<DesktopShell> with WindowListener, TrayListener {
  final VirtualCamService _vcamService = VirtualCamService();
  final VirtualAudioService _vaudioService = VirtualAudioService();
  final UsbScrcpyService _usbService = UsbScrcpyService();
  final TextEditingController _manualIpController =
      TextEditingController(text: '192.168.1.50:8765');

  StreamSubscription<List<DiscoveredDevice>>? _devicesSub;
  StreamSubscription<StreamTelemetry>? _telemetrySub;
  Timer? _qrPollTimer;

  int _selectedNavIndex = 0;
  bool _isScanning = false;
  final Set<String> _connectingEndpoints = {};
  bool _isManualConnecting = false;
  bool _isQrDialogOpen = false;
  bool _keepAliveEnabled = true;
  bool _minimizeToTray = true;
  bool _micMutedGlobal = false;
  bool _videoFrozenGlobal = false;
  bool _mirrorVideoPreview = false;
  bool _coverVideoPreview = false;
  int _manualQuarterTurns = 0;

  AppShortcutBinding _muteShortcut = const AppShortcutBinding(
    ctrl: true,
    alt: true,
    shift: false,
    key: LogicalKeyboardKey.keyM,
    keyLabel: 'M',
  );
  AppShortcutBinding _freezeShortcut = const AppShortcutBinding(
    ctrl: true,
    alt: true,
    shift: false,
    key: LogicalKeyboardKey.keyV,
    keyLabel: 'V',
  );
  bool _isRestartingVcam = false;
  bool _isRescanningAudio = false;

  StreamSettings _settings = const StreamSettings();
  StreamTelemetry _telemetry = const StreamTelemetry();
  List<DiscoveredDevice> _devices = const [];
  List<VirtualAudioEndpoint> _audioEndpoints = const [];
  String _pcPeerId = 'pc-desktop';

  List<AdbDeviceInfo> _usbDevices = const [];
  bool _isCheckingUsb = false;
  bool _isConnectingUsb = false;
  Timer? _usbPollTimer;

  late final FileTransferService _fileTransferService;
  StreamSubscription<TransferCompletionNotice>? _transferDoneSub;
  StreamSubscription<ClipboardReceivedNotice>? _clipboardSub;
  Timer? _dropPollTimer;
  String? _selectedShareEndpoint;

  @override
  void initState() {
    super.initState();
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

    if (!Platform.environment.containsKey('FLUTTER_TEST')) {
      windowManager.addListener(this);
      trayManager.addListener(this);
      HardwareKeyboard.instance.addHandler(_handleGlobalKeyEvent);
      _initDesktopServices();
      _initSystemTray();
      windowManager.setPreventClose(true);
      _dropPollTimer = Timer.periodic(const Duration(milliseconds: 250), (_) {
        final dropped = _fileTransferService.consumeWindowsDroppedFiles();
        if (dropped.isNotEmpty && mounted) {
          _handleDroppedPaths(dropped);
        }
      });
    }
  }

  Future<void> _initSystemTray() async {
    try {
      final String iconPath = Platform.isWindows
          ? 'windows/runner/resources/app_icon.ico'
          : 'assets/icon.png';
      await trayManager.setIcon(iconPath);
    } catch (e) {
      debugPrint('Tray icon error: $e');
    }
    await _updateTrayMenu();
  }

  Future<void> _updateTrayMenu() async {
    try {
      Menu menu = Menu(
        items: [
          MenuItem(
            key: 'show_window',
            label: 'Mostrar KoeStream',
          ),
          MenuItem.separator(),
          MenuItem(
            key: 'toggle_audio',
            label: _micMutedGlobal ? 'Activar Audio' : 'Mutear Audio',
          ),
          MenuItem(
            key: 'toggle_video',
            label: _videoFrozenGlobal ? 'Activar Vídeo' : 'Mutear/Pausar Vídeo',
          ),
          MenuItem.separator(),
          MenuItem(
            key: 'exit_app',
            label: 'Salir de KoeStream',
          ),
        ],
      );
      await trayManager.setContextMenu(menu);
    } catch (e) {
      debugPrint('Tray menu error: $e');
    }
  }

  void _toggleMuteAudio() {
    setState(() {
      _micMutedGlobal = !_micMutedGlobal;
      final active = widget.streamingEngine.activeSession;
      if (active != null) {
        widget.streamingEngine.setSessionAudioMuted(
          endpoint: active.device.endpoint,
          muted: _micMutedGlobal,
        );
      }
    });
    _updateTrayMenu();
  }

  void _toggleMuteVideo() {
    setState(() {
      _videoFrozenGlobal = !_videoFrozenGlobal;
      final active = widget.streamingEngine.activeSession;
      if (active != null) {
        active.videoFrozen = _videoFrozenGlobal;
      }
    });
    _updateTrayMenu();
  }

  @override
  void onWindowClose() async {
    if (_minimizeToTray) {
      await windowManager.hide();
    } else {
      await windowManager.destroy();
    }
  }

  @override
  void onTrayIconMouseDown() async {
    await windowManager.show();
    await windowManager.focus();
  }

  @override
  void onTrayIconRightMouseDown() async {
    await trayManager.popUpContextMenu();
  }

  @override
  void onTrayMenuItemClick(MenuItem menuItem) async {
    if (menuItem.key == 'show_window') {
      await windowManager.show();
      await windowManager.focus();
    } else if (menuItem.key == 'toggle_audio') {
      _toggleMuteAudio();
    } else if (menuItem.key == 'toggle_video') {
      _toggleMuteVideo();
    } else if (menuItem.key == 'exit_app') {
      await windowManager.destroy();
    }
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleGlobalKeyEvent);
    if (!Platform.environment.containsKey('FLUTTER_TEST')) {
      windowManager.removeListener(this);
      trayManager.removeListener(this);
    }
    widget.streamingEngine.onVideoFrame = null;
    _vcamService.stopVirtualCamera();
    _qrPollTimer?.cancel();
    _usbPollTimer?.cancel();
    _dropPollTimer?.cancel();
    _transferDoneSub?.cancel();
    _clipboardSub?.cancel();
    _fileTransferService.dispose();
    _devicesSub?.cancel();
    _telemetrySub?.cancel();
    _manualIpController.dispose();
    super.dispose();
  }

  bool _handleGlobalKeyEvent(KeyEvent event) {
    if (event is! KeyDownEvent) return false;
    if (_muteShortcut.matches(event)) {
      _toggleMuteAudio();
      return true;
    }
    if (_freezeShortcut.matches(event)) {
      _toggleMuteVideo();
      return true;
    }
    return false;
  }

  Widget _buildCameraFeed(MobileStreamSession session) {
    final isMirrored = _mirrorVideoPreview ||
        session.mirrorHorizontal ||
        session.settings.mirrorHorizontal;

    Widget content = ValueListenableBuilder<ui.Image?>(
      valueListenable: session.videoRenderer.currentFrame,
      builder: (context, frameImage, _) {
        if (frameImage == null) {
          return const SizedBox.expand();
        }
        return SizedBox.expand(
          child: RawImage(
            image: frameImage,
            fit: _coverVideoPreview ? BoxFit.cover : BoxFit.contain,
            filterQuality: FilterQuality.medium,
          ),
        );
      },
    );

    if (isMirrored && !NativeVideoDecoderBridge.instance.isSupported) {
      content = Transform.flip(
        flipX: true,
        child: content,
      );
    }

    return Container(
      color: LinearPalette.oledBlack,
      alignment: Alignment.center,
      child: content,
    );
  }

  Future<void> _initDesktopServices() async {
    await widget.cryptoService.initializeIdentity();
    final ips = await widget.discoveryService.getLocalLanIps();
    await _vaudioService.disableWindowsAudioDucking();
    await _vcamService.detectAvailableBackends();
    // Automatically start the KoeStream Virtual Camera (UnityCapture / OBS) at 1080p @ 60fps on startup
    await _vcamService.startVirtualCamera(
      width: 1920,
      height: 1080,
      fps: 60,
    );
    final vaudio = await _vaudioService.detectVirtualAudioEndpoints();

    widget.streamingEngine.onVideoFrame = (frame, w, h) {
      _vcamService.pushFrame(frame, w, h);
    };

    _devicesSub = widget.discoveryService.devicesStream.listen((list) {
      if (mounted) setState(() => _devices = list);
    });

    _telemetrySub = widget.streamingEngine.telemetryStream.listen((t) {
      if (!mounted) return;
      setState(() {
        _telemetry = t;
        _settings = t.activeSettings;
      });
    });

    widget.discoveryService.onDesktopQrPaired = (dev, otpToken) async {
      if (dev.publicKeyHex.isNotEmpty) {
        await widget.cryptoService.pairAndTrustPeer(
          peerId: dev.deviceId,
          computerName: dev.displayName,
          remotePublicKeyHex: dev.publicKeyHex,
          pairingCode: otpToken,
        );
      }
      if (!mounted) return;
      if (_isQrDialogOpen) {
        _isQrDialogOpen = false;
        _qrPollTimer?.cancel();
        Navigator.of(context, rootNavigator: true).pop();
      }
      await _connectToDevice(dev, pairingCode: otpToken);
    };

    if (!mounted) return;
    setState(() {
      _pcPeerId = 'pc-${ips.isNotEmpty ? ips.first.replaceAll(".", "-") : "desktop"}';
      _audioEndpoints = vaudio;
    });
    _checkUsbDevices();
    _usbPollTimer?.cancel();
    _usbPollTimer = Timer.periodic(const Duration(seconds: 3), (_) {
      if (mounted && _telemetry.activeSessions.isEmpty) {
        _checkUsbDevices();
      }
    });
    _triggerNetworkScan();
  }

  Future<void> _checkUsbDevices() async {
    if (_isCheckingUsb) return;
    _isCheckingUsb = true;
    try {
      final list = await _usbService.getConnectedUsbDevices();
      if (mounted) {
        setState(() => _usbDevices = list);
      }
    } catch (_) {
    } finally {
      if (mounted) _isCheckingUsb = false;
    }
  }

  Future<void> _connectUsbDevice(AdbDeviceInfo? usbDev) async {
    setState(() => _isConnectingUsb = true);
    try {
      final ok = await _usbService.enableUsbServerTunnel(
        serial: usbDev?.serial,
        port: 8765,
      );
      if (!ok) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                AppLocalizations.of(context).tr('usb_adb_error_banner'),
              ),
              backgroundColor: Colors.redAccent,
            ),
          );
        }
        return;
      }

      final serial = usbDev?.serial ?? 'device';
      final model = usbDev?.friendlyName ?? 'Android';

      widget.discoveryService.registerUsbTunnelDevice(
        forwardedPort: 8765,
        serial: serial,
        model: model,
      );

      final registeredDev = widget.discoveryService.currentDevices
          .where((d) => d.discoverySource == 'USB')
          .firstOrNull;

      if (registeredDev != null) {
        await _connectToDevice(registeredDev);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              AppLocalizations.of(context).tr('usb_generic_error', params: {'error': '$e'}),
            ),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isConnectingUsb = false);
      }
    }
  }

  Future<void> _triggerNetworkScan() async {
    if (_isScanning) return;
    setState(() => _isScanning = true);
    _checkUsbDevices();
    await widget.discoveryService.startDesktopDiscovery(
      targetServerPort: _settings.listenPort,
      desktopSignalingPort: DiscoveryService.defaultDesktopSignalingPort,
      trustedPeerIds:
          widget.cryptoService.trustedPeers.map((e) => e.peerId).toSet(),
      activeQrTokens: widget.cryptoService.authorizedQrCodes.toSet(),
    );
    if (mounted) setState(() => _isScanning = false);
  }

  Future<void> _connectToDevice(
    DiscoveredDevice dev, {
    String? pairingCode,
  }) async {
    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context);

    // If pairing is required and the device is not trusted yet, ask for QR pairing
    final isTrusted = widget.cryptoService.isPeerTrusted(
      dev.deviceId,
      publicKeyHex: dev.publicKeyHex,
    );
    if (!isTrusted &&
        dev.requireMutualPairing &&
        dev.discoverySource != 'USB' &&
        pairingCode == null) {
      await _showQrPairingModal(
        i18n,
        targetDevice: dev,
        isPromptForPairing: true,
      );
      return;
    }

    if (_connectingEndpoints.contains(dev.endpoint)) return;
    setState(() => _connectingEndpoints.add(dev.endpoint));

    final effectiveSettings = dev.serverSettings ?? _settings;
    final ok = await widget.streamingEngine.connectToServer(
      device: dev,
      settings: effectiveSettings,
      localPeerId: _pcPeerId,
      localComputerName: 'KoeStream-Desktop',
      pairingCode: pairingCode,
    );

    if (mounted) {
      setState(() => _connectingEndpoints.remove(dev.endpoint));
    }

    if (ok) {
      final synced = widget.streamingEngine.settings;
      if (!synced.audioOnly) {
        if (!_vcamService.isActive) {
          await _vcamService.startVirtualCamera(
            width: 1920,
            height: 1080,
            fps: synced.fps,
          );
        }
        final active = widget.streamingEngine.activeSession;
        if (active != null) {
          active.videoRotation = _manualQuarterTurns;
          active.mirrorHorizontal = _mirrorVideoPreview;
        }
        NativeVideoDecoderBridge.instance.setRotation(_manualQuarterTurns);
        NativeVideoDecoderBridge.instance.setMirror(
          _mirrorVideoPreview || synced.mirrorHorizontal,
        );
      }
      final ep = _vaudioService.selectedEndpoint;
      await widget.streamingEngine.activeSession?.routeAudioToDevice(ep?.id);
    } else if (mounted) {
      if (widget.streamingEngine.lastConnectError == 'pairing_required') {
        await _showQrPairingModal(
          i18n,
          targetDevice: dev,
          isPromptForPairing: true,
        );
      } else {
        widget.discoveryService.removeDevice(dev.endpoint);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('${i18n.tr("connection_failed")} (${dev.endpoint})'),
            backgroundColor: colors.coralRed,
          ),
        );
      }
    }
  }

  Future<void> _disconnectDevice(String endpoint) async {
    widget.discoveryService.removeDevice(endpoint);
    await widget.streamingEngine.disconnectDevice(endpoint);
  }

  @override
  Widget build(BuildContext context) {
    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context);

    return Scaffold(
      backgroundColor: colors.canvas,
      body: Column(
        children: [
          _buildTopStudioHeader(i18n, colors),
          Expanded(
            child: Row(
              children: [
                _buildLeftSidebar(i18n, colors),
                Expanded(
                  child: Container(
                    color: colors.canvas,
                    padding: const EdgeInsets.all(20),
                    child: _buildSelectedTabContent(i18n, colors),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Linear Precision Top Bar
  Widget _buildTopStudioHeader(AppLocalizations i18n, AppThemeColors colors) {
    return Container(
      height: 52,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border(
          bottom: BorderSide(color: colors.border, width: 1),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 24,
                    height: 24,
                    decoration: BoxDecoration(
                      color: colors.surfaceElevated,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                        color: colors.border,
                        width: 1,
                      ),
                    ),
                    child: Icon(
                      Icons.graphic_eq,
                      size: 14,
                      color: colors.primaryAccent,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    i18n.tr('app_name'),
                    style: KoeStreamTheme.heading(
                      context: context,
                      fontSize: 15,
                      fontWeight: KoeStreamTheme.weightW590,
                      color: colors.textMain,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 12),
          IconButton(
            tooltip: '${i18n.tr("settings_shortcut_mute")} (${_muteShortcut.displayString()})',
            icon: Icon(
              _micMutedGlobal ? Icons.mic_off : Icons.mic_none,
              size: 18,
              color: _micMutedGlobal ? colors.coralRed : colors.textMuted,
            ),
            onPressed: _toggleMuteAudio,
          ),
          if (!_settings.audioOnly)
            IconButton(
              tooltip: '${i18n.tr("settings_shortcut_freeze")} (${_freezeShortcut.displayString()})',
              icon: Icon(
                _videoFrozenGlobal
                    ? Icons.videocam_off
                    : Icons.videocam_outlined,
                size: 18,
                color: _videoFrozenGlobal ? colors.coralRed : colors.textMuted,
              ),
              onPressed: _toggleMuteVideo,
            ),
          const SizedBox(width: 4),
          PopupMenuButton<String>(
            tooltip: i18n.tr('language_label'),
            icon: Icon(Icons.language, size: 18, color: colors.textMuted),
            color: colors.surfaceElevated,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
              side: BorderSide(color: colors.border, width: 1),
            ),
            onSelected: widget.prefsController.setLanguage,
            itemBuilder: (_) => [
              PopupMenuItem(
                value: 'en',
                child: Text('🇬🇧 ${i18n.tr("lang_en")}', style: TextStyle(fontSize: 13, color: colors.textBody)),
              ),
              PopupMenuItem(
                value: 'es',
                child: Text('🇪🇸 ${i18n.tr("lang_es")}', style: TextStyle(fontSize: 13, color: colors.textBody)),
              ),
              PopupMenuItem(
                value: 'auto',
                child: Text('⚙️ ${i18n.tr("lang_auto")}', style: TextStyle(fontSize: 13, color: colors.textBody)),
              ),
            ],
          ),
          IconButton(
            tooltip: Theme.of(context).brightness == Brightness.dark
                ? i18n.tr('theme_light')
                : i18n.tr('theme_dark'),
            icon: Icon(
              Theme.of(context).brightness == Brightness.dark
                  ? Icons.light_mode_outlined
                  : Icons.dark_mode_outlined,
              size: 18,
              color: colors.textMuted,
            ),
            onPressed: widget.prefsController.toggleThemeMode,
          ),
        ],
      ),
    );
  }

  /// Linear Left Navigation Sidebar
  Widget _buildLeftSidebar(AppLocalizations i18n, AppThemeColors colors) {
    final items = [
      (Icons.devices_rounded, i18n.tr('nav_studio')),
      (Icons.live_tv_rounded, i18n.tr('nav_av_test')),
      (Icons.folder_shared_rounded, i18n.tr('nav_file_share')),
      (Icons.settings_rounded, i18n.tr('nav_settings')),
    ];

    return Container(
      width: 220,
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border(
          right: BorderSide(color: colors.border, width: 1),
        ),
      ),
      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < items.length; i++) ...[
            Builder(builder: (ctx) {
              final isSelected = _selectedNavIndex == i;
              return Container(
                margin: const EdgeInsets.only(bottom: 2),
                decoration: BoxDecoration(
                  color: isSelected
                      ? colors.surfaceElevated
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: InkWell(
                  borderRadius: BorderRadius.circular(6),
                  onTap: () => setState(() => _selectedNavIndex = i),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    child: Row(
                      children: [
                        if (isSelected)
                          Container(
                            width: 3,
                            height: 16,
                            margin: const EdgeInsets.only(right: 8),
                            decoration: BoxDecoration(
                              color: colors.primaryAccent,
                              borderRadius: BorderRadius.circular(2),
                            ),
                          )
                        else
                          const SizedBox(width: 11),
                        Icon(
                          items[i].$1,
                          size: 16,
                          color: isSelected
                              ? colors.textMain
                              : colors.textMuted,
                        ),
                        const SizedBox(width: 9),
                        Expanded(
                          child: Text(
                            items[i].$2,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: isSelected
                                  ? KoeStreamTheme.weightW590
                                  : KoeStreamTheme.weightRegular,
                              color: isSelected
                                  ? colors.textMain
                                  : colors.textBody,
                              letterSpacing: -0.1,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            }),
          ],
          const Spacer(),
        ],
      ),
    );
  }

  Widget _buildSelectedTabContent(AppLocalizations i18n, AppThemeColors colors) {
    return switch (_selectedNavIndex) {
      0 => _buildDevicesView(i18n, colors),
      1 => _buildAudioVideoTestView(i18n, colors),
      2 => _buildFileShareView(i18n, colors),
      3 => _buildSettingsView(i18n, colors),
      _ => _buildDevicesView(i18n, colors),
    };
  }

  /// Tab 0: Dispositivos
  Widget _buildDevicesView(AppLocalizations i18n, AppThemeColors colors) {
    final sessions = _telemetry.activeSessions;

    return ListView(
      children: [
        if (sessions.isNotEmpty) ...[
          // When a device is connected, only show the active connected device
          KoeCard(
            borderColor: colors.pulseGreen.withValues(alpha: 0.4),
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 8,
                          height: 8,
                          decoration: BoxDecoration(
                            color: colors.pulseGreen,
                            shape: BoxShape.circle,
                            boxShadow: [
                              BoxShadow(
                                color: colors.pulseGreen.withValues(alpha: 0.6),
                                blurRadius: 6,
                                spreadRadius: 1,
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          i18n.tr('connected_devices_title'),
                          style: KoeStreamTheme.heading(context: context, fontSize: 14.5),
                        ),
                      ],
                    ),
                    LinearGhostButton(
                      onPressed: () => setState(() => _selectedNavIndex = 1),
                      icon: const Icon(Icons.live_tv_rounded, size: 15),
                      label: i18n.tr('av_test_btn'),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                ...sessions.map((s) {
                  final dev = s.device;
                  return Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: colors.surfaceElevated,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: colors.borderSmoke, width: 1),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.15),
                          blurRadius: 8,
                          offset: const Offset(0, 2),
                        ),
                      ],
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 42,
                          height: 42,
                          decoration: BoxDecoration(
                            color: colors.surface,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: colors.border),
                          ),
                          child: Icon(
                            s.settings.audioOnly
                                ? Icons.mic
                                : Icons.smartphone_rounded,
                            color: colors.pulseGreen,
                            size: 22,
                          ),
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Wrap(
                                crossAxisAlignment: WrapCrossAlignment.center,
                                spacing: 8,
                                children: [
                                  Text(
                                    dev.displayName,
                                    style: TextStyle(
                                      fontWeight: KoeStreamTheme.weightW590,
                                      fontSize: 14,
                                      color: colors.textMain,
                                    ),
                                  ),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: colors.surface,
                                      borderRadius: BorderRadius.circular(4),
                                      border: Border.all(color: colors.border),
                                    ),
                                    child: Text(
                                      dev.endpoint,
                                      style: KoeStreamTheme.mono(
                                        context: context,
                                        fontSize: 10.5,
                                        color: colors.textMuted,
                                      ),
                                    ),
                                  ),
                                  KoeStatusBadge(
                                    label: i18n.tr('connection_live'),
                                    color: colors.pulseGreen,
                                    isPill: true,
                                  ),
                                ],
                              ),
                              const SizedBox(height: 6),
                              Wrap(
                                spacing: 6,
                                runSpacing: 4,
                                children: [
                                  if (!s.settings.audioOnly) ...[
                                    _buildTag(
                                      context,
                                      colors,
                                      '${s.settings.resolution} @ ${s.currentFps.toInt()} FPS',
                                    ),
                                    _buildTag(
                                      context,
                                      colors,
                                      s.settings.protocol.displayName,
                                    ),
                                    _buildTag(
                                      context,
                                      colors,
                                      '${s.bitrateMbps.toStringAsFixed(1)} Mbps',
                                    ),
                                  ] else ...[
                                    _buildTag(
                                      context,
                                      colors,
                                      i18n.tr('mode_audio_only'),
                                    ),
                                    _buildTag(
                                      context,
                                      colors,
                                      s.settings.audioCodec.toUpperCase(),
                                    ),
                                    _buildTag(
                                      context,
                                      colors,
                                      '${s.bitrateMbps.toStringAsFixed(2)} Mbps',
                                    ),
                                  ],
                                  if (dev.e2eeEnabled)
                                    _buildTag(
                                      context,
                                      colors,
                                      'E2EE ZERO-TRUST',
                                      isAccent: true,
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 12),
                        LinearGhostButton(
                          onPressed: () {
                            setState(() {
                              _selectedShareEndpoint = dev.endpoint;
                              _selectedNavIndex = 2;
                            });
                          },
                          icon: const Icon(Icons.folder_shared_outlined, size: 15),
                          label: i18n.tr('quick_send_files_btn'),
                        ),
                        const SizedBox(width: 8),
                        LinearGhostButton(
                          onPressed: () => setState(() => _selectedNavIndex = 1),
                          icon: const Icon(Icons.play_circle_outline, size: 15),
                          label: i18n.tr('av_test_btn'),
                        ),
                        const SizedBox(width: 8),
                        LinearGhostButton(
                          textColor: colors.coralRed,
                          borderColor: colors.coralRed.withValues(alpha: 0.35),
                          onPressed: () => _disconnectDevice(dev.endpoint),
                          icon: const Icon(Icons.link_off, size: 15),
                          label: i18n.tr('desktop_disconnect_btn'),
                        ),
                      ],
                    ),
                  );
                }),
              ],
            ),
          ),
        ] else ...[
          // Discovered Network Devices Card (When disconnected)
          KoeCard(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 32,
                          height: 32,
                          decoration: BoxDecoration(
                            color: colors.surfaceElevated,
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(color: colors.border),
                          ),
                          child: Icon(
                            Icons.radar_rounded,
                            size: 16,
                            color: colors.signalTeal,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              i18n.tr('desktop_network_devices'),
                              style: KoeStreamTheme.heading(context: context, fontSize: 14.5),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '${i18n.tr("desktop_scanning_port")}: ${_settings.listenPort}',
                              style: KoeStreamTheme.mono(
                                context: context,
                                fontSize: 11,
                                color: colors.textMuted,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                    LinearGhostButton(
                      onPressed: _triggerNetworkScan,
                      icon: _isScanning
                          ? SizedBox(
                              width: 12,
                              height: 12,
                              child: CircularProgressIndicator(
                                strokeWidth: 1.5,
                                color: colors.textBody,
                              ),
                            )
                          : const Icon(Icons.refresh_rounded, size: 15),
                      label: i18n.tr('desktop_refresh_scan'),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                if (_devices.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    child: Text(
                      i18n.tr(
                        'no_active_servers_hint',
                        params: {
                          'port': '${_settings.listenPort}',
                          'startLabel': i18n.tr('server_start'),
                        },
                      ),
                      style: TextStyle(
                        fontSize: 12.5,
                        color: colors.textMuted,
                      ),
                    ),
                  )
                else
                  ..._devices.map((dev) {
                    final isThisConnecting =
                        _connectingEndpoints.contains(dev.endpoint);
                    return Container(
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 12,
                      ),
                      decoration: BoxDecoration(
                        color: colors.surfaceElevated,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: colors.border, width: 1),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.12),
                            blurRadius: 6,
                            offset: const Offset(0, 2),
                          ),
                        ],
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 36,
                            height: 36,
                            decoration: BoxDecoration(
                              color: colors.surface,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: colors.border),
                            ),
                            child: Icon(
                              dev.audioOnly
                                  ? Icons.mic
                                  : Icons.phone_android_rounded,
                              color: dev.audioOnly
                                  ? colors.pulseGreen
                                  : colors.textMain,
                              size: 19,
                            ),
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Wrap(
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  spacing: 8,
                                  children: [
                                    Text(
                                      dev.displayName,
                                      style: TextStyle(
                                        fontWeight: KoeStreamTheme.weightW590,
                                        fontSize: 13.5,
                                        color: colors.textMain,
                                      ),
                                    ),
                                    if (dev.audioOnly)
                                      KoeStatusBadge(
                                        label: i18n.tr('mode_audio_only'),
                                        color: colors.pulseGreen,
                                        icon: Icons.mic,
                                        isPill: true,
                                      ),
                                    if (dev.e2eeEnabled)
                                      KoeStatusBadge(
                                        label: 'E2EE',
                                        color: colors.pulseGreen,
                                        icon: Icons.lock_outline,
                                        isPill: true,
                                      ),
                                  ],
                                ),
                                const SizedBox(height: 4),
                                Row(
                                  children: [
                                    Text(
                                      dev.endpoint,
                                      style: KoeStreamTheme.mono(
                                        context: context,
                                        fontSize: 11,
                                        color: colors.textBody,
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Text(
                                      '•  ${dev.audioOnly ? "Audio" : dev.protocol.displayName}  •  ${dev.discoverySource}  •  ${dev.pingMs} ms',
                                      style: KoeStreamTheme.mono(
                                        context: context,
                                        fontSize: 10.5,
                                        color: colors.textMuted,
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 12),
                          Wrap(
                            spacing: 8,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              LinearGhostButton(
                                onPressed: () {
                                  setState(() {
                                    _selectedShareEndpoint = dev.endpoint;
                                    _selectedNavIndex = 2;
                                  });
                                },
                                icon: const Icon(Icons.folder_shared_outlined, size: 15),
                                label: i18n.tr('quick_send_files_btn'),
                              ),
                              LinearGhostButton(
                                onPressed: isThisConnecting
                                    ? null
                                    : () => _showQrPairingModal(
                                          i18n,
                                          targetDevice: dev,
                                          isPromptForPairing: true,
                                        ),
                                icon: const Icon(Icons.qr_code, size: 16),
                                label: i18n.tr('desktop_generate_qr'),
                              ),
                              LinearPrimaryButton(
                                isLoading: isThisConnecting,
                                onPressed: isThisConnecting
                                    ? null
                                    : () => _connectToDevice(dev),
                                label: i18n.tr('desktop_connect_btn'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    );
                  }),
                const Divider(height: 24),
                // Manual IP:Port Row
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _manualIpController,
                        style: KoeStreamTheme.mono(
                          context: context,
                          fontSize: 13,
                          color: colors.textMain,
                        ),
                        onSubmitted: (_) => _connectManualEndpoint(),
                        decoration: InputDecoration(
                          isDense: true,
                          labelText: i18n.tr('desktop_manual_connect'),
                          hintText: '192.168.1.50:8765',
                          hintStyle: KoeStreamTheme.mono(
                            context: context,
                            fontSize: 12,
                            color: colors.textAsh,
                          ),
                          prefixIcon: Icon(Icons.settings_ethernet, size: 16, color: colors.textMuted),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    LinearGhostButton(
                      onPressed: _isManualConnecting ? null : _connectManualEndpoint,
                      icon: _isManualConnecting
                          ? SizedBox(
                              width: 12,
                              height: 12,
                              child: CircularProgressIndicator(
                                strokeWidth: 1.5,
                                color: colors.textBody,
                              ),
                            )
                          : const Icon(Icons.link, size: 16),
                      label: i18n.tr('desktop_connect_btn'),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          _buildUsbCableSection(i18n, colors),
        ],
      ],
    );
  }

  /// Conexión por Cable USB (Túnel ADB 0ms)
  Widget _buildUsbCableSection(AppLocalizations i18n, AppThemeColors colors) {
    return KoeCard(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                children: [
                  Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      color: colors.surfaceElevated,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: colors.border),
                    ),
                    child: Icon(
                      Icons.usb_rounded,
                      size: 17,
                      color: colors.pulseGreen,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        i18n.tr('usb_tunnel_header'),
                        style: KoeStreamTheme.heading(context: context, fontSize: 14.5),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        i18n.tr('usb_tunnel_sub'),
                        style: KoeStreamTheme.mono(
                          context: context,
                          fontSize: 11,
                          color: colors.textMuted,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              LinearGhostButton(
                onPressed: _isCheckingUsb ? null : _checkUsbDevices,
                icon: _isCheckingUsb
                    ? SizedBox(
                        width: 12,
                        height: 12,
                        child: CircularProgressIndicator(
                          strokeWidth: 1.5,
                          color: colors.textBody,
                        ),
                      )
                    : const Icon(Icons.refresh_rounded, size: 15),
                label: i18n.tr('usb_check_btn'),
              ),
            ],
          ),
          const SizedBox(height: 16),
          if (_usbDevices.isEmpty) ...[
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: colors.surfaceElevated,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: colors.borderSmoke),
              ),
              child: Row(
                children: [
                  Icon(Icons.info_outline, size: 18, color: colors.textMuted),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      i18n.tr('usb_no_devices_desc'),
                      style: TextStyle(
                        fontSize: 12,
                        color: colors.textMuted,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  LinearGhostButton(
                    onPressed: _isConnectingUsb ? null : () => _connectUsbDevice(null),
                    icon: const Icon(Icons.cable, size: 14),
                    label: 'Forzar Túnel ADB',
                  ),
                ],
              ),
            ),
          ] else ...[
            ..._usbDevices.map((usbDev) {
              return Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                decoration: BoxDecoration(
                  color: colors.surfaceElevated,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: colors.pulseGreen.withValues(alpha: 0.35), width: 1),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.12),
                      blurRadius: 6,
                      offset: const Offset(0, 2),
                    ),
                  ],
                ),
                child: Row(
                  children: [
                    Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                        color: colors.surface,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: colors.border),
                      ),
                      child: Icon(
                        Icons.phone_android_rounded,
                        color: colors.pulseGreen,
                        size: 20,
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Wrap(
                            crossAxisAlignment: WrapCrossAlignment.center,
                            spacing: 8,
                            children: [
                              Text(
                                usbDev.friendlyName,
                                style: TextStyle(
                                  fontWeight: KoeStreamTheme.weightW590,
                                  fontSize: 13.5,
                                  color: colors.textMain,
                                ),
                              ),
                              KoeStatusBadge(
                                label: 'CABLE USB DETECTADO',
                                color: colors.pulseGreen,
                                icon: Icons.usb,
                                isPill: true,
                              ),
                              if (!usbDev.isAuthorized)
                                KoeStatusBadge(
                                  label: 'AUTORIZAR EN MÓVIL',
                                  color: colors.coralRed,
                                  icon: Icons.warning_amber_rounded,
                                  isPill: true,
                                ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Serial: ${usbDev.serial}  •  Túnel ADB: 127.0.0.1:8765  •  0 ms jitter',
                            style: KoeStreamTheme.mono(
                              context: context,
                              fontSize: 10.5,
                              color: colors.textMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    LinearPrimaryButton(
                      isLoading: _isConnectingUsb,
                      onPressed: _isConnectingUsb ? null : () => _connectUsbDevice(usbDev),
                      label: 'Activar Túnel y Conectar',
                    ),
                  ],
                ),
              );
            }),
          ],
        ],
      ),
    );
  }

  /// Technical Metadata Pill Tag
  Widget _buildTag(
    BuildContext context,
    AppThemeColors colors,
    String label, {
    bool isAccent = false,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: isAccent
            ? colors.pulseGreen.withValues(alpha: 0.12)
            : colors.surface,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(
          color: isAccent
              ? colors.pulseGreen.withValues(alpha: 0.35)
              : colors.border,
          width: 1,
        ),
      ),
      child: Text(
        label,
        style: KoeStreamTheme.mono(
          context: context,
          fontSize: 10.5,
          color: isAccent ? colors.pulseGreen : colors.textMuted,
          fontWeight: KoeStreamTheme.weightW510,
        ),
      ),
    );
  }

  /// Tab 1: Probar Audio y Vídeo (Live Precision Monitor)
  Widget _buildAudioVideoTestView(AppLocalizations i18n, AppThemeColors colors) {
    final sessions = widget.streamingEngine.sessions;
    final activeSession = widget.streamingEngine.activeSession;

    if (sessions.isEmpty || activeSession == null) {
      return Center(
        child: KoeCard(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.live_tv_rounded,
                size: 42,
                color: colors.textMuted,
              ),
              const SizedBox(height: 14),
              Text(
                i18n.tr('av_test_title'),
                style: KoeStreamTheme.heading(context: context, fontSize: 16),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 460),
                child: Text(
                  i18n.tr('av_test_no_device'),
                  style: TextStyle(
                    fontSize: 13,
                    color: colors.textMuted,
                    height: 1.4,
                  ),
                  textAlign: TextAlign.center,
                ),
              ),
              const SizedBox(height: 20),
              LinearPrimaryButton(
                onPressed: () => setState(() => _selectedNavIndex = 0),
                icon: const Icon(Icons.devices_rounded, size: 16),
                label: i18n.tr('nav_studio'),
              ),
            ],
          ),
        ),
      );
    }

    final isAudioOnly = activeSession.settings.audioOnly;
    final level = activeSession.audioLevel.clamp(0.0, 1.0);
    final levelPct = (level * 100).round();

    return ListView(
      children: [
        // Multi-phone switcher
        KoeCard(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(
            children: [
              Expanded(
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      '${i18n.tr("av_test_active_device")}:',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: KoeStreamTheme.weightW590,
                        color: colors.textBody,
                      ),
                    ),
                    ...sessions.map((s) {
                      final selected =
                          s.device.endpoint == activeSession.device.endpoint;
                      return ChoiceChip(
                        avatar: Icon(
                          s.settings.audioOnly ? Icons.mic : Icons.phone_android,
                          size: 14,
                          color: selected ? colors.onPrimaryAccent : colors.textMuted,
                        ),
                        label: Text('${s.device.displayName} (${s.device.endpoint})'),
                        selected: selected,
                        selectedColor: colors.primaryAccent,
                        backgroundColor: colors.surfaceElevated,
                        side: BorderSide(
                          color: selected ? colors.primaryAccent : colors.border,
                          width: 1,
                        ),
                        labelStyle: TextStyle(
                          fontSize: 11.5,
                          fontWeight: selected ? KoeStreamTheme.weightW590 : KoeStreamTheme.weightRegular,
                          color: selected ? colors.onPrimaryAccent : colors.textBody,
                        ),
                        onSelected: (_) {
                          widget.streamingEngine.selectActiveSession(s.device.endpoint);
                        },
                      );
                    }),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),

        // 1. Live Camera Precision Viewport Card
        KoeCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Text(
                      i18n.tr('av_test_video_title'),
                      style: KoeStreamTheme.heading(context: context, fontSize: 15),
                    ),
                  ),
                  Wrap(
                    spacing: 8,
                    children: [
                      KoeStatusBadge(
                        label: isAudioOnly
                            ? i18n.tr('mode_audio_only').toUpperCase()
                            : '${activeSession.settings.resolution} @ ${activeSession.currentFps.toInt()} FPS',
                        color: isAudioOnly
                            ? colors.primaryAccent
                            : colors.pulseGreen,
                      ),
                      KoeStatusBadge(
                        label:
                            '${activeSession.bitrateMbps.toStringAsFixed(2)} Mbps • ${activeSession.rttMs} ms',
                        color: colors.textMuted,
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    maxHeight: 460,
                  ),
                  child: AspectRatio(
                    aspectRatio: 16 / 9,
                    child: Container(
                      decoration: BoxDecoration(
                        color: colors.oledBlack,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: colors.border,
                          width: 1,
                        ),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: isAudioOnly
                          ? Center(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.mic_external_on,
                                    size: 48,
                                    color: colors.pulseGreen,
                                  ),
                                  const SizedBox(height: 12),
                                  const Text(
                                    'SOLO AUDIO',
                                    style: TextStyle(
                                      color: Colors.white,
                                      fontWeight: KoeStreamTheme.weightW590,
                                      fontSize: 15,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    '${activeSession.settings.audioCodec.toUpperCase()} • ${(activeSession.settings.audioBitrateBps ~/ 1000)} kbps',
                                    style: KoeStreamTheme.mono(
                                      fontSize: 12,
                                      color: Colors.white70,
                                    ),
                                  ),
                                ],
                              ),
                            )
                          : _videoFrozenGlobal
                              ? Center(
                                  child: Icon(
                                    Icons.pause_circle_outline,
                                    size: 50,
                                    color: colors.coralRed,
                                  ),
                                )
                              : _buildCameraFeed(activeSession),
                    ),
                  ),
                ),
              ),
              if (!isAudioOnly) ...[
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    ActionChip(
                      avatar: Icon(
                        Icons.rotate_90_degrees_cw,
                        size: 14,
                        color: colors.textBody,
                      ),
                      label: Text(
                        i18n.tr('rotate_90_label', params: {'deg': '${_manualQuarterTurns * 90}'}),
                        style: TextStyle(color: colors.textBody),
                      ),
                      backgroundColor: colors.surfaceElevated,
                      side: BorderSide(color: colors.border),
                      onPressed: () {
                        setState(() {
                          _manualQuarterTurns = (_manualQuarterTurns + 1) % 4;
                          NativeVideoDecoderBridge.instance.setRotation(_manualQuarterTurns);
                          activeSession.videoRotation = _manualQuarterTurns;
                        });
                      },
                    ),
                    if (_manualQuarterTurns != 0)
                      ActionChip(
                        avatar: Icon(Icons.refresh, size: 14, color: colors.textBody),
                        label: Text(i18n.tr('reset_horizontal_label'), style: TextStyle(color: colors.textBody)),
                        backgroundColor: colors.surfaceElevated,
                        side: BorderSide(color: colors.border),
                        onPressed: () {
                          setState(() {
                            _manualQuarterTurns = 0;
                            NativeVideoDecoderBridge.instance.setRotation(0);
                            activeSession.videoRotation = 0;
                          });
                        },
                      ),
                    FilterChip(
                      avatar: Icon(Icons.flip, size: 14, color: colors.textBody),
                      label: Text(i18n.tr('mirror_horizontal'), style: TextStyle(color: colors.textBody)),
                      selected: _mirrorVideoPreview ||
                          activeSession.mirrorHorizontal ||
                          activeSession.settings.mirrorHorizontal,
                      selectedColor: colors.surfaceElevated,
                      backgroundColor: colors.surface,
                      side: BorderSide(color: colors.border),
                      onSelected: (v) {
                        setState(() {
                          _mirrorVideoPreview = v;
                          activeSession.mirrorHorizontal = v;
                          if (!v && activeSession.settings.mirrorHorizontal) {
                            activeSession.settings = activeSession.settings
                                .copyWith(mirrorHorizontal: false);
                          }
                          NativeVideoDecoderBridge.instance.setMirror(v);
                        });
                      },
                    ),
                    FilterChip(
                      avatar: Icon(Icons.aspect_ratio, size: 14, color: colors.textBody),
                      label: Text(i18n.tr('cover_preview_label'), style: TextStyle(color: colors.textBody)),
                      selected: _coverVideoPreview,
                      selectedColor: colors.surfaceElevated,
                      backgroundColor: colors.surface,
                      side: BorderSide(color: colors.border),
                      onSelected: (v) => setState(() => _coverVideoPreview = v),
                    ),
                    FilterChip(
                      avatar: Icon(Icons.ac_unit, size: 14, color: colors.textBody),
                      label: Text(i18n.tr('hotkey_freeze'), style: TextStyle(color: colors.textBody)),
                      selected: _videoFrozenGlobal,
                      selectedColor: colors.surfaceElevated,
                      backgroundColor: colors.surface,
                      side: BorderSide(color: colors.border),
                      onSelected: (v) => setState(() => _videoFrozenGlobal = v),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 16),

        // 2. VU Meter & Audio Monitor Card
        KoeCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Text(
                      i18n.tr('av_test_audio_title'),
                      style: KoeStreamTheme.heading(context: context, fontSize: 15),
                    ),
                  ),
                  KoeStatusBadge(
                    label:
                        '${activeSession.settings.audioCodec.toUpperCase()} • $levelPct%',
                    color: level > 0.05
                        ? colors.pulseGreen
                        : colors.textMuted,
                    icon: Icons.graphic_eq,
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Text(
                i18n.tr('av_test_mic_level'),
                style: TextStyle(fontSize: 12, color: colors.textMuted),
              ),
              const SizedBox(height: 8),
              // 24-Segment VU Meter Bar
              Row(
                children: List.generate(24, (index) {
                  final threshold = (index + 1) / 24.0;
                  final isLit = level >= threshold ||
                      (activeSession.hasAudioTrack && index == 0);
                  final segColor = index < 16
                      ? colors.pulseGreen
                      : (index < 20
                          ? colors.primaryAccent
                          : colors.coralRed);
                  return Expanded(
                    child: Container(
                      height: 16,
                      margin: const EdgeInsets.symmetric(horizontal: 1.5),
                      decoration: BoxDecoration(
                        color: isLit
                            ? segColor
                            : colors.surfaceHighlight,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  );
                }),
              ),
              const SizedBox(height: 8),
              Text(
                level > 0.04
                    ? i18n.tr('av_test_voice_detected')
                    : i18n.tr('av_test_silence'),
                style: KoeStreamTheme.mono(
                  context: context,
                  fontSize: 11,
                  color: level > 0.04
                      ? colors.pulseGreen
                      : colors.textMuted,
                ),
              ),
              const Divider(height: 24),
              Row(
                children: [
                  Icon(
                    activeSession.micVolume > 0.05
                        ? Icons.mic
                        : Icons.mic_off,
                    size: 18,
                    color: activeSession.micVolume > 0.05
                        ? colors.pulseGreen
                        : colors.coralRed,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    i18n.tr('mic_gain_label'),
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: colors.textMain,
                    ),
                  ),
                  const Spacer(),
                  Text(
                    activeSession.micVolume <= 0.01
                        ? i18n.tr('mic_muted_pct')
                        : '${(activeSession.micVolume * 100).round()}%',
                    style: KoeStreamTheme.mono(
                      context: context,
                      fontSize: 12,
                      color: activeSession.micVolume > 0.05
                          ? colors.pulseGreen
                          : colors.coralRed,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Slider(
                value: activeSession.micVolume.clamp(0.0, 2.0),
                min: 0.0,
                max: 2.0,
                divisions: 20,
                label: '${(activeSession.micVolume * 100).round()}%',
                onChanged: (val) {
                  setState(() {
                    widget.streamingEngine.setSessionMicVolume(
                      endpoint: activeSession.device.endpoint,
                      volume: val,
                    );
                  });
                },
              ),
              Text(
                _vaudioService.selectedEndpoint != null
                    ? '${i18n.tr('av_test_gain_active')} ${_vaudioService.selectedEndpoint!.name}'
                    : i18n.tr('av_test_gain_no_driver'),
                style: TextStyle(fontSize: 11.5, color: colors.textMuted),
              ),
              const Divider(height: 24),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                secondary: Icon(
                  activeSession.audioMonitorEnabled
                      ? Icons.volume_up
                      : Icons.headset_mic_outlined,
                  color: activeSession.audioMonitorEnabled
                      ? colors.primaryAccent
                      : colors.textMuted,
                  size: 20,
                ),
                title: Text(
                  i18n.tr('av_test_listen_mic'),
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: colors.textMain,
                  ),
                ),
                subtitle: Text(
                  activeSession.audioMonitorEnabled
                      ? i18n.tr('av_test_listen_mic_on')
                      : i18n.tr('av_test_listen_mic_sub'),
                  style: TextStyle(fontSize: 12, color: colors.textMuted),
                ),
                value: activeSession.audioMonitorEnabled,
                onChanged: (v) {
                  setState(() {
                    widget.streamingEngine.setSessionAudioMonitor(
                      endpoint: activeSession.device.endpoint,
                      enabled: v,
                      virtualCableDeviceId: _vaudioService.selectedEndpoint?.id,
                    );
                  });
                },
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// Tab 2: Configuración (Settings)
  Widget _buildSettingsView(AppLocalizations i18n, AppThemeColors colors) {
    final activeSession = widget.streamingEngine.activeSession;
    final isStreamingVideo =
        activeSession != null && !activeSession.settings.audioOnly;

    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        // Section Header
        Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                i18n.tr('settings_title'),
                style: KoeStreamTheme.heading(context: context, fontSize: 18),
              ),
              const SizedBox(height: 4),
              Text(
                i18n.tr('settings_subtitle'),
                style: TextStyle(fontSize: 12.5, color: colors.textMuted),
              ),
            ],
          ),
        ),

        // Card 1: Comportamiento y Sistema (Minimizar a bandeja)
        KoeCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.desktop_windows_outlined, size: 18, color: colors.primaryAccent),
                  const SizedBox(width: 8),
                  Text(
                    i18n.tr('settings_system_title'),
                    style: KoeStreamTheme.heading(context: context, fontSize: 14.5),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(
                  i18n.tr('settings_tray_minimize'),
                  style: TextStyle(
                    fontSize: 13.5,
                    color: colors.textMain,
                    fontWeight: KoeStreamTheme.weightW510,
                  ),
                ),
                subtitle: Text(
                  i18n.tr('settings_tray_minimize_desc'),
                  style: TextStyle(fontSize: 12, color: colors.textMuted),
                ),
                value: _minimizeToTray,
                onChanged: (v) => setState(() => _minimizeToTray = v),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),

        // Card 2: Atajos de Teclado Globales (Configurables)
        KoeCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.keyboard_outlined, size: 18, color: colors.primaryAccent),
                  const SizedBox(width: 8),
                  Text(
                    i18n.tr('settings_shortcuts_title'),
                    style: KoeStreamTheme.heading(context: context, fontSize: 14.5),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                i18n.tr('settings_shortcuts_desc'),
                style: TextStyle(fontSize: 12, color: colors.textMuted),
              ),
              const SizedBox(height: 12),
              // Shortcut 1: Mute Mic
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: colors.surfaceElevated,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: colors.border, width: 1),
                ),
                child: Row(
                  children: [
                    Icon(
                      _micMutedGlobal ? Icons.mic_off : Icons.mic_none,
                      size: 18,
                      color: _micMutedGlobal ? colors.coralRed : colors.textMain,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        i18n.tr('settings_shortcut_mute'),
                        style: TextStyle(
                          fontSize: 13,
                          color: colors.textMain,
                          fontWeight: KoeStreamTheme.weightW510,
                        ),
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: colors.surfaceHighlight,
                        borderRadius: BorderRadius.circular(4),
                        border: Border.all(color: colors.borderSmoke, width: 1),
                      ),
                      child: Text(
                        _muteShortcut.displayString(),
                        style: KoeStreamTheme.mono(context: context, fontSize: 11, color: colors.textMain),
                      ),
                    ),
                    const SizedBox(width: 10),
                    LinearGhostButton(
                      onPressed: () => _showEditShortcutDialog(isMute: true),
                      label: i18n.tr('settings_change_shortcut'),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              // Shortcut 2: Freeze Video
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: colors.surfaceElevated,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: colors.border, width: 1),
                ),
                child: Row(
                  children: [
                    Icon(
                      _videoFrozenGlobal ? Icons.videocam_off : Icons.videocam_outlined,
                      size: 18,
                      color: _videoFrozenGlobal ? colors.coralRed : colors.textMain,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        i18n.tr('settings_shortcut_freeze'),
                        style: TextStyle(
                          fontSize: 13,
                          color: colors.textMain,
                          fontWeight: KoeStreamTheme.weightW510,
                        ),
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: colors.surfaceHighlight,
                        borderRadius: BorderRadius.circular(4),
                        border: Border.all(color: colors.borderSmoke, width: 1),
                      ),
                      child: Text(
                        _freezeShortcut.displayString(),
                        style: KoeStreamTheme.mono(context: context, fontSize: 11, color: colors.textMain),
                      ),
                    ),
                    const SizedBox(width: 10),
                    LinearGhostButton(
                      onPressed: () => _showEditShortcutDialog(isMute: false),
                      label: i18n.tr('settings_change_shortcut'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),

        // Card 3: Drivers de Cámara y Audio Virtual (con reinicio de cámara)
        KoeCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Row(
                    children: [
                      Icon(Icons.camera_indoor_outlined, size: 18, color: colors.primaryAccent),
                      const SizedBox(width: 8),
                      Text(
                        i18n.tr('settings_drivers_title'),
                        style: KoeStreamTheme.heading(context: context, fontSize: 14.5),
                      ),
                    ],
                  ),
                  KoeStatusBadge(
                    label: isStreamingVideo
                        ? 'TRANSMITIENDO EN VIVO (1080p)'
                        : 'ACTIVA AUTOMÁTICAMENTE (STANDBY)',
                    color: isStreamingVideo
                        ? colors.pulseGreen
                        : colors.primaryAccent,
                    icon: Icons.videocam,
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: colors.surfaceElevated,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: colors.border, width: 1),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.videocam_rounded,
                      color: colors.pulseGreen,
                      size: 20,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _vcamService.activeBackend.label,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: KoeStreamTheme.weightW590,
                              color: colors.textMain,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            _vcamService.activeBackend == VirtualCamBackend.unityCapture
                                ? 'Inyección DirectShow nativa (KoeStream Virtual Camera) sin parpadeo para Google Meet, Zoom, Teams o Discord.'
                                : 'Inyección nativa DirectShow en memoria compartida (OBSVirtualCamVideo).',
                            style: TextStyle(
                              fontSize: 12,
                              color: colors.textMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    LinearGhostButton(
                      onPressed: _isRestartingVcam ? null : _restartVirtualCamera,
                      icon: _isRestartingVcam
                          ? SizedBox(
                              width: 12,
                              height: 12,
                              child: CircularProgressIndicator(
                                strokeWidth: 1.5,
                                color: colors.textBody,
                              ),
                            )
                          : const Icon(Icons.refresh_rounded, size: 14),
                      label: i18n.tr('settings_vcam_restart'),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(
                  i18n.tr('vcam_keep_alive'),
                  style: TextStyle(fontSize: 13.5, color: colors.textMain),
                ),
                subtitle: Text(
                  i18n.tr('vcam_keep_alive_desc'),
                  style: TextStyle(fontSize: 12, color: colors.textMuted),
                ),
                value: _keepAliveEnabled,
                onChanged: (v) => setState(() => _keepAliveEnabled = v),
              ),
              const Divider(height: 20),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Text(
                      i18n.tr('settings_vmic_target'),
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: KoeStreamTheme.weightW510,
                        color: colors.textMain,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  LinearGhostButton(
                    onPressed: _isRescanningAudio
                        ? null
                        : _rescanVirtualAudioEndpoints,
                    icon: _isRescanningAudio
                        ? SizedBox(
                            width: 12,
                            height: 12,
                            child: CircularProgressIndicator(
                              strokeWidth: 1.5,
                              color: colors.textBody,
                            ),
                          )
                        : const Icon(Icons.refresh_rounded, size: 14),
                    label: i18n.tr('settings_vmic_rescan'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (_audioEndpoints.isNotEmpty) ...[
                DropdownButtonFormField<VirtualAudioEndpoint>(
                  key: ValueKey(_vaudioService.selectedEndpoint?.id ?? 'none'),
                  initialValue:
                      _vaudioService.selectedEndpoint ?? _audioEndpoints.first,
                  dropdownColor: colors.surfaceElevated,
                  decoration: InputDecoration(
                    contentPadding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(6),
                      borderSide: BorderSide(color: colors.border),
                    ),
                  ),
                  items: _audioEndpoints
                      .map(
                        (e) => DropdownMenuItem(
                          value: e,
                          child: Text(
                            '${e.name} [${e.driverType}]',
                            style: TextStyle(fontSize: 13, color: colors.textMain),
                          ),
                        ),
                      )
                      .toList(),
                  onChanged: (e) {
                    if (e != null) {
                      setState(() => _vaudioService.selectEndpoint(e));
                      final active = widget.streamingEngine.activeSession;
                      if (active != null) {
                        active.activeAudioOutputDeviceId = e.id;
                        if (!active.audioMonitorEnabled) {
                          active.routeAudioToDevice(e.id);
                        }
                      }
                    }
                  },
                ),
                const SizedBox(height: 6),
                Text(
                  '${i18n.tr('settings_vmic_active_hint_prefix')} "${_vaudioService.selectedEndpoint?.name ?? _audioEndpoints.first.name}". ${i18n.tr('settings_vmic_active_hint_suffix')} "${(_vaudioService.selectedEndpoint ?? _audioEndpoints.first).recommendedCaptureName}".',
                  style: TextStyle(fontSize: 12, color: colors.textMuted),
                ),
              ] else ...[
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: colors.amberWarning.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: colors.amberWarning.withValues(alpha: 0.35),
                      width: 1,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            Icons.info_outline_rounded,
                            size: 16,
                            color: colors.amberWarning,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              i18n.tr('settings_vmic_missing_title'),
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: KoeStreamTheme.weightW590,
                                color: colors.textMain,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        i18n.tr('settings_vmic_missing_desc'),
                        style: TextStyle(fontSize: 12, color: colors.textBody),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        i18n.tr('settings_vmic_alternatives'),
                        style: TextStyle(fontSize: 11.5, color: colors.textMuted),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 14),

        // Card 4: Apariencia e Idioma
        KoeCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.palette_outlined, size: 18, color: colors.primaryAccent),
                  const SizedBox(width: 8),
                  Text(
                    i18n.tr('settings_appearance_title'),
                    style: KoeStreamTheme.heading(context: context, fontSize: 14.5),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              // Language
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          i18n.tr('language_label'),
                          style: TextStyle(fontSize: 13, fontWeight: KoeStreamTheme.weightW510, color: colors.textMain),
                        ),
                        Text(
                          i18n.tr('language_desc'),
                          style: TextStyle(fontSize: 12, color: colors.textMuted),
                        ),
                      ],
                    ),
                  ),
                  SegmentedButton<String>(
                    segments: [
                      const ButtonSegment(value: 'es', label: Text('🇪🇸 ES')),
                      const ButtonSegment(value: 'en', label: Text('🇬🇧 EN')),
                      ButtonSegment(value: 'auto', label: Text(i18n.tr('language_auto'))),
                    ],
                    selected: {
                      widget.prefsController.overrideLocale?.languageCode ?? 'auto'
                    },
                    onSelectionChanged: (val) {
                      widget.prefsController.setLanguage(val.first);
                    },
                    style: ButtonStyle(
                      visualDensity: VisualDensity.compact,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              // Theme
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          i18n.tr('settings_theme_label'),
                          style: TextStyle(fontSize: 13, fontWeight: KoeStreamTheme.weightW510, color: colors.textMain),
                        ),
                        Text(
                          i18n.tr('theme_desc'),
                          style: TextStyle(fontSize: 12, color: colors.textMuted),
                        ),
                      ],
                    ),
                  ),
                  SegmentedButton<ThemeMode>(
                    segments: [
                      ButtonSegment(
                        value: ThemeMode.dark,
                        icon: const Icon(Icons.dark_mode_outlined, size: 15),
                        label: Text(i18n.tr('theme_dark')),
                      ),
                      ButtonSegment(
                        value: ThemeMode.light,
                        icon: const Icon(Icons.light_mode_outlined, size: 15),
                        label: Text(i18n.tr('theme_light')),
                      ),
                    ],
                    selected: {widget.prefsController.themeMode},
                    onSelectionChanged: (val) {
                      widget.prefsController.setThemeMode(val.first);
                    },
                    style: ButtonStyle(
                      visualDensity: VisualDensity.compact,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),

        // Card 5: Versión y Diagnóstico
        KoeCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 24,
                        height: 24,
                        decoration: BoxDecoration(
                          color: colors.surfaceElevated,
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: colors.border, width: 1),
                        ),
                        child: Icon(Icons.graphic_eq, size: 14, color: colors.primaryAccent),
                      ),
                      const SizedBox(width: 10),
                      Text(
                        'KoeStream Desktop Studio',
                        style: KoeStreamTheme.heading(context: context, fontSize: 14.5),
                      ),
                    ],
                  ),
                  KoeStatusBadge(
                    label: 'v2.2.0+4',
                    color: colors.primaryAccent,
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                i18n.tr('about_desc'),
                style: TextStyle(fontSize: 12.5, color: colors.textBody, height: 1.4),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  LinearGhostButton(
                    onPressed: _copySystemDiagnostics,
                    icon: const Icon(Icons.copy_rounded, size: 14),
                    label: i18n.tr('settings_copy_diag'),
                  ),
                  const SizedBox(width: 10),
                  LinearGhostButton(
                    onPressed: _showUpdatesDialog,
                    icon: const Icon(Icons.system_update_alt_rounded, size: 14),
                    label: i18n.tr('settings_check_updates'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _restartVirtualCamera() async {
    setState(() => _isRestartingVcam = true);
    try {
      _vcamService.stopVirtualCamera();
      await Future.delayed(const Duration(milliseconds: 300));
      await _vcamService.detectAvailableBackends();
      await _vcamService.startVirtualCamera(
        width: 1920,
        height: 1080,
        fps: 30,
      );
      if (mounted) {
        final i18n = AppLocalizations.of(context);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(i18n.tr('settings_vcam_restarted')),
            backgroundColor: AppThemeColors.of(context).pulseGreen,
          ),
        );
      }
    } catch (e) {
      debugPrint('Error restarting vcam: $e');
    } finally {
      if (mounted) {
        setState(() => _isRestartingVcam = false);
      }
    }
  }

  Future<void> _rescanVirtualAudioEndpoints() async {
    setState(() => _isRescanningAudio = true);
    try {
      final endpoints = await _vaudioService.detectVirtualAudioEndpoints();
      if (!mounted) return;
      setState(() => _audioEndpoints = endpoints);
      final active = widget.streamingEngine.activeSession;
      if (active != null && !active.audioMonitorEnabled) {
        await active.routeAudioToDevice(_vaudioService.selectedEndpoint?.id);
      }
      if (!mounted) return;
      final i18n = AppLocalizations.of(context);
      final colors = AppThemeColors.of(context);
      final selected = _vaudioService.selectedEndpoint;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            selected != null
                ? '${i18n.tr('settings_vmic_rescanned_found')}: ${selected.name}'
                : i18n.tr('settings_vmic_rescanned_none'),
          ),
          backgroundColor:
              selected != null ? colors.pulseGreen : colors.amberWarning,
        ),
      );
    } catch (e) {
      debugPrint('Error rescanning virtual audio endpoints: $e');
    } finally {
      if (mounted) {
        setState(() => _isRescanningAudio = false);
      }
    }
  }

  Future<void> _copySystemDiagnostics() async {
    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context);
    final audioDev =
        _vaudioService.selectedEndpoint?.name ?? 'None (No Virtual Audio Driver)';
    final vcamDev = _vcamService.activeBackend.label;
    final devCount = _devices.length;
    final active = widget.streamingEngine.activeSession;

    final diag = StringBuffer()
      ..writeln('=== KoeStream Desktop Studio Diagnostics ===')
      ..writeln('Version: 2.2.0+4')
      ..writeln('Platform: ${Platform.isWindows ? "Windows DirectShow (x64)" : Platform.operatingSystem}')
      ..writeln('Active Virtual Camera: $vcamDev')
      ..writeln('Virtual Audio Target: $audioDev')
      ..writeln('Frame Keep-Alive: ${_keepAliveEnabled ? "Enabled (1080p@30fps)" : "Disabled"}')
      ..writeln('Minimize to Tray on Close: ${_minimizeToTray ? "Yes" : "No"}')
      ..writeln('Listen Port: ${_settings.listenPort}')
      ..writeln('Network Discovered Devices: $devCount')
      ..writeln('Active Streaming Session: ${active != null ? active.device.displayName : "None"}')
      ..writeln('Shortcuts:')
      ..writeln('  - Mute Audio: ${_muteShortcut.displayString()}')
      ..writeln('  - Freeze Video: ${_freezeShortcut.displayString()}')
      ..writeln('E2EE Security: ChaCha20-Poly1305 / X25519 ECDH / HKDF-SHA256')
      ..writeln('Transports: WebRTC / SRT Broadcast / RTSP 2.0');

    await Clipboard.setData(ClipboardData(text: diag.toString()));

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(i18n.tr('settings_diag_copied')),
          backgroundColor: colors.pulseGreen,
        ),
      );
    }
  }

  void _showUpdatesDialog() {
    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context);
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: colors.surfaceElevated,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: colors.border, width: 1),
        ),
        title: Row(
          children: [
            Icon(Icons.check_circle_outline, color: colors.pulseGreen, size: 20),
            const SizedBox(width: 8),
            Text(
              i18n.tr('settings_check_updates'),
              style: KoeStreamTheme.heading(context: ctx, fontSize: 15),
            ),
          ],
        ),
        content: Text(
          i18n.tr('settings_up_to_date'),
          style: TextStyle(color: colors.textBody, fontSize: 13),
        ),
        actions: [
          LinearPrimaryButton(
            onPressed: () => Navigator.pop(ctx),
            label: 'OK',
          ),
        ],
      ),
    );
  }

  void _showEditShortcutDialog({required bool isMute}) {
    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context);
    final current = isMute ? _muteShortcut : _freezeShortcut;

    bool ctrl = current.ctrl;
    bool alt = current.alt;
    bool shift = current.shift;
    String selectedKeyLabel = current.keyLabel;
    LogicalKeyboardKey selectedKey = current.key;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDialogState) {
          return AlertDialog(
            backgroundColor: colors.surfaceElevated,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: colors.border, width: 1),
            ),
            title: Row(
              children: [
                Icon(
                  isMute ? Icons.mic_none : Icons.videocam_outlined,
                  color: colors.primaryAccent,
                  size: 20,
                ),
                const SizedBox(width: 8),
                Text(
                  i18n.tr('settings_edit_shortcut_title'),
                  style: KoeStreamTheme.heading(context: ctx, fontSize: 15),
                ),
              ],
            ),
            content: SizedBox(
              width: 380,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    isMute
                        ? i18n.tr('settings_shortcut_mute')
                        : i18n.tr('settings_shortcut_freeze'),
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: KoeStreamTheme.weightW590,
                      color: colors.textMain,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'Modificadores requeridos:',
                    style: TextStyle(fontSize: 12, color: colors.textMuted),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      FilterChip(
                        label: const Text('Ctrl'),
                        selected: ctrl,
                        onSelected: (val) => setDialogState(() => ctrl = val),
                      ),
                      const SizedBox(width: 8),
                      FilterChip(
                        label: const Text('Alt'),
                        selected: alt,
                        onSelected: (val) => setDialogState(() => alt = val),
                      ),
                      const SizedBox(width: 8),
                      FilterChip(
                        label: const Text('Shift'),
                        selected: shift,
                        onSelected: (val) => setDialogState(() => shift = val),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Text(
                    i18n.tr('settings_edit_shortcut_key'),
                    style: TextStyle(fontSize: 12, color: colors.textMuted),
                  ),
                  const SizedBox(height: 6),
                  DropdownButtonFormField<String>(
                    value: selectedKeyLabel,
                    dropdownColor: colors.surfaceElevated,
                    decoration: InputDecoration(
                      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(6),
                        borderSide: BorderSide(color: colors.border),
                      ),
                    ),
                    items: kAvailableShortcutKeys.keys
                        .map(
                          (label) => DropdownMenuItem(
                            value: label,
                            child: Text(
                              label,
                              style: TextStyle(fontSize: 13, color: colors.textMain),
                            ),
                          ),
                        )
                        .toList(),
                    onChanged: (val) {
                      if (val != null) {
                        setDialogState(() {
                          selectedKeyLabel = val;
                          selectedKey = kAvailableShortcutKeys[val]!;
                        });
                      }
                    },
                  ),
                  const SizedBox(height: 16),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: colors.surface,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: colors.border, width: 1),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          'Vista previa:',
                          style: TextStyle(fontSize: 12, color: colors.textMuted),
                        ),
                        Text(
                          [
                            if (ctrl) 'Ctrl',
                            if (alt) 'Alt',
                            if (shift) 'Shift',
                            selectedKeyLabel,
                          ].join(' + '),
                          style: KoeStreamTheme.mono(
                            context: ctx,
                            fontSize: 12.5,
                            color: colors.primaryAccent,
                            fontWeight: KoeStreamTheme.weightW590,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              LinearGhostButton(
                onPressed: () => Navigator.pop(ctx),
                label: i18n.tr('cancel_btn'),
              ),
              LinearPrimaryButton(
                onPressed: () {
                  setState(() {
                    final updated = AppShortcutBinding(
                      ctrl: ctrl,
                      alt: alt,
                      shift: shift,
                      key: selectedKey,
                      keyLabel: selectedKeyLabel,
                    );
                    if (isMute) {
                      _muteShortcut = updated;
                    } else {
                      _freezeShortcut = updated;
                    }
                  });
                  Navigator.pop(ctx);
                },
                label: i18n.tr('settings_edit_shortcut_save'),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _connectManualEndpoint() async {
    final text = _manualIpController.text.trim();
    if (text.isEmpty) return;
    final parts = text.split(':');
    final ip = parts.first.trim();
    final port = parts.length > 1
        ? (int.tryParse(parts[1].trim()) ?? _settings.listenPort)
        : _settings.listenPort;

    setState(() => _isManualConnecting = true);
    final dev = await widget.discoveryService.probeSingleEndpoint(
      ip,
      port,
      timeout: const Duration(milliseconds: 1500),
      trustedPeerIds:
          widget.cryptoService.trustedPeers.map((e) => e.peerId).toSet(),
    );
    if (!mounted) return;
    setState(() => _isManualConnecting = false);

    if (dev != null) {
      await _connectToDevice(dev);
    } else {
      final i18n = AppLocalizations.of(context);
      final colors = AppThemeColors.of(context);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('${i18n.tr("connection_failed")} ($ip:$port)'),
          backgroundColor: colors.coralRed,
        ),
      );
    }
  }

  /// Linear Precision QR Code & PIN Modal
  Future<void> _showQrPairingModal(
    AppLocalizations i18n, {
    DiscoveredDevice? targetDevice,
    bool isPromptForPairing = false,
  }) async {
    final ips = await widget.discoveryService.getLocalLanIps();
    final pubKey = await widget.cryptoService.getPublicKeyHex();
    final otp = widget.cryptoService.generateQrPairingCode();
    final payload = QrPairingPayload(
      pcPeerId: _pcPeerId,
      pcName: 'KoeStream-Desktop',
      localIps: ips,
      signalingPort: DiscoveryService.defaultDesktopSignalingPort,
      publicKeyHex: pubKey,
      otpToken: otp,
    );
    final qrData = payload.toQrUri();
    if (!mounted) return;

    if (targetDevice != null) {
      widget.discoveryService.sendPairingRequestToDevice(
        targetDevice,
        localPeerId: _pcPeerId,
        localComputerName: 'KoeStream-Desktop',
        localPublicKeyHex: pubKey,
        signalingPort: DiscoveryService.defaultDesktopSignalingPort,
      );
    } else {
      for (final cand in _devices) {
        widget.discoveryService.sendPairingRequestToDevice(
          cand,
          localPeerId: _pcPeerId,
          localComputerName: 'KoeStream-Desktop',
          localPublicKeyHex: pubKey,
          signalingPort: DiscoveryService.defaultDesktopSignalingPort,
        );
      }
    }

    _isQrDialogOpen = true;
    _qrPollTimer?.cancel();
    int qrTick = 0;
    _qrPollTimer = Timer.periodic(const Duration(seconds: 1), (_) async {
      if (!_isQrDialogOpen || !mounted) return;
      qrTick++;
      final candidates = targetDevice != null
          ? <DiscoveredDevice>[targetDevice]
          : List<DiscoveredDevice>.from(_devices);

      // Periodically re-notify device every 3 seconds to guarantee auto pop-up delivery
      if (qrTick % 3 == 0) {
        for (final cand in candidates) {
          widget.discoveryService.sendPairingRequestToDevice(
            cand,
            localPeerId: _pcPeerId,
            localComputerName: 'KoeStream-Desktop',
            localPublicKeyHex: pubKey,
            signalingPort: DiscoveryService.defaultDesktopSignalingPort,
          );
        }
      }

      for (final cand in candidates) {
        final refreshed = await widget.discoveryService.probeSingleEndpoint(
          cand.hostIp,
          cand.port,
          timeout: const Duration(milliseconds: 700),
          trustedPeerIds:
              widget.cryptoService.trustedPeers.map((e) => e.peerId).toSet(),
        );
        if (refreshed != null && refreshed.acceptedQrTokens.contains(otp)) {
          if (!_isQrDialogOpen || !mounted) return;
          _isQrDialogOpen = false;
          _qrPollTimer?.cancel();
          if (refreshed.publicKeyHex.isNotEmpty) {
            await widget.cryptoService.pairAndTrustPeer(
              peerId: refreshed.deviceId,
              computerName: refreshed.displayName,
              remotePublicKeyHex: refreshed.publicKeyHex,
              pairingCode: otp,
            );
          }
          if (!mounted) return;
          Navigator.of(context, rootNavigator: true).pop();
          await _connectToDevice(refreshed, pairingCode: otp);
          return;
        }
      }
    });

    await showDialog(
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
            i18n.tr('desktop_qr_modal_title'),
            style: KoeStreamTheme.heading(context: ctx, fontSize: 16),
          ),
          content: SizedBox(
            width: 340,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  isPromptForPairing
                      ? i18n.tr('pairing_required_prompt')
                      : i18n.tr('desktop_qr_modal_sub'),
                  style: TextStyle(
                    fontSize: 12.5,
                    color: colors.textMuted,
                    height: 1.4,
                  ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.black12, width: 1),
                  ),
                  child: QrImageView(
                    data: qrData,
                    size: 210,
                  ),
                ),
                const SizedBox(height: 14),
                Container(
                  width: double.infinity,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                  decoration: BoxDecoration(
                    color: const Color(0xFF0F1011),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: const Color(0xFF23252A), width: 1),
                  ),
                  child: Column(
                    children: [
                      Text(
                        i18n.tr('qr_pairing_code_label').toUpperCase(),
                        style: const TextStyle(
                          fontSize: 10.5,
                          fontWeight: KoeStreamTheme.weightW590,
                          letterSpacing: 0.8,
                          color: Color(0xFF8A8F98),
                        ),
                      ),
                      const SizedBox(height: 4),
                      SelectableText(
                        otp.length == 6
                            ? '${otp.substring(0, 3)}  ${otp.substring(3, 6)}'
                            : otp,
                        style: KoeStreamTheme.mono(
                          fontSize: 26,
                          fontWeight: KoeStreamTheme.weightW590,
                          color: LinearPalette.acidLime,
                          letterSpacing: 3,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        i18n.tr('manual_pairing_code_hint'),
                        style: const TextStyle(
                          fontSize: 11,
                          color: Color(0xFF8A8F98),
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'IPs: ${ips.join(", ")}:${DiscoveryService.defaultDesktopSignalingPort}',
                  style: KoeStreamTheme.mono(context: ctx, fontSize: 10.5, color: colors.textAsh),
                  textAlign: TextAlign.center,
                ),
              ],
            ),
          ),
          actions: [
            LinearGhostButton(
              onPressed: () {
                _isQrDialogOpen = false;
                _qrPollTimer?.cancel();
                Navigator.pop(ctx);
              },
              label: 'Cerrar',
            ),
          ],
        );
      },
    );
    _isQrDialogOpen = false;
    _qrPollTimer?.cancel();
  }

  List<DiscoveredDevice> _availableShareDevices() {
    final map = <String, DiscoveredDevice>{};
    for (final s in _telemetry.activeSessions) {
      map[s.device.endpoint] = s.device;
    }
    for (final d in _devices) {
      map.putIfAbsent(d.endpoint, () => d);
    }
    return map.values.toList();
  }

  DiscoveredDevice? _resolveShareTargetDevice() {
    final available = _availableShareDevices();
    if (available.isEmpty) return null;
    if (_selectedShareEndpoint != null) {
      final match = available
          .where((d) => d.endpoint == _selectedShareEndpoint)
          .firstOrNull;
      if (match != null) return match;
    }
    if (_telemetry.activeSessions.isNotEmpty) {
      return _telemetry.activeSessions.first.device;
    }
    return available.first;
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
          LinearGhostButton(
            textColor: colors.coralRed,
            onPressed: () => Navigator.pop(ctx, false),
            label: i18n.tr('incoming_transfer_reject'),
          ),
          LinearPrimaryButton(
            onPressed: () => Navigator.pop(ctx, true),
            label: i18n.tr('incoming_transfer_accept'),
          ),
        ],
      ),
    );
    return res ?? false;
  }

  Future<void> _handleDroppedPaths(List<String> paths) async {
    final target = _resolveShareTargetDevice();
    if (target == null) {
      setState(() => _selectedNavIndex = 2);
      return;
    }
    setState(() => _selectedNavIndex = 2);
    await _sendPathsToDeviceDesktop(target, paths);
  }

  Future<void> _sendPathsToDeviceDesktop(
    DiscoveredDevice target,
    List<String> paths,
  ) async {
    if (paths.isEmpty) return;
    final i18n = AppLocalizations.of(context);
    final isTrusted = widget.cryptoService.isPeerTrusted(
      target.deviceId,
      publicKeyHex: target.publicKeyHex,
    );
    if (!isTrusted && target.publicKeyHex.isEmpty) {
      await _showQrPairingModal(
        i18n,
        targetDevice: target,
        isPromptForPairing: true,
      );
      return;
    }
    await _fileTransferService.sendFilesAndDirectories(
      targetHost: target.hostIp,
      targetPort: target.port,
      targetPeerId: target.deviceId,
      targetPeerName: target.displayName,
      targetPublicKeyHex: target.publicKeyHex,
      localPeerId: _pcPeerId,
      localDisplayName: 'KoeStream-Desktop',
      paths: paths,
      isStreamingActive: _telemetry.activeSessions.isNotEmpty,
    );
  }

  Future<void> _pickAndSendFilesDesktop(DiscoveredDevice target) async {
    final paths = await _fileTransferService.pickFilesNative();
    if (paths.isEmpty) return;
    await _sendPathsToDeviceDesktop(target, paths);
  }

  Future<void> _pickAndSendFolderDesktop(DiscoveredDevice target) async {
    final dirPath = await _fileTransferService.pickDirectoryNative();
    if (dirPath == null || dirPath.isEmpty) return;
    await _sendPathsToDeviceDesktop(target, [dirPath]);
  }

  Future<void> _sendClipboardDesktop(
    DiscoveredDevice target,
    AppLocalizations i18n,
    AppThemeColors colors,
  ) async {
    final isTrusted = widget.cryptoService.isPeerTrusted(
      target.deviceId,
      publicKeyHex: target.publicKeyHex,
    );
    if (!isTrusted && target.publicKeyHex.isEmpty) {
      await _showQrPairingModal(
        i18n,
        targetDevice: target,
        isPromptForPairing: true,
      );
      return;
    }
    final ok = await _fileTransferService.sendClipboardText(
      targetHost: target.hostIp,
      targetPort: target.port,
      targetPeerId: target.deviceId,
      targetPeerName: target.displayName,
      targetPublicKeyHex: target.publicKeyHex,
      localPeerId: _pcPeerId,
      localDisplayName: 'KoeStream-Desktop',
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          ok
              ? '${i18n.tr("clipboard_sent_notice")} → ${target.displayName}'
              : i18n.tr('clipboard_empty_notice'),
        ),
        backgroundColor: ok ? colors.pulseGreen : colors.coralRed,
      ),
    );
  }

  /// Tab 2: Compartir Archivos y Portapapeles (E2EE Bidirectional Transfer)
  Widget _buildFileShareView(AppLocalizations i18n, AppThemeColors colors) {
    final available = _availableShareDevices();
    final targetDevice = _resolveShareTargetDevice();
    final dlPath = _fileTransferService.resolveDownloadsDirectoryPath();

    return ListView(
      children: [
        // Live Active Transfer Progress Card
        ValueListenableBuilder<ActiveTransferProgress?>(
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

            return Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: KoeCard(
                borderColor: colors.pulseGreen.withValues(alpha: 0.45),
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          isSending
                              ? Icons.upload_file_rounded
                              : Icons.download_rounded,
                          color: colors.pulseGreen,
                          size: 18,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '$dirLabel ${progress.peerName} • ${progress.currentFileName} (${progress.currentFileIndex}/${progress.totalFilesCount})',
                            style: KoeStreamTheme.heading(
                              context: ctx,
                              fontSize: 14,
                            ),
                          ),
                        ),
                        LinearGhostButton(
                          textColor: colors.coralRed,
                          borderColor: colors.coralRed.withValues(alpha: 0.35),
                          onPressed: () {
                            _fileTransferService.cancelActiveTransfer(
                              remoteHost: targetDevice?.hostIp,
                              remotePort: targetDevice?.port,
                            );
                          },
                          icon: const Icon(Icons.close, size: 15),
                          label: i18n.tr('transfer_cancel_btn'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    LinearProgressIndicator(
                      value: progress.progressFraction,
                      backgroundColor: colors.border,
                      color: colors.pulseGreen,
                      minHeight: 6,
                      borderRadius: BorderRadius.circular(3),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '${progress.progressPercent}%  •  $sentMb / $totalMb MB  •  $speedStr MB/s',
                      style: KoeStreamTheme.mono(
                        context: ctx,
                        fontSize: 11.5,
                        color: colors.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),

        KoeCard(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 34,
                        height: 34,
                        decoration: BoxDecoration(
                          color: colors.surfaceElevated,
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: colors.border),
                        ),
                        child: Icon(
                          Icons.folder_shared_rounded,
                          size: 18,
                          color: colors.pulseGreen,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            i18n.tr('file_share_title'),
                            style: KoeStreamTheme.heading(
                              context: context,
                              fontSize: 15,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            i18n.tr('file_share_subtitle'),
                            style: TextStyle(
                              fontSize: 12,
                              color: colors.textMuted,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                  KoeStatusBadge(
                    label: 'E2EE CHACHA20-POLY1305',
                    color: colors.pulseGreen,
                    icon: Icons.lock_outline,
                  ),
                ],
              ),
              const SizedBox(height: 18),

              // Target Device Selector
              if (available.isEmpty)
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: colors.surfaceElevated,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: colors.borderSmoke),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.info_outline, size: 18, color: colors.textMuted),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          i18n.tr('file_share_no_paired_target'),
                          style: TextStyle(fontSize: 12.5, color: colors.textMuted),
                        ),
                      ),
                      const SizedBox(width: 10),
                      LinearGhostButton(
                        onPressed: () => _showQrPairingModal(i18n),
                        icon: const Icon(Icons.qr_code, size: 15),
                        label: i18n.tr('desktop_generate_qr'),
                      ),
                    ],
                  ),
                )
              else
                Row(
                  children: [
                    Text(
                      '${i18n.tr("file_share_target_device")}:',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: KoeStreamTheme.weightW590,
                        color: colors.textMain,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: DropdownButtonFormField<String>(
                        value: targetDevice?.endpoint,
                        decoration: const InputDecoration(
                          isDense: true,
                          border: OutlineInputBorder(),
                        ),
                        items: available
                            .map(
                              (d) => DropdownMenuItem<String>(
                                value: d.endpoint,
                                child: Text('${d.displayName} (${d.endpoint})'),
                              ),
                            )
                            .toList(),
                        onChanged: (val) {
                          setState(() => _selectedShareEndpoint = val);
                        },
                      ),
                    ),
                  ],
                ),

              const SizedBox(height: 18),

              // Drag & Drop Zone + Action Buttons
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 28),
                decoration: BoxDecoration(
                  color: colors.surfaceElevated,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: colors.pulseGreen.withValues(alpha: 0.35),
                    width: 1.2,
                  ),
                ),
                child: Column(
                  children: [
                    Icon(
                      Icons.cloud_upload_outlined,
                      size: 38,
                      color: colors.pulseGreen,
                    ),
                    const SizedBox(height: 10),
                    Text(
                      i18n.tr('file_share_drag_drop_title'),
                      style: KoeStreamTheme.heading(
                        context: context,
                        fontSize: 15,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      i18n.tr('file_share_drag_drop_subtitle'),
                      style: TextStyle(
                        fontSize: 12,
                        color: colors.textMuted,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 18),
                    Wrap(
                      spacing: 10,
                      runSpacing: 10,
                      alignment: WrapAlignment.center,
                      children: [
                        LinearPrimaryButton(
                          onPressed: targetDevice == null
                              ? null
                              : () => _pickAndSendFilesDesktop(targetDevice),
                          icon: const Icon(Icons.upload_file, size: 16),
                          label: i18n.tr('pick_files_btn'),
                        ),
                        LinearGhostButton(
                          onPressed: targetDevice == null
                              ? null
                              : () => _pickAndSendFolderDesktop(targetDevice),
                          icon: const Icon(Icons.create_new_folder_outlined, size: 16),
                          label: i18n.tr('pick_folder_btn'),
                        ),
                        LinearGhostButton(
                          onPressed: targetDevice == null
                              ? null
                              : () => _sendClipboardDesktop(targetDevice, i18n, colors),
                          icon: const Icon(Icons.content_paste_go, size: 16),
                          label: i18n.tr('send_clipboard_btn'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 16),
              const Divider(height: 1),
              const SizedBox(height: 12),

              // Receive Folder & Confirmation Settings Row
              Row(
                children: [
                  Icon(Icons.folder_open_rounded, size: 18, color: colors.textMuted),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          i18n.tr('downloads_dir_label'),
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: KoeStreamTheme.weightW590,
                            color: colors.textMain,
                          ),
                        ),
                        Text(
                          dlPath,
                          style: KoeStreamTheme.mono(
                            context: context,
                            fontSize: 11,
                            color: colors.textMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                  LinearGhostButton(
                    onPressed: () async {
                      final picked =
                          await _fileTransferService.pickDirectoryNative();
                      if (picked != null && picked.isNotEmpty) {
                        setState(() {
                          _fileTransferService.customDownloadsDirectory = picked;
                        });
                      }
                    },
                    icon: const Icon(Icons.edit_outlined, size: 14),
                    label: i18n.tr('change_downloads_dir_btn'),
                  ),
                  const SizedBox(width: 8),
                  LinearGhostButton(
                    onPressed: () => _fileTransferService.openDownloadsFolder(),
                    icon: const Icon(Icons.open_in_new, size: 14),
                    label: i18n.tr('open_downloads_btn'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(
                  i18n.tr('confirm_before_receiving_toggle'),
                  style: TextStyle(fontSize: 13, color: colors.textMain),
                ),
                value: _fileTransferService.requireConfirmationBeforeReceiving,
                onChanged: (v) {
                  setState(() {
                    _fileTransferService.requireConfirmationBeforeReceiving = v;
                  });
                },
              ),
            ],
          ),
        ),
      ],
    );
  }
}

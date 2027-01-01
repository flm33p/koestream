import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import '../../features/settings/shortcuts_editor.dart';
import '../stt/dictation_controller.dart';
import '../updater/update_controller.dart';
import 'koestream_client.dart';

/// Single scenario specification for the automated real-device benchmark suite.
class BenchmarkScenarioSpec {
  final FfiStreamingProtocol protocol;
  final FfiSecurityMode securityMode;
  final FfiRtspTransportMode rtspTransport;
  final int width;
  final int height;
  final int fps;

  const BenchmarkScenarioSpec({
    required this.protocol,
    required this.securityMode,
    this.rtspTransport = FfiRtspTransportMode.udpUnicast,
    this.width = 0,
    this.height = 0,
    this.fps = 0,
  });

  String get protocolLabel {
    return switch (protocol) {
      FfiStreamingProtocol.webRtc => 'WebRTC',
      FfiStreamingProtocol.rtsp =>
        rtspTransport == FfiRtspTransportMode.tcpInterleaved
            ? 'RTSP-TCP'
            : 'RTSP-UDP',
      FfiStreamingProtocol.srt => 'SRT',
    };
  }

  String get securityLabel =>
      securityMode == FfiSecurityMode.zeroTrustPqc ? 'ZeroTrustPqc' : 'Open';

  String get resolutionLabel =>
      (width > 0 && height > 0 && fps > 0) ? '${width}x$height@$fps' : 'current';

  String get shortLabel => '$protocolLabel · $securityLabel'
      '${resolutionLabel == "current" ? "" : " · $resolutionLabel"}';
}

/// Live progress snapshot emitted while [DesktopController.runBenchmarkSuite] runs.
class BenchmarkSuiteProgress {
  final int currentIndex; // 1-based
  final int total;
  final String currentLabel;
  final String phase; // 'configuring' | 'warmup' | 'measuring' | 'restoring'
  final int remainingSecs;
  final List<Map<String, dynamic>> completedResults;

  const BenchmarkSuiteProgress({
    required this.currentIndex,
    required this.total,
    required this.currentLabel,
    required this.phase,
    required this.remainingSecs,
    required this.completedResults,
  });
}

/// ChangeNotifier controller backing the Desktop UI (Devices, A/V Monitor,
/// File Share, Settings) over the `koestream-ffi` Rust core.
class DesktopController extends ChangeNotifier {
  final KoeStreamBackend backend;

  bool _initialized = false;
  bool _isScanning = false;
  bool _adbMissing = false;
  bool _requirePqcOverUsb = false;
  bool _sidebarCollapsed = false;
  bool _minimizeToTray = false;
  double? _windowWidth;
  double? _windowHeight;
  bool _windowMaximized = false;
  bool _autoConnectPaired = true;
  bool _vcamKeepAlive = true;
  bool _confirmIncomingTransfers = true;
  bool _dismissedVirtualMicGuide = false;
  bool _virtualMicGuideShownThisSession = false;
  int _firstConnectGuideSeq = 0;
  bool _isConnecting = false;
  late final UpdateController updateController = UpdateController(
    onPersist: (_, __) => unawaited(_saveSettings()),
  );
  late final DictationController dictationController = DictationController(
    backend: backend,
    onPersist: () => unawaited(_saveSettings()),
  );
  int _selectedTabIndex = 0;

  // Video transforms
  int _rotationQuarters = 0;
  bool _mirrorVideo = false;
  bool _freezeVideo = false;
  bool _coverPreview = false;

  // Audio controls
  int _audioGainPct = 100;
  bool _audioMuted = false;
  bool _monitorOnSpeakers = false;
  String? _selectedAudioOutputId;

  // Customizable shortcuts
  AppShortcutBinding muteShortcut = const AppShortcutBinding(
    key: LogicalKeyboardKey.keyM,
    keyLabel: 'M',
  );
  AppShortcutBinding freezeShortcut = const AppShortcutBinding(
    key: LogicalKeyboardKey.keyV,
    keyLabel: 'V',
  );
  AppShortcutBinding dictationShortcut = const AppShortcutBinding(
    key: LogicalKeyboardKey.keyD,
    keyLabel: 'D',
  );

  // Runtime state from Rust
  FfiNodeIdentityInfo? _identity;
  List<FfiDiscoveredDevice> _devices = const [];
  List<FfiAdbDevice> _usbDevices = const [];
  List<FfiTrustedPeer> _trustedPeers = const [];
  FfiVirtualDriverStatus _driverStatus = const FfiVirtualDriverStatus(
    vcamAvailable: false,
    vcamBackendName: 'None',
    virtualAudioAvailable: false,
    virtualAudioDeviceName: '',
    audioOutputs: [],
  );
  FfiStreamTelemetry _telemetry = FfiStreamTelemetry(
    connected: false,
    serverRunning: false,
    activeClients: 0,
    fps: 0,
    bitrateKbps: 0,
    rttMs: 0,
    packetLossPct: 0,
    jitterMs: 0,
    audioVuRms: 0,
    activeUri: '',
    cipherSuite: '',
    packetsSent: BigInt.zero,
    packetsReceived: BigInt.zero,
    keyframeRequests: BigInt.zero,
  );
  FfiPreviewFrame? _latestPreviewFrame;
  FfiTransferProgress? _activeTransfer;
  FfiTransferProgress? _lastCompletedTransfer;
  int _completedTransferSeq = 0;
  FfiClipboardNotice? _lastClipboardNotice;
  int _clipboardNoticeSeq = 0;
  String? _lastError;
  bool _lastConnectRequiredPairing = false;
  String? _connectedEndpoint;
  String? _connectedDeviceId;
  PeerVersionStatus? _peerVersionStatus;
  bool _peerVersionBannerDismissed = false;
  bool _wasTelemetryConnected = false;
  Timer? _reconnectTimer;
  final Set<String> _suppressedAutoConnectIds = {};
  final Map<String, DateTime> _lastAutoConnectAttempt = {};

  // Real-device 10s live benchmark recorder & automated suite
  bool _isBenchmarking = false;
  bool _benchmarkCancelled = false;
  int _benchmarkRemainingSecs = 0;
  String? _lastBenchmarkSummary;
  String? _lastBenchmarkJson;
  BenchmarkSuiteProgress? _suiteProgress;
  List<Map<String, dynamic>> _lastSuiteResults = const [];
  Timer? _benchmarkTimer;
  final List<double> _benchRtt = [];
  final List<double> _benchJitter = [];
  final List<double> _benchFps = [];
  final List<double> _benchBitrate = [];
  final List<double> _benchLoss = [];

  final List<StreamSubscription<dynamic>> _subs = [];

  DesktopController({required this.backend});

  // Getters
  bool get initialized => _initialized;
  bool get isScanning => _isScanning;
  bool get adbMissing => _adbMissing;
  bool get requirePqcOverUsb => _requirePqcOverUsb;
  bool get sidebarCollapsed => _sidebarCollapsed;
  bool get minimizeToTray => _minimizeToTray;
  bool get autoConnectPaired => _autoConnectPaired;
  bool get vcamKeepAlive => _vcamKeepAlive;
  bool get confirmIncomingTransfers => _confirmIncomingTransfers;
  bool get dismissedVirtualMicGuide => _dismissedVirtualMicGuide;
  int get firstConnectGuideSeq => _firstConnectGuideSeq;
  int get selectedTabIndex => _selectedTabIndex;
  int get rotationQuarters => _rotationQuarters;
  bool get mirrorVideo => _mirrorVideo;
  bool get freezeVideo => _freezeVideo;
  bool get coverPreview => _coverPreview;
  int get audioGainPct => _audioGainPct;
  bool get audioMuted => _audioMuted;
  bool get monitorOnSpeakers => _monitorOnSpeakers;
  String? get selectedAudioOutputId => _selectedAudioOutputId;
  FfiNodeIdentityInfo? get identity => _identity;
  List<FfiDiscoveredDevice> get devices => _devices;
  List<FfiAdbDevice> get usbDevices => _usbDevices;
  List<FfiTrustedPeer> get trustedPeers => _trustedPeers;
  FfiVirtualDriverStatus get driverStatus => _driverStatus;
  FfiStreamTelemetry get telemetry => _telemetry;
  FfiPreviewFrame? get latestPreviewFrame => _latestPreviewFrame;
  FfiTransferProgress? get activeTransfer => _activeTransfer;
  FfiTransferProgress? get lastCompletedTransfer => _lastCompletedTransfer;
  int get completedTransferSeq => _completedTransferSeq;
  FfiClipboardNotice? get lastClipboardNotice => _lastClipboardNotice;
  int get clipboardNoticeSeq => _clipboardNoticeSeq;
  String? get lastError => _lastError;
  bool get lastConnectRequiredPairing => _lastConnectRequiredPairing;
  String? get connectedEndpoint => _connectedEndpoint;
  PeerVersionStatus? get peerVersionStatus => _peerVersionStatus;
  bool get peerVersionBannerDismissed => _peerVersionBannerDismissed;
  bool get isConnected => _telemetry.connected || _connectedEndpoint != null;
  bool get isBenchmarking => _isBenchmarking;
  int get benchmarkRemainingSecs => _benchmarkRemainingSecs;
  String? get lastBenchmarkSummary => _lastBenchmarkSummary;
  String? get lastBenchmarkJson => _lastBenchmarkJson;
  BenchmarkSuiteProgress? get suiteProgress => _suiteProgress;
  List<Map<String, dynamic>> get lastSuiteResults => _lastSuiteResults;
  bool get canShareFiles => isConnected || _trustedPeers.isNotEmpty;
  String? get fileShareTargetLabel =>
      _connectedEndpoint ??
      (_trustedPeers.isNotEmpty ? _trustedPeers.first.computerName : null);

  Future<void> initialize() async {
    if (_initialized) return;
    try {
      await backend.initialize();
      await _loadSettings();
      _identity = await backend.initNode(
        peerId: '',
        displayName: 'KoeStream Desktop',
      );
      _driverStatus = await backend.getVirtualDriverStatus();
      _syncSelectedAudioOutput();
      _trustedPeers = await backend.listTrustedPeers();
      await backend.startDiscovery(beaconPort: 8766);
      await _syncVideoTransforms();
      await _syncAudioControls();
      if (_selectedAudioOutputId != null) {
        final idx = _driverStatus.audioOutputs
            .indexWhere((d) => d.id == _selectedAudioOutputId);
        if (idx >= 0) {
          backend.setAudioOutputIndex(index: idx).catchError((_) {});
        }
      }

      _subs.add(backend.subscribeTelemetry().listen((t) {
        _telemetry = t;
        if (_isBenchmarking && t.connected) {
          _benchRtt.add(t.rttMs);
          _benchJitter.add(t.jitterMs);
          _benchFps.add(t.fps);
          _benchBitrate.add(t.bitrateKbps);
          _benchLoss.add(t.packetLossPct);
        }
        if (t.connected) {
          if (!_wasTelemetryConnected) {
            _maybeTriggerVirtualMicGuide();
          }
          _wasTelemetryConnected = true;
          _reconnectTimer?.cancel();
          _reconnectTimer = null;
        } else if (_wasTelemetryConnected) {
          final droppedId = _connectedDeviceId;
          _wasTelemetryConnected = false;
          _connectedEndpoint = null;
          _connectedDeviceId = null;
          _peerVersionStatus = null;
          _peerVersionBannerDismissed = false;
          _latestPreviewFrame = null;
          if (_autoConnectPaired &&
              (droppedId == null ||
                  !_suppressedAutoConnectIds.contains(droppedId))) {
            if (droppedId != null) {
              _lastAutoConnectAttempt.remove(droppedId);
            }
            _scheduleMicroDropReconnect();
          }
        }
        notifyListeners();
      }));
      _subs.add(backend.subscribeDiscoveredDevices().listen((list) {
        _devices = list;
        final presentIds = list.map((d) => d.deviceId).toSet();
        _suppressedAutoConnectIds.removeWhere((id) => !presentIds.contains(id));
        _lastAutoConnectAttempt.removeWhere((id, _) => !presentIds.contains(id));
        notifyListeners();
        unawaited(_maybeAutoConnectPaired(list));
      }));
      _subs.add(backend.subscribePreviewFrames().listen((frame) {
        if (_selectedTabIndex == 1 && !_freezeVideo) {
          _latestPreviewFrame = frame;
          notifyListeners();
        }
      }));
      _subs.add(backend.subscribeTransferProgress().listen((prog) {
        if (prog == null) {
          _activeTransfer = null;
        } else if (prog.state == 'completed') {
          _lastCompletedTransfer = prog;
          _completedTransferSeq++;
          _activeTransfer = null;
        } else {
          _activeTransfer = prog;
        }
        notifyListeners();
      }));
      await backend.setConfirmIncomingTransfers(
        enabled: _confirmIncomingTransfers,
      );
      _subs.add(backend.subscribeClipboardNotices().listen((notice) {
        _lastClipboardNotice = notice;
        _clipboardNoticeSeq++;
        Clipboard.setData(ClipboardData(text: notice.text)).catchError((_) {});
        notifyListeners();
      }));
      _initialized = true;
      updateController.maybeAutoCheck();
      unawaited(dictationController.initialize());
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  /// Selects the active sidebar tab and gates preview frame forwarding.
  Future<void> selectTab(int index) async {
    if (_selectedTabIndex == index) return;
    _selectedTabIndex = index;
    final previewActive = index == 1;
    try {
      await backend.setPreviewEnabled(enabled: previewActive);
    } catch (_) {}
    notifyListeners();
  }

  Future<void> scanNetwork() async {
    _isScanning = true;
    _lastError = null;
    notifyListeners();
    try {
      final found = await backend.scanNetwork(controlPort: 8765);
      if (found.isNotEmpty) {
        _devices = found;
      } else {
        _devices = await backend.listDiscoveredDevices();
      }
    } catch (e) {
      _lastError = e.toString();
    } finally {
      _isScanning = false;
      notifyListeners();
    }
  }

  bool _isAdbMissingError(Object e) {
    final msg = e.toString().toLowerCase();
    return msg.contains('failed to invoke adb') ||
        msg.contains('program not found') ||
        msg.contains('no such file');
  }

  bool _isPairingRequiredError(Object e) {
    final msg = e.toString().toLowerCase();
    return msg.contains('pairing required') ||
        msg.contains('not paired') ||
        msg.contains('untrusted peer') ||
        msg.contains('provide 6-digit pin');
  }

  void clearLastError() {
    if (_lastError == null && !_lastConnectRequiredPairing) return;
    _lastError = null;
    _lastConnectRequiredPairing = false;
    notifyListeners();
  }

  Future<void> refreshUsbDevices() async {
    try {
      _usbDevices = await backend.listUsbAdbDevices();
      _adbMissing = false;
      _lastError = null;
    } catch (e) {
      if (_isAdbMissingError(e)) {
        _adbMissing = true;
        _usbDevices = const [];
        _lastError = null;
      } else {
        _adbMissing = false;
        _lastError = e.toString();
      }
    }
    notifyListeners();
  }

  /// Opens Google's official Android Platform-Tools download page.
  Future<void> openAdbDownloadPage() async {
    if (kIsWeb || Platform.environment.containsKey('FLUTTER_TEST')) return;
    const url = 'https://developer.android.com/tools/releases/platform-tools';
    try {
      if (Platform.isWindows) {
        await Process.run('cmd', ['/c', 'start', '', url]);
      } else if (Platform.isLinux) {
        await Process.run('xdg-open', [url]);
      }
    } catch (_) {}
  }

  /// Launches an interactive terminal running `winget install --id Google.PlatformTools -e`
  /// ONLY after explicit user confirmation in the UI dialog.
  Future<void> launchAdbWingetInstall() async {
    if (kIsWeb ||
        !Platform.isWindows ||
        Platform.environment.containsKey('FLUTTER_TEST')) {
      return;
    }
    try {
      await Process.start(
        'cmd',
        ['/c', 'start', 'cmd', '/k', 'winget install --id Google.PlatformTools -e'],
      );
    } catch (_) {}
  }

  Future<void> setRequirePqcOverUsb(bool value) async {
    _requirePqcOverUsb = value;
    unawaited(_saveSettings());
    notifyListeners();
  }

  Future<bool> connectUsb(
    FfiAdbDevice? device, {
    bool? requirePqcOverride,
  }) async {
    _lastError = null;
    _lastConnectRequiredPairing = false;
    notifyListeners();
    try {
      await backend.enableUsbAdbTunnel(
        serial: device?.serial,
        controlPort: 8765,
        rtspPort: 8554,
        reverseSignalingPort: 8767,
      );
      await backend.connectToDevice(
        ip: '127.0.0.1',
        controlPort: 8765,
        isUsb: true,
        requirePqcOverUsb: requirePqcOverride ?? _requirePqcOverUsb,
      );
      _wasTelemetryConnected = false;
      _adbMissing = false;
      _connectedEndpoint = '127.0.0.1:8765';
      _peerVersionStatus = backend.getPeerVersionStatus();
      _peerVersionBannerDismissed = false;
      await backend.setPreviewEnabled(enabled: _selectedTabIndex == 1);
      _maybeTriggerVirtualMicGuide();
      notifyListeners();
      return true;
    } catch (e) {
      if (_isAdbMissingError(e)) {
        _adbMissing = true;
      }
      if (_isPairingRequiredError(e)) {
        _lastConnectRequiredPairing = true;
        _lastError = null;
      } else {
        final low = e.toString().toLowerCase();
        if (low.contains('tls handshake eof') ||
            low.contains('unexpected eof') ||
            low.contains('connection refused')) {
          _lastError = 'usb_server_not_running';
        } else {
          _lastError = e.toString();
        }
      }
      notifyListeners();
      return false;
    }
  }

  Future<void> refreshTrustedPeers() async {
    try {
      _trustedPeers = await backend.listTrustedPeers();
      notifyListeners();
    } catch (_) {}
  }

  Future<void> _maybeAutoConnectPaired(List<FfiDiscoveredDevice> list) async {
    if (!_autoConnectPaired || isConnected || _isConnecting || list.isEmpty) {
      return;
    }
    try {
      _trustedPeers = await backend.listTrustedPeers();
    } catch (_) {
      return;
    }
    if (_trustedPeers.isEmpty) return;
    final trustedIds = _trustedPeers.map((p) => p.peerId).toSet();
    final now = DateTime.now();
    for (final d in list) {
      if (!trustedIds.contains(d.deviceId)) continue;
      if (_suppressedAutoConnectIds.contains(d.deviceId)) continue;
      final lastAttempt = _lastAutoConnectAttempt[d.deviceId];
      if (lastAttempt != null && now.difference(lastAttempt).inSeconds < 5) {
        continue;
      }
      _lastAutoConnectAttempt[d.deviceId] = now;
      await connectToDevice(
        ip: d.ip,
        controlPort: d.controlPort,
        deviceId: d.deviceId,
      );
      return;
    }
  }

  Future<bool> connectToDevice({
    required String ip,
    required int controlPort,
    String? otpToken,
    String? deviceId,
  }) async {
    if (_isConnecting) return false;
    _isConnecting = true;
    _lastError = null;
    _lastConnectRequiredPairing = false;
    notifyListeners();
    try {
      await backend.connectToDevice(
        ip: ip,
        controlPort: controlPort,
        otpToken: otpToken,
        isUsb: false,
        requirePqcOverUsb: false,
      );
      _wasTelemetryConnected = false;
      _connectedEndpoint = '$ip:$controlPort';
      String? resolvedId = deviceId;
      if (resolvedId == null) {
        for (final d in _devices) {
          if (d.ip == ip && d.controlPort == controlPort) {
            resolvedId = d.deviceId;
            break;
          }
        }
      }
      _connectedDeviceId = resolvedId;
      if (resolvedId != null) {
        _suppressedAutoConnectIds.remove(resolvedId);
      }
      _trustedPeers = await backend.listTrustedPeers();
      _peerVersionStatus = backend.getPeerVersionStatus();
      _peerVersionBannerDismissed = false;
      await backend.setPreviewEnabled(enabled: _selectedTabIndex == 1);
      _maybeTriggerVirtualMicGuide();
      notifyListeners();
      return true;
    } catch (e) {
      if (_isPairingRequiredError(e)) {
        _lastConnectRequiredPairing = true;
        _lastError = null;
      } else {
        _lastError = e.toString();
      }
      notifyListeners();
      return false;
    } finally {
      _isConnecting = false;
    }
  }

  void _scheduleMicroDropReconnect() {
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(const Duration(milliseconds: 1500), () {
      _reconnectTimer = null;
      if (!isConnected && !_isConnecting && _autoConnectPaired) {
        unawaited(_maybeAutoConnectPaired(_devices));
      }
    });
  }

  Future<void> disconnect() async {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _cancelBenchmark();
    if (_connectedDeviceId != null) {
      _suppressedAutoConnectIds.add(_connectedDeviceId!);
    }
    try {
      await backend.disconnectDevice();
    } catch (_) {}
    _wasTelemetryConnected = false;
    _connectedEndpoint = null;
    _connectedDeviceId = null;
    _peerVersionStatus = null;
    _peerVersionBannerDismissed = false;
    _latestPreviewFrame = null;
    notifyListeners();
  }

  void dismissPeerVersionBanner() {
    _peerVersionBannerDismissed = true;
    notifyListeners();
  }

  Future<FfiQrPairingData?> generateQrPairing() async {
    try {
      return await backend.generateQrPairing(signalingPort: 8767);
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return null;
    }
  }

  Future<void> rotate90() async {
    _rotationQuarters = (_rotationQuarters + 1) % 4;
    await _syncVideoTransforms();
  }

  Future<void> resetRotation() async {
    _rotationQuarters = 0;
    await _syncVideoTransforms();
  }

  Future<void> toggleMirror() async {
    _mirrorVideo = !_mirrorVideo;
    await _syncVideoTransforms();
  }

  Future<void> toggleFreeze() async {
    _freezeVideo = !_freezeVideo;
    await _syncVideoTransforms();
  }

  void toggleCoverPreview() {
    _coverPreview = !_coverPreview;
    unawaited(_saveSettings());
    notifyListeners();
  }

  Future<void> _syncVideoTransforms() async {
    try {
      await backend.setVideoTransforms(
        rotationQuarters: _rotationQuarters,
        mirror: _mirrorVideo,
        freeze: _freezeVideo,
      );
    } catch (_) {}
    unawaited(_saveSettings());
    notifyListeners();
  }

  Future<void> setAudioGain(int gainPct) async {
    _audioGainPct = gainPct.clamp(0, 400);
    await _syncAudioControls();
  }

  Future<void> toggleMuteAudio() async {
    _audioMuted = !_audioMuted;
    await _syncAudioControls();
  }

  Future<void> toggleMonitorOnSpeakers(bool value) async {
    _monitorOnSpeakers = value;
    await _syncAudioControls();
  }

  void _syncSelectedAudioOutput() {
    if (_driverStatus.audioOutputs.isEmpty) return;
    if (_selectedAudioOutputId != null &&
        _driverStatus.audioOutputs.any((d) => d.id == _selectedAudioOutputId)) {
      return;
    }
    if (_driverStatus.virtualAudioAvailable &&
        _driverStatus.virtualAudioDeviceName.isNotEmpty) {
      final match = _driverStatus.audioOutputs.where(
        (d) => d.name == _driverStatus.virtualAudioDeviceName,
      );
      if (match.isNotEmpty) {
        _selectedAudioOutputId = match.first.id;
        return;
      }
    }
    _selectedAudioOutputId = _driverStatus.audioOutputs.first.id;
  }

  void selectAudioOutput(String? id) {
    _selectedAudioOutputId = id;
    if (id != null) {
      final idx = _driverStatus.audioOutputs.indexWhere((d) => d.id == id);
      backend.setAudioOutputIndex(index: idx).catchError((_) {});
    }
    unawaited(_saveSettings());
    notifyListeners();
  }

  Future<void> _syncAudioControls() async {
    try {
      await backend.setAudioControls(
        gainPct: _audioGainPct,
        muted: _audioMuted,
        monitorOnSpeakers: _monitorOnSpeakers,
      );
    } catch (_) {}
    unawaited(_saveSettings());
    notifyListeners();
  }

  Future<void> refreshVirtualDrivers() async {
    try {
      _driverStatus = await backend.getVirtualDriverStatus();
      _syncSelectedAudioOutput();
    } catch (_) {}
    notifyListeners();
  }

  Future<void> restartVirtualCamera() async {
    try {
      await backend.restartVirtualCamera();
    } catch (e) {
      _lastError = e.toString();
    }
    notifyListeners();
  }

  /// Registers/repairs the Windows DirectShow virtual camera filter under HKCU
  /// (no admin privileges required). Returns `null` on success, `'missing_dll'`
  /// if the filter DLL is not found, or an error description on failure.
  Future<String?> registerVirtualCamera() async {
    if (kIsWeb ||
        !Platform.isWindows ||
        Platform.environment.containsKey('FLUTTER_TEST')) {
      return 'unsupported';
    }
    try {
      final exeDir = File(Platform.resolvedExecutable).parent.path;
      final candidates = [
        '$exeDir\\koestream_vcam_filter.dll',
        '${Directory.current.path}\\native\\virtual_cam\\filter\\build\\Release\\koestream_vcam_filter.dll',
        '$exeDir\\..\\..\\..\\..\\..\\native\\virtual_cam\\filter\\build\\Release\\koestream_vcam_filter.dll',
      ];
      String? dllPath;
      for (final p in candidates) {
        if (File(p).existsSync()) {
          dllPath = File(p).absolute.path;
          break;
        }
      }
      if (dllPath == null) return 'missing_dll';
      final res = await Process.run('regsvr32', ['/s', dllPath]);
      if (res.exitCode != 0) {
        return 'exitCode=${res.exitCode}';
      }
      await refreshVirtualDrivers();
      await restartVirtualCamera();
      return null;
    } catch (e) {
      return e.toString();
    }
  }

  void _cancelBenchmark() {
    _benchmarkCancelled = true;
    _benchmarkTimer?.cancel();
    _benchmarkTimer = null;
    _isBenchmarking = false;
    _benchmarkRemainingSecs = 0;
    _suiteProgress = null;
  }

  void cancelBenchmarkSuite() {
    _cancelBenchmark();
    notifyListeners();
  }

  Future<void> copyLastBenchmarkJson() async {
    final jsonText = _lastBenchmarkJson;
    if (jsonText == null || jsonText.isEmpty) return;
    if (!kIsWeb && !Platform.environment.containsKey('FLUTTER_TEST')) {
      await Clipboard.setData(ClipboardData(text: jsonText));
    }
  }

  /// Opens a native Save File dialog so the user chooses where to save the benchmark JSON.
  /// Returns the saved path, `''` if cancelled, or `null` on error.
  Future<String?> saveBenchmarkJsonToFile() async {
    final jsonText = _lastBenchmarkJson;
    if (jsonText == null || jsonText.isEmpty) return null;
    if (kIsWeb || Platform.environment.containsKey('FLUTTER_TEST')) {
      return '';
    }
    try {
      String targetPath = '';
      if (Platform.isWindows) {
        const script = r'''
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
Add-Type -AssemblyName System.Windows.Forms
$d = New-Object System.Windows.Forms.SaveFileDialog
$d.Filter = "JSON Files (*.json)|*.json|All Files (*.*)|*.*"
$d.FileName = "koestream_real_benchmark.json"
$d.DefaultExt = "json"
if ($d.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
  Write-Output $d.FileName
}
''';
        final res = await Process.run(
          'powershell',
          ['-NoProfile', '-STA', '-Command', script],
          stdoutEncoding: utf8,
        );
        if (res.exitCode == 0) {
          targetPath = res.stdout.toString().trim();
        }
      } else if (Platform.isLinux) {
        final res = await Process.run(
          'zenity',
          [
            '--file-selection',
            '--save',
            '--confirm-overwrite',
            '--filename=koestream_real_benchmark.json',
          ],
        );
        if (res.exitCode == 0) {
          targetPath = res.stdout.toString().trim();
        }
      }
      if (targetPath.isEmpty) return '';
      final file = File(targetPath);
      await file.parent.create(recursive: true);
      await file.writeAsString(jsonText, encoding: utf8);
      return targetPath;
    } catch (_) {
      return null;
    }
  }

  /// Runs an automated multi-scenario real-device benchmark suite via PQC remote control.
  /// Restores the phone's original configuration in `finally` regardless of outcome.
  Future<List<Map<String, dynamic>>> runBenchmarkSuite({
    required List<BenchmarkScenarioSpec> scenarios,
    int warmupSeconds = 2,
    int measureSeconds = 10,
  }) async {
    if (_isBenchmarking || !isConnected || scenarios.isEmpty) return const [];
    final endpoint = _connectedEndpoint;
    if (endpoint == null || !endpoint.contains(':')) return const [];
    final epParts = endpoint.split(':');
    final targetIp = epParts.first.trim();
    final targetPort = int.tryParse(epParts.last.trim()) ?? 8765;
    final targetDeviceId = _connectedDeviceId;
    final isUsb = targetIp == '127.0.0.1';
    final medium = isUsb ? 'USB ADB' : 'Wi-Fi LAN';

    _isBenchmarking = true;
    _benchmarkCancelled = false;
    _lastSuiteResults = const [];
    _lastBenchmarkJson = null;
    _lastBenchmarkSummary = null;
    final results = <Map<String, dynamic>>[];

    try {
      for (var i = 0; i < scenarios.length; i++) {
        if (_benchmarkCancelled) break;
        final spec = scenarios[i];
        _suiteProgress = BenchmarkSuiteProgress(
          currentIndex: i + 1,
          total: scenarios.length,
          currentLabel: spec.shortLabel,
          phase: 'configuring',
          remainingSecs: warmupSeconds + measureSeconds,
          completedResults: List.unmodifiable(results),
        );
        notifyListeners();

        // 1. Ask Android (via PQC-authenticated endpoint) to switch protocol/security/res.
        final okCfg = await backend.remoteConfigureBenchmark(
          ip: targetIp,
          controlPort: targetPort,
          protocol: spec.protocol,
          securityMode: spec.securityMode,
          rtspTransport: spec.rtspTransport,
          width: spec.width,
          height: spec.height,
          fps: spec.fps,
          restore: false,
        );
        if (!okCfg) {
          results.add({
            'timestamp_utc': DateTime.now().toUtc().toIso8601String(),
            'status': 'failed',
            'error': 'remote_configure_rejected_or_unpaired',
            'medium': medium,
            'protocol': spec.protocolLabel,
            'security_mode': spec.securityLabel,
            'resolution': spec.resolutionLabel,
          });
          continue;
        }
        await Future<void>.delayed(const Duration(milliseconds: 700));
        if (_benchmarkCancelled) break;

        // 2. Reconnect and measure time-to-first-frame.
        final connectWatch = Stopwatch()..start();
        if (isUsb) {
          await connectUsb(
            null,
            requirePqcOverride:
                spec.securityMode == FfiSecurityMode.zeroTrustPqc,
          );
        } else {
          await connectToDevice(
            ip: targetIp,
            controlPort: targetPort,
            deviceId: targetDeviceId,
          );
        }
        var streamUp = false;
        for (var w = 0; w < 32; w++) {
          if (_benchmarkCancelled) break;
          if (_telemetry.connected &&
              (_telemetry.fps > 0 ||
                  _telemetry.bitrateKbps > 0 ||
                  _telemetry.packetsReceived > BigInt.zero)) {
            streamUp = true;
            break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 250));
        }
        connectWatch.stop();
        if (!streamUp) {
          results.add({
            'timestamp_utc': DateTime.now().toUtc().toIso8601String(),
            'status': 'timeout',
            'error': 'no_frames_within_8s',
            'medium': medium,
            'protocol': spec.protocolLabel,
            'security_mode': spec.securityLabel,
            'resolution': spec.resolutionLabel,
            'connect_ms': connectWatch.elapsedMilliseconds,
          });
          continue;
        }

        // 3. Warm-up window (discarded).
        for (var s = warmupSeconds; s > 0; s--) {
          if (_benchmarkCancelled) break;
          _suiteProgress = BenchmarkSuiteProgress(
            currentIndex: i + 1,
            total: scenarios.length,
            currentLabel: spec.shortLabel,
            phase: 'warmup',
            remainingSecs: s + measureSeconds,
            completedResults: List.unmodifiable(results),
          );
          notifyListeners();
          await Future<void>.delayed(const Duration(seconds: 1));
        }
        if (_benchmarkCancelled) break;

        // 4. Measurement window (4 Hz samples from subscribeTelemetry).
        _benchRtt.clear();
        _benchJitter.clear();
        _benchFps.clear();
        _benchBitrate.clear();
        _benchLoss.clear();
        for (var s = measureSeconds; s > 0; s--) {
          if (_benchmarkCancelled) break;
          _suiteProgress = BenchmarkSuiteProgress(
            currentIndex: i + 1,
            total: scenarios.length,
            currentLabel: spec.shortLabel,
            phase: 'measuring',
            remainingSecs: s,
            completedResults: List.unmodifiable(results),
          );
          _benchmarkRemainingSecs = s;
          notifyListeners();
          await Future<void>.delayed(const Duration(seconds: 1));
        }
        if (_benchmarkCancelled) break;

        final rttP50 = _percentile(_benchRtt, 0.50);
        final rttP95 = _percentile(_benchRtt, 0.95);
        final rttP99 = _percentile(_benchRtt, 0.99);
        final rttMean = _mean(_benchRtt);
        final jitMean = _mean(_benchJitter);
        final jitP95 = _percentile(_benchJitter, 0.95);
        final fpsAvg = _mean(_benchFps);
        final fpsMin = _benchFps.isEmpty
            ? 0.0
            : _benchFps.reduce((a, b) => a < b ? a : b);
        final bitrateAvg = _mean(_benchBitrate);
        final lossAvg = _mean(_benchLoss);

        results.add({
          'timestamp_utc': DateTime.now().toUtc().toIso8601String(),
          'status': 'ok',
          'medium': medium,
          'protocol': spec.protocolLabel,
          'security_mode': spec.securityLabel,
          'cipher_suite': _telemetry.cipherSuite,
          'resolution': spec.resolutionLabel,
          'fps_target': spec.fps > 0 ? spec.fps : fpsAvg.round(),
          'duration_s': measureSeconds,
          'samples': _benchRtt.length,
          'connect_ms': connectWatch.elapsedMilliseconds,
          'rtt_p50_ms': double.parse(rttP50.toStringAsFixed(2)),
          'rtt_p95_ms': double.parse(rttP95.toStringAsFixed(2)),
          'rtt_p99_ms': double.parse(rttP99.toStringAsFixed(2)),
          'rtt_mean_ms': double.parse(rttMean.toStringAsFixed(2)),
          'jitter_mean_ms': double.parse(jitMean.toStringAsFixed(2)),
          'jitter_p95_ms': double.parse(jitP95.toStringAsFixed(2)),
          'fps_avg': double.parse(fpsAvg.toStringAsFixed(1)),
          'fps_min': double.parse(fpsMin.toStringAsFixed(1)),
          'bitrate_kbps_avg': double.parse(bitrateAvg.toStringAsFixed(1)),
          'packet_loss_pct_avg': double.parse(lossAvg.toStringAsFixed(2)),
        });
      }
    } finally {
      _suiteProgress = BenchmarkSuiteProgress(
        currentIndex: scenarios.length,
        total: scenarios.length,
        currentLabel: '',
        phase: 'restoring',
        remainingSecs: 0,
        completedResults: List.unmodifiable(results),
      );
      notifyListeners();

      // Always restore Android's original config and reconnect.
      try {
        await backend.remoteConfigureBenchmark(
          ip: targetIp,
          controlPort: targetPort,
          protocol: FfiStreamingProtocol.webRtc,
          securityMode: FfiSecurityMode.zeroTrustPqc,
          rtspTransport: FfiRtspTransportMode.udpUnicast,
          restore: true,
        );
        await Future<void>.delayed(const Duration(milliseconds: 500));
        if (isUsb) {
          await connectUsb(null);
        } else {
          await connectToDevice(
            ip: targetIp,
            controlPort: targetPort,
            deviceId: targetDeviceId,
          );
        }
      } catch (_) {}

      _lastSuiteResults = results;
      final doc = {
        'generated_utc': DateTime.now().toUtc().toIso8601String(),
        'medium': medium,
        'warmup_s': warmupSeconds,
        'measure_s': measureSeconds,
        'real_device': results,
      };
      _lastBenchmarkJson = const JsonEncoder.withIndent('  ').convert(doc);
      final okCount = results.where((r) => r['status'] == 'ok').length;
      _lastBenchmarkSummary = '$okCount/${results.length} OK · $medium';
      _isBenchmarking = false;
      _benchmarkRemainingSecs = 0;
      _suiteProgress = null;
      notifyListeners();
    }
    return results;
  }

  double _percentile(List<double> values, double p) {
    if (values.isEmpty) return 0;
    final sorted = List<double>.from(values)..sort();
    final idx = ((sorted.length - 1) * p).round().clamp(0, sorted.length - 1);
    return sorted[idx];
  }

  double _mean(List<double> values) {
    if (values.isEmpty) return 0;
    return values.reduce((a, b) => a + b) / values.length;
  }

  String _inferProtocolFromUri(String uri) {
    final lower = uri.toLowerCase();
    if (lower.contains('whep') || lower.contains('webrtc')) return 'WebRTC';
    if (lower.contains('srt://') || lower.contains('+srt')) return 'SRT';
    if (lower.contains('rtsp')) return 'RTSP-TCP';
    return 'Unknown';
  }

  String _inferSecurityMode(String cipherSuite) {
    final lower = cipherSuite.toLowerCase();
    if (lower.contains('ml-kem') ||
        lower.contains('mlkem') ||
        lower.contains('pqc') ||
        lower.contains('chacha20')) {
      return 'ZeroTrustPqc';
    }
    return 'Open';
  }

  /// Captures real live Mobile->PC telemetry over [durationSeconds] seconds,
  /// formats it as a JSON object compatible with `latest.json`'s `real_device`
  /// array, and copies it to the clipboard.
  Future<String?> runRealDeviceBenchmark({int durationSeconds = 10}) async {
    if (_isBenchmarking || !isConnected) return null;
    _benchRtt.clear();
    _benchJitter.clear();
    _benchFps.clear();
    _benchBitrate.clear();
    _benchLoss.clear();

    _isBenchmarking = true;
    _benchmarkRemainingSecs = durationSeconds;
    _lastBenchmarkSummary = null;
    notifyListeners();

    final completer = Completer<String?>();
    _benchmarkTimer?.cancel();
    _benchmarkTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!isConnected) {
        _cancelBenchmark();
        notifyListeners();
        if (!completer.isCompleted) completer.complete(null);
        return;
      }
      _benchmarkRemainingSecs--;
      if (_benchmarkRemainingSecs <= 0) {
        timer.cancel();
        _benchmarkTimer = null;
        _isBenchmarking = false;

        final rttP50 = _percentile(_benchRtt, 0.50);
        final rttP95 = _percentile(_benchRtt, 0.95);
        final rttP99 = _percentile(_benchRtt, 0.99);
        final jitterMean = _mean(_benchJitter);
        final fpsAvg = _mean(_benchFps);
        final bitrateAvg = _mean(_benchBitrate);
        final lossAvg = _mean(_benchLoss);

        final protocol = _inferProtocolFromUri(_telemetry.activeUri);
        final securityMode = _inferSecurityMode(_telemetry.cipherSuite);

        final payload = {
          'timestamp_utc': DateTime.now().toUtc().toIso8601String(),
          'protocol': protocol,
          'security_mode': securityMode,
          'cipher_suite': _telemetry.cipherSuite,
          'endpoint': _connectedEndpoint ?? '',
          'samples': _benchRtt.length,
          'duration_s': durationSeconds,
          'rtt_p50_ms': double.parse(rttP50.toStringAsFixed(2)),
          'rtt_p95_ms': double.parse(rttP95.toStringAsFixed(2)),
          'rtt_p99_ms': double.parse(rttP99.toStringAsFixed(2)),
          'jitter_mean_ms': double.parse(jitterMean.toStringAsFixed(2)),
          'fps_avg': double.parse(fpsAvg.toStringAsFixed(1)),
          'bitrate_kbps_avg': double.parse(bitrateAvg.toStringAsFixed(1)),
          'packet_loss_pct_avg': double.parse(lossAvg.toStringAsFixed(2)),
        };

        final formatted = const JsonEncoder.withIndent('  ').convert(payload);
        _lastBenchmarkJson = formatted;
        _lastBenchmarkSummary =
            '$protocol · p50 ${rttP50.toStringAsFixed(1)} ms · jitter ${jitterMean.toStringAsFixed(1)} ms · ${fpsAvg.toStringAsFixed(0)} fps';

        if (!kIsWeb && !Platform.environment.containsKey('FLUTTER_TEST')) {
          Clipboard.setData(ClipboardData(text: formatted)).catchError((_) {});
        }
        notifyListeners();
        if (!completer.isCompleted) completer.complete(_lastBenchmarkSummary);
      } else {
        notifyListeners();
      }
    });

    return completer.future;
  }

  void _maybeTriggerVirtualMicGuide() {
    if (_driverStatus.virtualAudioAvailable ||
        _dismissedVirtualMicGuide ||
        _virtualMicGuideShownThisSession) {
      return;
    }
    _virtualMicGuideShownThisSession = true;
    _firstConnectGuideSeq++;
  }

  void setDismissedVirtualMicGuide(bool value) {
    _dismissedVirtualMicGuide = value;
    unawaited(_saveSettings());
    notifyListeners();
  }

  /// Opens Windows Sound Settings (`ms-settings:sound`) for selecting virtual mic / Win + H default input.
  Future<void> openWindowsSoundSettings() async {
    if (kIsWeb ||
        !Platform.isWindows ||
        Platform.environment.containsKey('FLUTTER_TEST')) {
      return;
    }
    try {
      await Process.run('cmd', ['/c', 'start', '', 'ms-settings:sound']);
    } catch (_) {}
  }

  void setMinimizeToTray(bool value) {
    _minimizeToTray = value;
    unawaited(_saveSettings());
    notifyListeners();
  }

  void updateWindowGeometry({
    double? width,
    double? height,
    bool? maximized,
  }) {
    var changed = false;
    if (width != null && width > 0 && width.isFinite && width != _windowWidth) {
      _windowWidth = width;
      changed = true;
    }
    if (height != null &&
        height > 0 &&
        height.isFinite &&
        height != _windowHeight) {
      _windowHeight = height;
      changed = true;
    }
    if (maximized != null && maximized != _windowMaximized) {
      _windowMaximized = maximized;
      changed = true;
    }
    if (changed) {
      unawaited(_saveSettings());
    }
  }

  void toggleSidebar() {
    _sidebarCollapsed = !_sidebarCollapsed;
    unawaited(_saveSettings());
    notifyListeners();
  }

  void setAutoConnectPaired(bool value) {
    _autoConnectPaired = value;
    unawaited(_saveSettings());
    notifyListeners();
    if (value) {
      unawaited(_maybeAutoConnectPaired(_devices));
    }
  }

  void setVcamKeepAlive(bool value) {
    _vcamKeepAlive = value;
    unawaited(_saveSettings());
    notifyListeners();
  }

  void setConfirmIncomingTransfers(bool value) {
    _confirmIncomingTransfers = value;
    backend.setConfirmIncomingTransfers(enabled: value).catchError((_) {});
    unawaited(_saveSettings());
    notifyListeners();
  }

  Future<void> respondIncomingTransfer(String transferId, bool accept) async {
    try {
      await backend.respondIncomingTransfer(
        transferId: transferId,
        accept: accept,
      );
    } catch (_) {}
    if (!accept) {
      _activeTransfer = null;
      notifyListeners();
    }
  }

  void dismissLastCompletedTransfer() {
    _lastCompletedTransfer = null;
    notifyListeners();
  }

  Future<void> openDownloadsFolder() async {
    if (kIsWeb || Platform.environment.containsKey('FLUTTER_TEST')) return;
    try {
      if (Platform.isWindows) {
        final profile = Platform.environment['USERPROFILE'];
        if (profile != null && profile.isNotEmpty) {
          await Process.run('explorer', ['$profile\\Downloads']);
        }
      } else if (Platform.isLinux) {
        final home = Platform.environment['HOME'];
        if (home != null && home.isNotEmpty) {
          await Process.run('xdg-open', ['$home/Downloads']);
        }
      }
    } catch (_) {}
  }

  /// Opens the official VB-CABLE download page in the user's browser (no bundling).
  Future<void> openVbCableDownloadPage() async {
    if (kIsWeb || Platform.environment.containsKey('FLUTTER_TEST')) return;
    const url = 'https://vb-audio.com/Cable/';
    try {
      if (Platform.isWindows) {
        await Process.run('cmd', ['/c', 'start', '', url]);
      } else if (Platform.isLinux) {
        await Process.run('xdg-open', [url]);
      }
    } catch (_) {}
  }

  /// Opens an interactive terminal running `winget install --id VB-Audio.Voicemeeter -e`
  /// ONLY after explicit user confirmation in the UI dialog.
  Future<void> launchVoiceMeeterWingetInstall() async {
    if (kIsWeb ||
        !Platform.isWindows ||
        Platform.environment.containsKey('FLUTTER_TEST')) {
      return;
    }
    try {
      await Process.start(
        'cmd',
        ['/c', 'start', 'cmd', '/k', 'winget install --id VB-Audio.Voicemeeter -e'],
      );
    } catch (_) {}
  }

  void setMuteShortcut(AppShortcutBinding binding) {
    muteShortcut = binding;
    unawaited(_saveSettings());
    notifyListeners();
  }

  void setFreezeShortcut(AppShortcutBinding binding) {
    freezeShortcut = binding;
    unawaited(_saveSettings());
    notifyListeners();
  }

  void setDictationShortcut(AppShortcutBinding binding) {
    dictationShortcut = binding;
    dictationController.updateHotkeyBinding(
      modifiers: binding.toWin32Modifiers(),
      vk: binding.toWin32Vk(),
    );
    unawaited(_saveSettings());
    notifyListeners();
  }

  File? _settingsFile() {
    if (kIsWeb || Platform.environment.containsKey('FLUTTER_TEST')) {
      return null;
    }
    if (Platform.isWindows) {
      final appData = Platform.environment['APPDATA'];
      if (appData == null || appData.isEmpty) return null;
      return File('$appData\\KoeStream\\desktop_settings.json');
    }
    final home = Platform.environment['HOME'];
    if (home == null || home.isEmpty) return null;
    return File('$home/.config/koestream/desktop_settings.json');
  }

  AppShortcutBinding _parseShortcut(
    dynamic raw,
    AppShortcutBinding fallback,
  ) {
    if (raw is! Map<String, dynamic>) return fallback;
    final label = raw['keyLabel']?.toString() ?? fallback.keyLabel;
    final key = kAvailableShortcutKeys[label] ?? fallback.key;
    return AppShortcutBinding(
      ctrl: raw['ctrl'] as bool? ?? fallback.ctrl,
      alt: raw['alt'] as bool? ?? fallback.alt,
      shift: raw['shift'] as bool? ?? fallback.shift,
      key: key,
      keyLabel: label,
    );
  }

  Future<void> _loadSettings() async {
    try {
      final file = _settingsFile();
      if (file == null || !await file.exists()) return;
      final map = json.decode(await file.readAsString());
      if (map is! Map<String, dynamic>) return;
      _minimizeToTray = map['minimizeToTray'] as bool? ?? _minimizeToTray;
      _windowWidth = (map['windowWidth'] as num?)?.toDouble() ?? _windowWidth;
      _windowHeight =
          (map['windowHeight'] as num?)?.toDouble() ?? _windowHeight;
      _windowMaximized = map['windowMaximized'] as bool? ?? _windowMaximized;
      _sidebarCollapsed =
          map['sidebarCollapsed'] as bool? ?? _sidebarCollapsed;
      _autoConnectPaired =
          map['autoConnectPaired'] as bool? ?? _autoConnectPaired;
      _vcamKeepAlive = map['vcamKeepAlive'] as bool? ?? _vcamKeepAlive;
      _confirmIncomingTransfers =
          map['confirmIncomingTransfers'] as bool? ?? _confirmIncomingTransfers;
      _dismissedVirtualMicGuide =
          map['dismissedVirtualMicGuide'] as bool? ?? _dismissedVirtualMicGuide;
      updateController.hydratePreferences(
        autoCheckEnabled: map['autoCheckUpdates'] as bool?,
        lastCheckIso: map['lastUpdateCheckIso']?.toString(),
      );
      dictationController.hydratePreferences(
        modelId: map['sttModelId']?.toString(),
        typeIntoActiveWindow: map['sttTypeIntoActiveWindow'] as bool?,
        globalHotkeyEnabled: map['sttGlobalHotkeyEnabled'] as bool?,
      );
      _requirePqcOverUsb =
          map['requirePqcOverUsb'] as bool? ?? _requirePqcOverUsb;
      _audioGainPct =
          ((map['audioGainPct'] as num?)?.toInt() ?? _audioGainPct)
              .clamp(0, 400);
      _selectedAudioOutputId =
          map['selectedAudioOutputId']?.toString() ?? _selectedAudioOutputId;
      _rotationQuarters =
          ((map['rotationQuarters'] as num?)?.toInt() ?? _rotationQuarters) % 4;
      _mirrorVideo = map['mirrorVideo'] as bool? ?? _mirrorVideo;
      _coverPreview = map['coverPreview'] as bool? ?? _coverPreview;
      muteShortcut = _parseShortcut(map['muteShortcut'], muteShortcut);
      freezeShortcut = _parseShortcut(map['freezeShortcut'], freezeShortcut);
      dictationShortcut =
          _parseShortcut(map['dictationShortcut'], dictationShortcut);
      dictationController.updateHotkeyBinding(
        modifiers: dictationShortcut.toWin32Modifiers(),
        vk: dictationShortcut.toWin32Vk(),
      );
    } catch (_) {}
  }

  Future<void> _saveSettings() async {
    try {
      final file = _settingsFile();
      if (file == null) return;
      await file.parent.create(recursive: true);
      final encoded = json.encode({
        'minimizeToTray': _minimizeToTray,
        'windowWidth': _windowWidth,
        'windowHeight': _windowHeight,
        'windowMaximized': _windowMaximized,
        'sidebarCollapsed': _sidebarCollapsed,
        'autoConnectPaired': _autoConnectPaired,
        'vcamKeepAlive': _vcamKeepAlive,
        'confirmIncomingTransfers': _confirmIncomingTransfers,
        'dismissedVirtualMicGuide': _dismissedVirtualMicGuide,
        'autoCheckUpdates': updateController.autoCheckEnabled,
        'lastUpdateCheckIso': updateController.lastCheckAt?.toIso8601String(),
        'sttModelId': dictationController.selectedModelId,
        'sttTypeIntoActiveWindow': dictationController.typeIntoActiveWindow,
        'sttGlobalHotkeyEnabled': dictationController.globalHotkeyEnabled,
        'requirePqcOverUsb': _requirePqcOverUsb,
        'audioGainPct': _audioGainPct,
        'selectedAudioOutputId': _selectedAudioOutputId,
        'rotationQuarters': _rotationQuarters,
        'mirrorVideo': _mirrorVideo,
        'coverPreview': _coverPreview,
        'muteShortcut': {
          'ctrl': muteShortcut.ctrl,
          'alt': muteShortcut.alt,
          'shift': muteShortcut.shift,
          'keyLabel': muteShortcut.keyLabel,
        },
        'freezeShortcut': {
          'ctrl': freezeShortcut.ctrl,
          'alt': freezeShortcut.alt,
          'shift': freezeShortcut.shift,
          'keyLabel': freezeShortcut.keyLabel,
        },
        'dictationShortcut': {
          'ctrl': dictationShortcut.ctrl,
          'alt': dictationShortcut.alt,
          'shift': dictationShortcut.shift,
          'keyLabel': dictationShortcut.keyLabel,
        },
      });
      await file.writeAsString(encoded);
    } catch (_) {}
  }

  Future<String?> sendFiles(List<String> paths) async {
    if (paths.isEmpty) return '';
    _lastError = null;
    notifyListeners();
    try {
      await backend.sendFilesToPeer(filePaths: paths);
      return null;
    } catch (e) {
      final msg = e.toString();
      _lastError = msg;
      notifyListeners();
      return msg;
    }
  }

  /// Opens a native OS multi-file dialog asynchronously and sends selected files.
  /// Returns `null` on success, `''` if user cancelled, or an error string.
  Future<String?> pickAndSendFiles() async {
    if (kIsWeb || Platform.environment.containsKey('FLUTTER_TEST')) {
      return '';
    }
    try {
      List<String> paths = const [];
      if (Platform.isWindows) {
        const script = r'''
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
Add-Type -AssemblyName System.Windows.Forms
$d = New-Object System.Windows.Forms.OpenFileDialog
$d.Multiselect = $true
$d.Filter = "All Files (*.*)|*.*"
if ($d.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
  $d.FileNames | ForEach-Object { Write-Output $_ }
}
''';
        final res = await Process.run(
          'powershell',
          ['-NoProfile', '-STA', '-Command', script],
          stdoutEncoding: utf8,
        );
        if (res.exitCode == 0) {
          paths = res.stdout
              .toString()
              .split(RegExp(r'\r?\n'))
              .map((s) => s.trim())
              .where((s) => s.isNotEmpty)
              .toList();
        }
      } else if (Platform.isLinux) {
        final res = await Process.run(
          'zenity',
          ['--file-selection', '--multiple', '--separator=\n'],
        );
        if (res.exitCode == 0) {
          paths = res.stdout
              .toString()
              .split('\n')
              .map((s) => s.trim())
              .where((s) => s.isNotEmpty)
              .toList();
        }
      }
      if (paths.isEmpty) return '';
      return await sendFiles(paths);
    } catch (e) {
      return e.toString();
    }
  }

  /// Opens a native OS folder picker asynchronously and sends the folder recursively.
  /// Returns `null` on success, `''` if user cancelled, or an error string.
  Future<String?> pickAndSendFolder() async {
    if (kIsWeb || Platform.environment.containsKey('FLUTTER_TEST')) {
      return '';
    }
    try {
      String selected = '';
      if (Platform.isWindows) {
        const script = r'''
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
Add-Type -AssemblyName System.Windows.Forms
$d = New-Object System.Windows.Forms.FolderBrowserDialog
if ($d.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
  Write-Output $d.SelectedPath
}
''';
        final res = await Process.run(
          'powershell',
          ['-NoProfile', '-STA', '-Command', script],
          stdoutEncoding: utf8,
        );
        if (res.exitCode == 0) {
          selected = res.stdout.toString().trim();
        }
      } else if (Platform.isLinux) {
        final res = await Process.run(
          'zenity',
          ['--file-selection', '--directory'],
        );
        if (res.exitCode == 0) {
          selected = res.stdout.toString().trim();
        }
      }
      if (selected.isEmpty) return '';
      return await sendFiles([selected]);
    } catch (e) {
      return e.toString();
    }
  }

  Future<String?> sendClipboard(String text) async {
    _lastError = null;
    try {
      await backend.sendClipboardToPeer(text: text);
      return null;
    } catch (e) {
      final msg = e.toString();
      _lastError = msg;
      notifyListeners();
      return msg;
    }
  }

  Future<void> cancelTransfer() async {
    try {
      await backend.cancelActiveTransfer();
    } catch (_) {}
  }

  String buildDiagnosticsReport() {
    final buf = StringBuffer()
      ..writeln('KoeStream Diagnostics (Rust Core)')
      ..writeln('Peer ID: ${_identity?.peerId ?? "uninitialized"}')
      ..writeln('Fingerprint: ${_identity?.fingerprint ?? "-"}')
      ..writeln('LAN IPs: ${_identity?.localIps.join(", ") ?? "-"}')
      ..writeln('VCam: ${_driverStatus.vcamBackendName} (${_driverStatus.vcamAvailable})')
      ..writeln(
        'Virtual Audio: ${_driverStatus.virtualAudioDeviceName} (${_driverStatus.virtualAudioAvailable})',
      )
      ..writeln('Active URI: ${_telemetry.activeUri}')
      ..writeln('Cipher: ${_telemetry.cipherSuite}');
    return buf.toString();
  }

  @override
  void dispose() {
    _reconnectTimer?.cancel();
    _cancelBenchmark();
    updateController.dispose();
    dictationController.dispose();
    for (final s in _subs) {
      s.cancel();
    }
    super.dispose();
  }
}

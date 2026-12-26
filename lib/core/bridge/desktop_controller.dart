import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import '../../features/settings/shortcuts_editor.dart';
import 'koestream_client.dart';

/// ChangeNotifier controller backing the Desktop UI (Devices, A/V Monitor,
/// File Share, Settings) over the `koestream-ffi` Rust core.
class DesktopController extends ChangeNotifier {
  final KoeStreamBackend backend;

  bool _initialized = false;
  bool _isScanning = false;
  bool _requirePqcOverUsb = false;
  bool _minimizeToTray = true;
  bool _vcamKeepAlive = true;
  bool _confirmIncomingTransfers = false;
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
  String? _lastError;
  String? _connectedEndpoint;

  final List<StreamSubscription<dynamic>> _subs = [];

  DesktopController({required this.backend});

  // Getters
  bool get initialized => _initialized;
  bool get isScanning => _isScanning;
  bool get requirePqcOverUsb => _requirePqcOverUsb;
  bool get minimizeToTray => _minimizeToTray;
  bool get vcamKeepAlive => _vcamKeepAlive;
  bool get confirmIncomingTransfers => _confirmIncomingTransfers;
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
  String? get lastError => _lastError;
  String? get connectedEndpoint => _connectedEndpoint;
  bool get isConnected => _telemetry.connected || _connectedEndpoint != null;

  Future<void> initialize() async {
    if (_initialized) return;
    try {
      await backend.initialize();
      _identity = await backend.initNode(
        peerId: '',
        displayName: 'KoeStream Desktop',
      );
      _driverStatus = await backend.getVirtualDriverStatus();
      _trustedPeers = await backend.listTrustedPeers();
      await backend.startDiscovery(beaconPort: 8766);

      _subs.add(backend.subscribeTelemetry().listen((t) {
        _telemetry = t;
        notifyListeners();
      }));
      _subs.add(backend.subscribeDiscoveredDevices().listen((list) {
        _devices = list;
        notifyListeners();
      }));
      _subs.add(backend.subscribePreviewFrames().listen((frame) {
        if (_selectedTabIndex == 1 && !_freezeVideo) {
          _latestPreviewFrame = frame;
          notifyListeners();
        }
      }));
      _subs.add(backend.subscribeTransferProgress().listen((prog) {
        _activeTransfer = prog;
        notifyListeners();
      }));
      _initialized = true;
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

  Future<void> refreshUsbDevices() async {
    try {
      _usbDevices = await backend.listUsbAdbDevices();
      _lastError = null;
    } catch (e) {
      _lastError = e.toString();
    }
    notifyListeners();
  }

  Future<void> setRequirePqcOverUsb(bool value) async {
    _requirePqcOverUsb = value;
    notifyListeners();
  }

  Future<void> connectUsb(FfiAdbDevice? device) async {
    _lastError = null;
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
        requirePqcOverUsb: _requirePqcOverUsb,
      );
      _connectedEndpoint = '127.0.0.1:8765';
    } catch (e) {
      _lastError = e.toString();
    }
    notifyListeners();
  }

  Future<bool> connectToDevice({
    required String ip,
    required int controlPort,
    String? otpToken,
  }) async {
    _lastError = null;
    notifyListeners();
    try {
      await backend.connectToDevice(
        ip: ip,
        controlPort: controlPort,
        otpToken: otpToken,
        isUsb: false,
        requirePqcOverUsb: false,
      );
      _connectedEndpoint = '$ip:$controlPort';
      _trustedPeers = await backend.listTrustedPeers();
      notifyListeners();
      return true;
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return false;
    }
  }

  Future<void> disconnect() async {
    try {
      await backend.disconnectDevice();
    } catch (_) {}
    _connectedEndpoint = null;
    _latestPreviewFrame = null;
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
    notifyListeners();
  }

  Future<void> setAudioGain(int gainPct) async {
    _audioGainPct = gainPct.clamp(0, 200);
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

  void selectAudioOutput(String? id) {
    _selectedAudioOutputId = id;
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
    notifyListeners();
  }

  Future<void> refreshVirtualDrivers() async {
    try {
      _driverStatus = await backend.getVirtualDriverStatus();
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

  void setMinimizeToTray(bool value) {
    _minimizeToTray = value;
    notifyListeners();
  }

  void setVcamKeepAlive(bool value) {
    _vcamKeepAlive = value;
    notifyListeners();
  }

  void setConfirmIncomingTransfers(bool value) {
    _confirmIncomingTransfers = value;
    notifyListeners();
  }

  void setMuteShortcut(AppShortcutBinding binding) {
    muteShortcut = binding;
    notifyListeners();
  }

  void setFreezeShortcut(AppShortcutBinding binding) {
    freezeShortcut = binding;
    notifyListeners();
  }

  Future<void> sendFiles(List<String> paths) async {
    _lastError = null;
    notifyListeners();
    try {
      await backend.sendFilesToPeer(filePaths: paths);
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<void> sendClipboard(String text) async {
    _lastError = null;
    try {
      await backend.sendClipboardToPeer(text: text);
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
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
    for (final s in _subs) {
      s.cancel();
    }
    super.dispose();
  }
}

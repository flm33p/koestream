import 'dart:async';
import 'package:koestream/core/bridge/koestream_client.dart';

/// Deterministic in-memory backend for headless Flutter widget & controller tests.
class FakeKoeStreamBackend implements KoeStreamBackend {
  bool initialized = false;
  bool previewEnabled = false;
  bool serverRunning = false;
  bool confirmIncomingTransfers = true;
  bool requirePairingUntilPaired = false;
  PeerVersionStatus? peerVersionStatus;
  bool sttModelLoaded = false;
  bool sttListening = false;
  bool sttBusy = false;
  String? sttLoadError;
  String? sttLastError;
  final List<String> sttTranscriptQueue = [];
  FfiStreamConfig? lastServerConfig;
  String? lastConnectedUri;

  final _telemetryCtrl = StreamController<FfiStreamTelemetry>.broadcast();
  final _previewCtrl = StreamController<FfiPreviewFrame>.broadcast();
  final _devicesCtrl = StreamController<List<FfiDiscoveredDevice>>.broadcast();
  final _transferCtrl = StreamController<FfiTransferProgress?>.broadcast();
  final _clipboardCtrl = StreamController<FfiClipboardNotice>.broadcast();

  final List<FfiTrustedPeer> _trustedPeers = [];

  @override
  Future<void> initialize() async {
    initialized = true;
  }

  @override
  Future<FfiNodeIdentityInfo> initNode({
    required String peerId,
    required String displayName,
  }) async {
    return FfiNodeIdentityInfo(
      peerId: peerId.isEmpty ? 'test-node-1' : peerId,
      displayName: displayName,
      fingerprint: 'AA11:BB22:CC33:DD44',
      x25519PubHex: 'aa' * 32,
      mlkem768CommitHex: 'bb' * 32,
      localIps: const ['192.168.1.42'],
    );
  }

  @override
  Future<List<String>> getLocalIps() async => const ['192.168.1.42'];

  @override
  Future<String> computeActiveUri({
    required FfiStreamConfig config,
    String? advertisedIp,
  }) async =>
      StreamConfigHelpers.buildActiveUri(
        config,
        advertisedIp ?? '192.168.1.42',
      );

  @override
  Future<FfiQrPairingData> generateQrPairing({required int signalingPort}) async {
    return FfiQrPairingData(
      qrUri: 'koestream://pair?data=test_payload',
      otpToken: '839201',
      peerId: 'test-pc',
      computerName: 'Test PC',
      localIps: const ['192.168.1.42'],
      signalingPort: signalingPort,
      x25519PubHex: 'aa' * 32,
      mlkem768CommitHex: 'bb' * 32,
    );
  }

  @override
  Future<FfiQrPairingData> parseQrPairingUri({required String rawUri}) async {
    return generateQrPairing(signalingPort: 8767);
  }

  @override
  Future<void> authorizePairingOtp({required String otp}) async {
    _trustedPeers.add(FfiTrustedPeer(
      peerId: 'pin-$otp',
      computerName: 'PIN PC',
      fingerprint: 'AA11:BB22:CC33:DD44',
      pairedAtIso: '2026-12-26T12:00:00Z',
      hostIp: '192.168.1.42',
      signalingPort: 8767,
    ));
  }

  @override
  Future<List<FfiTrustedPeer>> listTrustedPeers() async =>
      List.unmodifiable(_trustedPeers);

  @override
  Future<bool> revokeTrustedPeer({required String peerId}) async {
    final before = _trustedPeers.length;
    _trustedPeers.removeWhere((p) => p.peerId == peerId);
    return _trustedPeers.length != before;
  }

  @override
  Future<String> startMobileServer({required FfiStreamConfig config}) async {
    serverRunning = true;
    lastServerConfig = config;
    return StreamConfigHelpers.buildActiveUri(config, '192.168.1.42');
  }

  @override
  Future<void> stopMobileServer() async {
    serverRunning = false;
  }

  @override
  Future<String> updateServerConfig({required FfiStreamConfig config}) async {
    lastServerConfig = config;
    return StreamConfigHelpers.buildActiveUri(config, '192.168.1.42');
  }

  @override
  Future<FfiTrustedPeer> pairWithRemotePc({required String qrUri}) async {
    final peer = const FfiTrustedPeer(
      peerId: 'paired-pc',
      computerName: 'Studio PC',
      fingerprint: '1122:3344:5566:7788',
      pairedAtIso: '2026-12-26T12:00:00Z',
      hostIp: '192.168.1.10',
      signalingPort: 8767,
    );
    _trustedPeers.add(peer);
    return peer;
  }

  @override
  Future<void> startDiscovery({required int beaconPort}) async {}

  @override
  Future<void> stopDiscovery() async {}

  @override
  Future<List<FfiDiscoveredDevice>> scanNetwork({required int controlPort}) async =>
      const [];

  @override
  Future<List<FfiDiscoveredDevice>> listDiscoveredDevices() async => const [];

  @override
  Future<List<FfiAdbDevice>> listUsbAdbDevices() async => const [];

  @override
  Future<void> enableUsbAdbTunnel({
    String? serial,
    required int controlPort,
    required int rtspPort,
    required int reverseSignalingPort,
  }) async {}

  @override
  Future<String> connectToDevice({
    required String ip,
    required int controlPort,
    String? otpToken,
    required bool isUsb,
    required bool requirePqcOverUsb,
  }) async {
    if (requirePairingUntilPaired && _trustedPeers.isEmpty && (otpToken == null || otpToken.isEmpty)) {
      throw StateError('pairing required: provide 6-digit PIN or scan QR');
    }
    lastConnectedUri = 'rtsps://$ip:8554/live';
    return lastConnectedUri!;
  }

  @override
  Future<void> disconnectDevice() async {
    lastConnectedUri = null;
  }

  @override
  Future<void> setPreviewEnabled({required bool enabled}) async {
    previewEnabled = enabled;
  }

  @override
  Future<void> setVideoTransforms({
    required int rotationQuarters,
    required bool mirror,
    required bool freeze,
  }) async {}

  @override
  Future<void> setAudioControls({
    required int gainPct,
    required bool muted,
    required bool monitorOnSpeakers,
  }) async {}

  @override
  Future<void> setAudioOutputIndex({required int index}) async {}

  @override
  Future<FfiVirtualDriverStatus> getVirtualDriverStatus() async =>
      const FfiVirtualDriverStatus(
        vcamAvailable: true,
        vcamBackendName: 'KoeStream Virtual Camera (DirectShow)',
        virtualAudioAvailable: false,
        virtualAudioDeviceName: '',
        audioOutputs: [],
      );

  @override
  Future<void> restartVirtualCamera() async {}

  @override
  Future<int> sendFilesToPeer({required List<String> filePaths}) async =>
      filePaths.length;

  @override
  Future<void> sendClipboardToPeer({required String text}) async {}

  @override
  Future<void> cancelActiveTransfer() async {}

  @override
  Future<void> setConfirmIncomingTransfers({required bool enabled}) async {
    confirmIncomingTransfers = enabled;
  }

  @override
  Future<void> respondIncomingTransfer({
    required String transferId,
    required bool accept,
  }) async {}

  @override
  Future<bool> remoteConfigureBenchmark({
    required String ip,
    required int controlPort,
    required FfiStreamingProtocol protocol,
    required FfiSecurityMode securityMode,
    required FfiRtspTransportMode rtspTransport,
    int width = 0,
    int height = 0,
    int fps = 0,
    bool restore = false,
  }) async =>
      true;

  @override
  ({int width, int height, int fps})? takeRemoteCaptureConfig() => null;

  @override
  PeerVersionStatus? getPeerVersionStatus() => peerVersionStatus;

  @override
  Future<String?> loadSttModel({
    required String engineKind,
    required String ortLibraryPath,
    required String modelDir,
    int threads = 4,
  }) async {
    if (sttLoadError != null) {
      sttLastError = sttLoadError;
      return sttLoadError;
    }
    sttModelLoaded = true;
    return null;
  }

  @override
  Future<void> unloadSttModel() async {
    sttListening = false;
    sttModelLoaded = false;
  }

  @override
  Future<bool> setSttListening({required bool enabled}) async {
    if (enabled && !sttModelLoaded) return false;
    sttListening = enabled;
    return true;
  }

  @override
  int getSttStateBits() {
    var bits = 0;
    if (sttModelLoaded) bits |= 1 << 0;
    if (sttListening) bits |= 1 << 1;
    if (sttBusy) bits |= 1 << 2;
    if (sttTranscriptQueue.isNotEmpty) bits |= 1 << 3;
    if (sttLastError != null) bits |= 1 << 4;
    return bits;
  }

  @override
  String? takeSttTranscript() {
    if (sttTranscriptQueue.isEmpty) return null;
    return sttTranscriptQueue.removeAt(0);
  }

  @override
  String? getSttLastError() {
    final e = sttLastError;
    sttLastError = null;
    return e;
  }

  @override
  Stream<FfiStreamTelemetry> subscribeTelemetry() => _telemetryCtrl.stream;

  @override
  Stream<FfiPreviewFrame> subscribePreviewFrames() => _previewCtrl.stream;

  @override
  Stream<List<FfiDiscoveredDevice>> subscribeDiscoveredDevices() =>
      _devicesCtrl.stream;

  @override
  Stream<FfiTransferProgress?> subscribeTransferProgress() =>
      _transferCtrl.stream;

  @override
  Stream<FfiClipboardNotice> subscribeClipboardNotices() =>
      _clipboardCtrl.stream;

  void emitDiscoveredDevices(List<FfiDiscoveredDevice> devices) {
    _devicesCtrl.add(devices);
  }

  void emitTelemetry({
    required bool connected,
    int? activeClients,
    BigInt? keyframeRequests,
  }) {
    _telemetryCtrl.add(FfiStreamTelemetry(
      connected: connected,
      serverRunning: serverRunning,
      activeClients: activeClients ?? (connected ? 1 : 0),
      fps: connected ? 30 : 0,
      bitrateKbps: connected ? 4500 : 0,
      rttMs: connected ? 12.5 : 0,
      packetLossPct: 0,
      jitterMs: connected ? 1.8 : 0,
      audioVuRms: 0,
      activeUri: connected ? 'http://192.168.1.99:8768/whep' : '',
      cipherSuite: connected ? 'Zero-Trust PQC (X25519 + ML-KEM-768)' : '',
      packetsSent: BigInt.zero,
      packetsReceived: BigInt.zero,
      keyframeRequests: keyframeRequests ?? BigInt.zero,
    ));
  }

  void emitTransferProgress(FfiTransferProgress? progress) {
    _transferCtrl.add(progress);
  }

  void dispose() {
    _telemetryCtrl.close();
    _previewCtrl.close();
    _devicesCtrl.close();
    _transferCtrl.close();
    _clipboardCtrl.close();
  }
}

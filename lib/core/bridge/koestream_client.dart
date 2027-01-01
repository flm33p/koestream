import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'api.dart' as frb;
import 'frb_generated.dart';
import 'models.dart';

export 'models.dart';

/// Quick scenario presets mapping cleanly onto `FfiStreamConfig`.
enum StreamPreset {
  videoCall,
  rtspLowLatency,
  obsBroadcast,
  batterySaver,
  audioOnly,
}

/// User-defined streaming preset persisted locally as JSON.
class CustomStreamPreset {
  final String id;
  final String name;
  final FfiStreamConfig config;

  const CustomStreamPreset({
    required this.id,
    required this.name,
    required this.config,
  });

  String summaryLabel() {
    final proto = switch (config.protocol) {
      FfiStreamingProtocol.webRtc => 'WebRTC',
      FfiStreamingProtocol.rtsp => 'RTSP',
      FfiStreamingProtocol.srt => 'SRT',
    };
    if (config.audioOnly) {
      final kbps = (config.audioBitrateBps / 1000).round();
      return 'Audio · $kbps kbps · $proto';
    }
    return '${config.height}p · ${config.fps} fps · $proto';
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'protocol': config.protocol.index,
        'securityMode': config.securityMode.index,
        'width': config.width,
        'height': config.height,
        'fps': config.fps,
        'videoBitrateBps': config.videoBitrateBps,
        'audioOnly': config.audioOnly,
        'audioBitrateBps': config.audioBitrateBps,
        'rtspTransport': config.rtspTransport.index,
        'srtLatencyMs': config.srtLatencyMs,
      };

  static CustomStreamPreset? fromJson(Map<String, dynamic> json) {
    final id = json['id']?.toString();
    final name = json['name']?.toString();
    if (id == null || id.isEmpty || name == null || name.isEmpty) return null;
    T enumAt<T>(List<T> values, dynamic raw, T fallback) {
      if (raw is int && raw >= 0 && raw < values.length) return values[raw];
      return fallback;
    }

    return CustomStreamPreset(
      id: id,
      name: name,
      config: StreamConfigHelpers.defaultConfig(
        protocol: enumAt(
          FfiStreamingProtocol.values,
          json['protocol'],
          FfiStreamingProtocol.rtsp,
        ),
        securityMode: enumAt(
          FfiSecurityMode.values,
          json['securityMode'],
          FfiSecurityMode.zeroTrustPqc,
        ),
        width: (json['width'] as num?)?.toInt() ?? 1280,
        height: (json['height'] as num?)?.toInt() ?? 720,
        fps: (json['fps'] as num?)?.toInt() ?? 30,
        videoBitrateBps: (json['videoBitrateBps'] as num?)?.toInt() ?? 4000000,
        audioOnly: json['audioOnly'] as bool? ?? false,
        audioBitrateBps: (json['audioBitrateBps'] as num?)?.toInt() ?? 128000,
        rtspTransport: enumAt(
          FfiRtspTransportMode.values,
          json['rtspTransport'],
          FfiRtspTransportMode.tcpInterleaved,
        ),
        srtLatencyMs: (json['srtLatencyMs'] as num?)?.toInt() ?? 40,
      ),
    );
  }
}

/// Decoded version & capability comparison against the connected peer's `/api/info`.
class PeerVersionStatus {
  final String? remoteVersion;
  final bool peerIsOlder;
  final bool peerIsNewer;
  final bool hasStreamV1;
  final bool hasUniversalQr;

  const PeerVersionStatus({
    this.remoteVersion,
    this.peerIsOlder = false,
    this.peerIsNewer = false,
    this.hasStreamV1 = false,
    this.hasUniversalQr = false,
  });

  bool get hasMismatch => peerIsOlder || peerIsNewer;

  static PeerVersionStatus? fromPacked(int packed) {
    if (packed == 0) return null;
    final flags = packed & 0xFFFF;
    if ((flags & 0x01) == 0) return null;
    final known = (flags & 0x02) != 0;
    final major = (packed >> 48) & 0xFFFF;
    final minor = (packed >> 32) & 0xFFFF;
    final patch = (packed >> 16) & 0xFFFF;
    return PeerVersionStatus(
      remoteVersion: known ? '$major.$minor.$patch' : null,
      peerIsOlder: (flags & 0x04) != 0,
      peerIsNewer: (flags & 0x08) != 0,
      hasStreamV1: (flags & 0x10) != 0,
      hasUniversalQr: (flags & 0x20) != 0,
    );
  }
}

/// Abstract backend interface wrapping all `koestream-ffi` operations.
/// Allows clean dependency injection of a fake backend in widget tests.
abstract class KoeStreamBackend {
  Future<void> initialize();
  Future<FfiNodeIdentityInfo> initNode({
    required String peerId,
    required String displayName,
  });
  Future<List<String>> getLocalIps();
  Future<String> computeActiveUri({
    required FfiStreamConfig config,
    String? advertisedIp,
  });
  Future<FfiQrPairingData> generateQrPairing({required int signalingPort});
  Future<FfiQrPairingData> parseQrPairingUri({required String rawUri});
  Future<void> authorizePairingOtp({required String otp});
  Future<List<FfiTrustedPeer>> listTrustedPeers();
  Future<bool> revokeTrustedPeer({required String peerId});

  Future<String> startMobileServer({required FfiStreamConfig config});
  Future<void> stopMobileServer();
  Future<String> updateServerConfig({required FfiStreamConfig config});
  Future<FfiTrustedPeer> pairWithRemotePc({required String qrUri});

  Future<void> startDiscovery({required int beaconPort});
  Future<void> stopDiscovery();
  Future<List<FfiDiscoveredDevice>> scanNetwork({required int controlPort});
  Future<List<FfiDiscoveredDevice>> listDiscoveredDevices();
  Future<List<FfiAdbDevice>> listUsbAdbDevices();
  Future<void> enableUsbAdbTunnel({
    String? serial,
    required int controlPort,
    required int rtspPort,
    required int reverseSignalingPort,
  });
  Future<String> connectToDevice({
    required String ip,
    required int controlPort,
    String? otpToken,
    required bool isUsb,
    required bool requirePqcOverUsb,
  });
  Future<void> disconnectDevice();

  Future<void> setPreviewEnabled({required bool enabled});
  Future<void> setVideoTransforms({
    required int rotationQuarters,
    required bool mirror,
    required bool freeze,
  });
  Future<void> setAudioControls({
    required int gainPct,
    required bool muted,
    required bool monitorOnSpeakers,
  });
  Future<void> setAudioOutputIndex({required int index});
  Future<FfiVirtualDriverStatus> getVirtualDriverStatus();
  Future<void> restartVirtualCamera();

  Future<int> sendFilesToPeer({required List<String> filePaths});
  Future<void> sendClipboardToPeer({required String text});
  Future<void> cancelActiveTransfer();
  Future<void> setConfirmIncomingTransfers({required bool enabled});
  Future<void> respondIncomingTransfer({
    required String transferId,
    required bool accept,
  });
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
  });
  ({int width, int height, int fps})? takeRemoteCaptureConfig();
  PeerVersionStatus? getPeerVersionStatus();

  Future<String?> loadSttModel({
    required String engineKind,
    required String ortLibraryPath,
    required String modelDir,
    int threads = 4,
  });
  Future<void> unloadSttModel();
  Future<bool> setSttListening({required bool enabled});
  int getSttStateBits();
  String? takeSttTranscript();
  String? getSttLastError();

  Stream<FfiStreamTelemetry> subscribeTelemetry();
  Stream<FfiPreviewFrame> subscribePreviewFrames();
  Stream<List<FfiDiscoveredDevice>> subscribeDiscoveredDevices();
  Stream<FfiTransferProgress?> subscribeTransferProgress();
  Stream<FfiClipboardNotice> subscribeClipboardNotices();
}

/// Production backend backed by `koestream-ffi` (`flutter_rust_bridge` v2).
class RustKoeStreamBackend implements KoeStreamBackend {
  bool _initialized = false;
  void Function(int)? _setConfirmFn;
  int Function(int, int)? _respondTransferFn;
  void Function(int)? _setAudioOutputIdxFn;
  int Function(int, int, int, int, int, int, int, int, int, int, int, int)?
      _remoteBenchCfgFn;
  int Function()? _takeRemoteCapCfgFn;
  int Function()? _getPeerVersionStatusFn;
  int Function(
    ffi.Pointer<ffi.Uint8>,
    int,
    ffi.Pointer<ffi.Uint8>,
    int,
    ffi.Pointer<ffi.Uint8>,
    int,
    int,
  )? _sttLoadModelFn;
  void Function()? _sttUnloadModelFn;
  int Function(int)? _sttSetListeningFn;
  int Function()? _sttStateBitsFn;
  int Function(ffi.Pointer<ffi.Uint8>, int)? _sttTakeTranscriptFn;
  int Function(ffi.Pointer<ffi.Uint8>, int)? _sttTakeLastErrorFn;

  String? _resolveLibraryPath() {
    if (Platform.isWindows) {
      final exeDir = File(Platform.resolvedExecutable).parent.path;
      final candidates = [
        '$exeDir\\koestream_ffi.dll',
        'rust\\target\\release\\koestream_ffi.dll',
        'rust\\target\\debug\\koestream_ffi.dll',
      ];
      for (final path in candidates) {
        if (File(path).existsSync()) {
          return path;
        }
      }
      return null;
    }
    if (Platform.isLinux) {
      final exeDir = File(Platform.resolvedExecutable).parent.path;
      final candidates = [
        '$exeDir/lib/libkoestream_ffi.so',
        'rust/target/release/libkoestream_ffi.so',
        'rust/target/debug/libkoestream_ffi.so',
      ];
      for (final path in candidates) {
        if (File(path).existsSync()) {
          return path;
        }
      }
      return null;
    }
    return null;
  }

  @override
  Future<void> initialize() async {
    if (_initialized) return;
    final resolvedPath = _resolveLibraryPath();
    final extLib =
        resolvedPath != null ? ExternalLibrary.open(resolvedPath) : null;
    await RustLib.init(externalLibrary: extLib);
    try {
      final ffi.DynamicLibrary dylib = Platform.isAndroid
          ? ffi.DynamicLibrary.open('libkoestream_ffi.so')
          : (resolvedPath != null
              ? ffi.DynamicLibrary.open(resolvedPath)
              : ffi.DynamicLibrary.process());
      _setConfirmFn = dylib.lookupFunction<ffi.Void Function(ffi.Uint8),
          void Function(int)>('koestream_set_confirm_incoming');
      _respondTransferFn = dylib.lookupFunction<
          ffi.Uint8 Function(ffi.Uint64, ffi.Uint8),
          int Function(int, int)>('koestream_respond_incoming_transfer');
      _setAudioOutputIdxFn = dylib.lookupFunction<
          ffi.Void Function(ffi.Int32),
          void Function(int)>('koestream_set_audio_output_index');
      _remoteBenchCfgFn = dylib.lookupFunction<
          ffi.Int32 Function(
            ffi.Uint8,
            ffi.Uint8,
            ffi.Uint8,
            ffi.Uint8,
            ffi.Uint16,
            ffi.Uint8,
            ffi.Uint8,
            ffi.Uint8,
            ffi.Uint32,
            ffi.Uint32,
            ffi.Uint32,
            ffi.Uint8,
          ),
          int Function(
            int,
            int,
            int,
            int,
            int,
            int,
            int,
            int,
            int,
            int,
            int,
            int,
          )>('koestream_remote_configure_benchmark');
      _takeRemoteCapCfgFn =
          dylib.lookupFunction<ffi.Uint64 Function(), int Function()>(
        'koestream_take_remote_capture_config',
      );
      _getPeerVersionStatusFn =
          dylib.lookupFunction<ffi.Uint64 Function(), int Function()>(
        'koestream_get_peer_version_status',
      );
      _sttLoadModelFn = dylib.lookupFunction<
          ffi.Int32 Function(
            ffi.Pointer<ffi.Uint8>,
            ffi.Int32,
            ffi.Pointer<ffi.Uint8>,
            ffi.Int32,
            ffi.Pointer<ffi.Uint8>,
            ffi.Int32,
            ffi.Uint32,
          ),
          int Function(
            ffi.Pointer<ffi.Uint8>,
            int,
            ffi.Pointer<ffi.Uint8>,
            int,
            ffi.Pointer<ffi.Uint8>,
            int,
            int,
          )>('koestream_stt_load_model');
      _sttUnloadModelFn =
          dylib.lookupFunction<ffi.Void Function(), void Function()>(
        'koestream_stt_unload_model',
      );
      _sttSetListeningFn = dylib.lookupFunction<
          ffi.Int32 Function(ffi.Uint8),
          int Function(int)>('koestream_stt_set_listening');
      _sttStateBitsFn =
          dylib.lookupFunction<ffi.Uint32 Function(), int Function()>(
        'koestream_stt_state_bits',
      );
      _sttTakeTranscriptFn = dylib.lookupFunction<
          ffi.Int32 Function(ffi.Pointer<ffi.Uint8>, ffi.Int32),
          int Function(ffi.Pointer<ffi.Uint8>, int)>(
        'koestream_stt_take_transcript',
      );
      _sttTakeLastErrorFn = dylib.lookupFunction<
          ffi.Int32 Function(ffi.Pointer<ffi.Uint8>, ffi.Int32),
          int Function(ffi.Pointer<ffi.Uint8>, int)>(
        'koestream_stt_take_last_error',
      );
    } catch (_) {}
    _initialized = true;
  }

  @override
  Future<FfiNodeIdentityInfo> initNode({
    required String peerId,
    required String displayName,
  }) =>
      frb.initNode(peerId: peerId, displayName: displayName);

  @override
  Future<List<String>> getLocalIps() => frb.getLocalIps();

  @override
  Future<String> computeActiveUri({
    required FfiStreamConfig config,
    String? advertisedIp,
  }) =>
      frb.computeActiveUri(config: config, advertisedIp: advertisedIp);

  @override
  Future<FfiQrPairingData> generateQrPairing({required int signalingPort}) =>
      frb.generateQrPairing(signalingPort: signalingPort);

  @override
  Future<FfiQrPairingData> parseQrPairingUri({required String rawUri}) =>
      frb.parseQrPairingUri(rawUri: rawUri);

  @override
  Future<void> authorizePairingOtp({required String otp}) =>
      frb.authorizePairingOtp(otp: otp);

  @override
  Future<List<FfiTrustedPeer>> listTrustedPeers() => frb.listTrustedPeers();

  @override
  Future<bool> revokeTrustedPeer({required String peerId}) =>
      frb.revokeTrustedPeer(peerId: peerId);

  @override
  Future<String> startMobileServer({required FfiStreamConfig config}) =>
      frb.startMobileServer(config: config);

  @override
  Future<void> stopMobileServer() => frb.stopMobileServer();

  @override
  Future<String> updateServerConfig({required FfiStreamConfig config}) =>
      frb.updateServerConfig(config: config);

  @override
  Future<FfiTrustedPeer> pairWithRemotePc({required String qrUri}) =>
      frb.pairWithRemotePc(qrUri: qrUri);

  @override
  Future<void> startDiscovery({required int beaconPort}) =>
      frb.startDiscovery(beaconPort: beaconPort);

  @override
  Future<void> stopDiscovery() => frb.stopDiscovery();

  @override
  Future<List<FfiDiscoveredDevice>> scanNetwork({required int controlPort}) =>
      frb.scanNetwork(controlPort: controlPort);

  @override
  Future<List<FfiDiscoveredDevice>> listDiscoveredDevices() =>
      frb.listDiscoveredDevices();

  @override
  Future<List<FfiAdbDevice>> listUsbAdbDevices() => frb.listUsbAdbDevices();

  @override
  Future<void> enableUsbAdbTunnel({
    String? serial,
    required int controlPort,
    required int rtspPort,
    required int reverseSignalingPort,
  }) =>
      frb.enableUsbAdbTunnel(
        serial: serial,
        controlPort: controlPort,
        rtspPort: rtspPort,
        reverseSignalingPort: reverseSignalingPort,
      );

  @override
  Future<String> connectToDevice({
    required String ip,
    required int controlPort,
    String? otpToken,
    required bool isUsb,
    required bool requirePqcOverUsb,
  }) =>
      frb.connectToDevice(
        ip: ip,
        controlPort: controlPort,
        otpToken: otpToken,
        isUsb: isUsb,
        requirePqcOverUsb: requirePqcOverUsb,
      );

  @override
  Future<void> disconnectDevice() => frb.disconnectDevice();

  @override
  Future<void> setPreviewEnabled({required bool enabled}) =>
      frb.setPreviewEnabled(enabled: enabled);

  @override
  Future<void> setVideoTransforms({
    required int rotationQuarters,
    required bool mirror,
    required bool freeze,
  }) =>
      frb.setVideoTransforms(
        rotationQuarters: rotationQuarters,
        mirror: mirror,
        freeze: freeze,
      );

  @override
  Future<void> setAudioControls({
    required int gainPct,
    required bool muted,
    required bool monitorOnSpeakers,
  }) =>
      frb.setAudioControls(
        gainPct: gainPct,
        muted: muted,
        monitorOnSpeakers: monitorOnSpeakers,
      );

  @override
  Future<void> setAudioOutputIndex({required int index}) async {
    _setAudioOutputIdxFn?.call(index);
  }

  @override
  Future<FfiVirtualDriverStatus> getVirtualDriverStatus() =>
      frb.getVirtualDriverStatus();

  @override
  Future<void> restartVirtualCamera() => frb.restartVirtualCamera();

  @override
  PeerVersionStatus? getPeerVersionStatus() {
    final fn = _getPeerVersionStatusFn;
    if (fn == null) return null;
    return PeerVersionStatus.fromPacked(fn());
  }

  ffi.Pointer<ffi.Uint8>? _allocNativeBuf(int size) {
    if (size <= 0) return null;
    try {
      if (Platform.isWindows) {
        final kernel = ffi.DynamicLibrary.open('kernel32.dll');
        final heap = kernel
            .lookupFunction<ffi.Pointer<ffi.Void> Function(),
                ffi.Pointer<ffi.Void> Function()>('GetProcessHeap')();
        final alloc = kernel.lookupFunction<
            ffi.Pointer<ffi.Uint8> Function(
              ffi.Pointer<ffi.Void>,
              ffi.Uint32,
              ffi.IntPtr,
            ),
            ffi.Pointer<ffi.Uint8> Function(
              ffi.Pointer<ffi.Void>,
              int,
              int,
            )>('HeapAlloc');
        final p = alloc(heap, 0, size);
        return p == ffi.nullptr ? null : p;
      } else {
        final libc = ffi.DynamicLibrary.open('libc.so.6');
        final malloc = libc.lookupFunction<
            ffi.Pointer<ffi.Uint8> Function(ffi.IntPtr),
            ffi.Pointer<ffi.Uint8> Function(int)>('malloc');
        final p = malloc(size);
        return p == ffi.nullptr ? null : p;
      }
    } catch (_) {
      return null;
    }
  }

  void _freeNativeBuf(ffi.Pointer<ffi.Uint8> ptr) {
    try {
      if (Platform.isWindows) {
        final kernel = ffi.DynamicLibrary.open('kernel32.dll');
        final heap = kernel
            .lookupFunction<ffi.Pointer<ffi.Void> Function(),
                ffi.Pointer<ffi.Void> Function()>('GetProcessHeap')();
        final free = kernel.lookupFunction<
            ffi.Int32 Function(
              ffi.Pointer<ffi.Void>,
              ffi.Uint32,
              ffi.Pointer<ffi.Uint8>,
            ),
            int Function(
              ffi.Pointer<ffi.Void>,
              int,
              ffi.Pointer<ffi.Uint8>,
            )>('HeapFree');
        free(heap, 0, ptr);
      } else {
        final libc = ffi.DynamicLibrary.open('libc.so.6');
        final free = libc.lookupFunction<
            ffi.Void Function(ffi.Pointer<ffi.Uint8>),
            void Function(ffi.Pointer<ffi.Uint8>)>('free');
        free(ptr);
      }
    } catch (_) {}
  }

  ffi.Pointer<ffi.Uint8>? _allocUtf8Bytes(String value, List<int> bytes) {
    final ptr = _allocNativeBuf(bytes.isEmpty ? 1 : bytes.length);
    if (ptr != null && bytes.isNotEmpty) {
      ptr.asTypedList(bytes.length).setAll(0, bytes);
    }
    return ptr;
  }

  String? _readUtf8FromFn(
    int Function(ffi.Pointer<ffi.Uint8>, int)? fn, {
    int cap = 16384,
  }) {
    if (fn == null) return null;
    final buf = _allocNativeBuf(cap);
    if (buf == null) return null;
    try {
      final len = fn(buf, cap);
      if (len <= 0) return null;
      return utf8.decode(buf.asTypedList(len), allowMalformed: true);
    } finally {
      _freeNativeBuf(buf);
    }
  }

  @override
  Future<String?> loadSttModel({
    required String engineKind,
    required String ortLibraryPath,
    required String modelDir,
    int threads = 4,
  }) async {
    final fn = _sttLoadModelFn;
    if (fn == null) return 'STT bridge unavailable';
    final eBytes = utf8.encode(engineKind);
    final oBytes = utf8.encode(ortLibraryPath);
    final mBytes = utf8.encode(modelDir);
    final ePtr = _allocUtf8Bytes(engineKind, eBytes);
    final oPtr = _allocUtf8Bytes(ortLibraryPath, oBytes);
    final mPtr = _allocUtf8Bytes(modelDir, mBytes);
    if (ePtr == null || oPtr == null || mPtr == null) {
      if (ePtr != null) _freeNativeBuf(ePtr);
      if (oPtr != null) _freeNativeBuf(oPtr);
      if (mPtr != null) _freeNativeBuf(mPtr);
      return 'Native buffer allocation failed';
    }
    try {
      final rc = fn(
        ePtr,
        eBytes.length,
        oPtr,
        oBytes.length,
        mPtr,
        mBytes.length,
        threads,
      );
      if (rc == 0) return null;
      return getSttLastError() ?? 'Failed to load STT model';
    } finally {
      _freeNativeBuf(ePtr);
      _freeNativeBuf(oPtr);
      _freeNativeBuf(mPtr);
    }
  }

  @override
  Future<void> unloadSttModel() async {
    _sttUnloadModelFn?.call();
  }

  @override
  Future<bool> setSttListening({required bool enabled}) async {
    final fn = _sttSetListeningFn;
    if (fn == null) return false;
    return fn(enabled ? 1 : 0) == 0;
  }

  @override
  int getSttStateBits() {
    return _sttStateBitsFn?.call() ?? 0;
  }

  @override
  String? takeSttTranscript() => _readUtf8FromFn(_sttTakeTranscriptFn);

  @override
  String? getSttLastError() => _readUtf8FromFn(_sttTakeLastErrorFn, cap: 4096);

  @override
  Future<int> sendFilesToPeer({required List<String> filePaths}) =>
      frb.sendFilesToPeer(filePaths: filePaths);

  @override
  Future<void> sendClipboardToPeer({required String text}) =>
      frb.sendClipboardToPeer(text: text);

  @override
  Future<void> cancelActiveTransfer() => frb.cancelActiveTransfer();

  @override
  Future<void> setConfirmIncomingTransfers({required bool enabled}) async {
    _setConfirmFn?.call(enabled ? 1 : 0);
  }

  @override
  Future<void> respondIncomingTransfer({
    required String transferId,
    required bool accept,
  }) async {
    final parsed =
        BigInt.tryParse(transferId.trim(), radix: 16)?.toSigned(64).toInt();
    if (parsed != null) {
      _respondTransferFn?.call(parsed, accept ? 1 : 0);
    }
  }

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
  }) async {
    final fn = _remoteBenchCfgFn;
    if (fn == null) return false;
    final parts = ip.trim().split('.');
    if (parts.length != 4) return false;
    final octets = parts.map(int.tryParse).toList();
    if (octets.any((o) => o == null || o < 0 || o > 255)) return false;
    final protoIdx = switch (protocol) {
      FfiStreamingProtocol.webRtc => 0,
      FfiStreamingProtocol.rtsp => 1,
      FfiStreamingProtocol.srt => 2,
    };
    final secIdx = securityMode == FfiSecurityMode.zeroTrustPqc ? 1 : 0;
    final rtspTcp =
        rtspTransport == FfiRtspTransportMode.tcpInterleaved ? 1 : 0;
    final rc = fn(
      octets[0]!,
      octets[1]!,
      octets[2]!,
      octets[3]!,
      controlPort,
      protoIdx,
      secIdx,
      rtspTcp,
      width,
      height,
      fps,
      restore ? 1 : 0,
    );
    return rc == 0;
  }

  @override
  ({int width, int height, int fps})? takeRemoteCaptureConfig() {
    final fn = _takeRemoteCapCfgFn;
    if (fn == null) return null;
    final packed = fn();
    if (packed == 0) return null;
    final w = (packed >> 32) & 0xFFFFFFFF;
    final h = (packed >> 16) & 0xFFFF;
    final fps = packed & 0xFFFF;
    if (w == 0 || h == 0 || fps == 0) return null;
    return (width: w, height: h, fps: fps);
  }

  @override
  Stream<FfiStreamTelemetry> subscribeTelemetry() => frb.subscribeTelemetry();

  @override
  Stream<FfiPreviewFrame> subscribePreviewFrames() =>
      frb.subscribePreviewFrames();

  @override
  Stream<List<FfiDiscoveredDevice>> subscribeDiscoveredDevices() =>
      frb.subscribeDiscoveredDevices();

  @override
  Stream<FfiTransferProgress?> subscribeTransferProgress() =>
      frb.subscribeTransferProgress();

  @override
  Stream<FfiClipboardNotice> subscribeClipboardNotices() =>
      frb.subscribeClipboardNotices();
}

/// Pure-Dart helpers for `FfiStreamConfig` presets, copies, and instant URI preview.
class StreamConfigHelpers {
  static FfiStreamConfig fromPreset(StreamPreset preset) {
    switch (preset) {
      case StreamPreset.videoCall:
        return defaultConfig(
          protocol: FfiStreamingProtocol.webRtc,
          securityMode: FfiSecurityMode.zeroTrustPqc,
          width: 1920,
          height: 1080,
          fps: 30,
          videoBitrateBps: 5000000,
          audioBitrateBps: 128000,
        );
      case StreamPreset.rtspLowLatency:
        return defaultConfig(
          protocol: FfiStreamingProtocol.rtsp,
          securityMode: FfiSecurityMode.open,
          rtspTransport: FfiRtspTransportMode.udpUnicast,
          width: 1920,
          height: 1080,
          fps: 30,
          videoBitrateBps: 6000000,
          audioBitrateBps: 192000,
        );
      case StreamPreset.obsBroadcast:
        return defaultConfig(
          protocol: FfiStreamingProtocol.srt,
          width: 1920,
          height: 1080,
          fps: 60,
          videoBitrateBps: 12000000,
          audioBitrateBps: 192000,
          srtLatencyMs: 80,
        );
      case StreamPreset.batterySaver:
        return defaultConfig(
          protocol: FfiStreamingProtocol.webRtc,
          securityMode: FfiSecurityMode.zeroTrustPqc,
          width: 960,
          height: 540,
          fps: 24,
          videoBitrateBps: 2000000,
          audioBitrateBps: 64000,
        );
      case StreamPreset.audioOnly:
        return defaultConfig(
          protocol: FfiStreamingProtocol.rtsp,
          width: 1280,
          height: 720,
          fps: 30,
          videoBitrateBps: 2000000,
          audioBitrateBps: 192000,
          audioOnly: true,
        );
    }
  }

  static FfiStreamConfig defaultConfig({
    FfiStreamingProtocol protocol = FfiStreamingProtocol.rtsp,
    FfiSecurityMode securityMode = FfiSecurityMode.zeroTrustPqc,
    int controlPort = 8765,
    int rtspPort = 8554,
    int srtPort = 9000,
    int whepHttpPort = 8768,
    FfiVideoCodec videoCodec = FfiVideoCodec.h264,
    int width = 1280,
    int height = 720,
    int fps = 30,
    int videoBitrateBps = 4000000,
    double gopSeconds = 1.0,
    String cameraLens = 'back_main',
    bool torchEnabled = false,
    bool mirrorHorizontal = false,
    bool audioOnly = false,
    bool micEnabled = true,
    bool noiseSuppression = true,
    FfiAudioCodec audioCodec = FfiAudioCodec.opus,
    FfiAudioFrameDuration audioFrameDuration = FfiAudioFrameDuration.ms20,
    int audioBitrateBps = 128000,
    bool audioInbandFec = true,
    bool isUsbSession = false,
    bool requirePqcOverUsb = false,
    FfiWebRtcCongestionControl webrtcCc =
        FfiWebRtcCongestionControl.adaptiveGcc,
    bool webrtcNackPli = true,
    FfiWebRtcJitterTarget webrtcJitter = FfiWebRtcJitterTarget.balanced40Ms,
    bool webrtcSframePqc = true,
    bool webrtcHostOnlyIce = true,
    FfiRtspTransportMode rtspTransport = FfiRtspTransportMode.udpUnicast,
    FfiRtspVersionPolicy rtspVersionPolicy = FfiRtspVersionPolicy.auto,
    String rtspStreamPath = '/live',
    bool rtspOpenAuthEnabled = false,
    String rtspOpenAuthUser = '',
    String rtspOpenAuthPass = '',
    int srtLatencyMs = 40,
    int srtArqOverheadPct = 25,
    bool srtTlpktdrop = true,
    String srtOpenPassphrase = '',
  }) {
    return FfiStreamConfig(
      protocol: protocol,
      securityMode: securityMode,
      controlPort: controlPort,
      rtspPort: rtspPort,
      srtPort: srtPort,
      whepHttpPort: whepHttpPort,
      videoCodec: videoCodec,
      width: width,
      height: height,
      fps: fps,
      videoBitrateBps: videoBitrateBps,
      gopSeconds: gopSeconds,
      cameraLens: cameraLens,
      torchEnabled: torchEnabled,
      mirrorHorizontal: mirrorHorizontal,
      audioOnly: audioOnly,
      micEnabled: micEnabled,
      noiseSuppression: noiseSuppression,
      audioCodec: audioCodec,
      audioFrameDuration: audioFrameDuration,
      audioBitrateBps: audioBitrateBps,
      audioInbandFec: audioInbandFec,
      isUsbSession: isUsbSession,
      requirePqcOverUsb: requirePqcOverUsb,
      webrtcCc: webrtcCc,
      webrtcNackPli: webrtcNackPli,
      webrtcJitter: webrtcJitter,
      webrtcSframePqc: webrtcSframePqc,
      webrtcHostOnlyIce: webrtcHostOnlyIce,
      rtspTransport: rtspTransport,
      rtspVersionPolicy: rtspVersionPolicy,
      rtspStreamPath: rtspStreamPath,
      rtspOpenAuthEnabled: rtspOpenAuthEnabled,
      rtspOpenAuthUser: rtspOpenAuthUser,
      rtspOpenAuthPass: rtspOpenAuthPass,
      srtLatencyMs: srtLatencyMs,
      srtArqOverheadPct: srtArqOverheadPct,
      srtTlpktdrop: srtTlpktdrop,
      srtOpenPassphrase: srtOpenPassphrase,
    );
  }

  static FfiStreamConfig copyWith(
    FfiStreamConfig c, {
    FfiStreamingProtocol? protocol,
    FfiSecurityMode? securityMode,
    int? controlPort,
    int? rtspPort,
    int? srtPort,
    int? whepHttpPort,
    FfiVideoCodec? videoCodec,
    int? width,
    int? height,
    int? fps,
    int? videoBitrateBps,
    double? gopSeconds,
    String? cameraLens,
    bool? torchEnabled,
    bool? mirrorHorizontal,
    bool? audioOnly,
    bool? micEnabled,
    bool? noiseSuppression,
    FfiAudioCodec? audioCodec,
    FfiAudioFrameDuration? audioFrameDuration,
    int? audioBitrateBps,
    bool? audioInbandFec,
    bool? isUsbSession,
    bool? requirePqcOverUsb,
    FfiWebRtcCongestionControl? webrtcCc,
    bool? webrtcNackPli,
    FfiWebRtcJitterTarget? webrtcJitter,
    bool? webrtcSframePqc,
    bool? webrtcHostOnlyIce,
    FfiRtspTransportMode? rtspTransport,
    FfiRtspVersionPolicy? rtspVersionPolicy,
    String? rtspStreamPath,
    bool? rtspOpenAuthEnabled,
    String? rtspOpenAuthUser,
    String? rtspOpenAuthPass,
    int? srtLatencyMs,
    int? srtArqOverheadPct,
    bool? srtTlpktdrop,
    String? srtOpenPassphrase,
  }) {
    return FfiStreamConfig(
      protocol: protocol ?? c.protocol,
      securityMode: securityMode ?? c.securityMode,
      controlPort: controlPort ?? c.controlPort,
      rtspPort: rtspPort ?? c.rtspPort,
      srtPort: srtPort ?? c.srtPort,
      whepHttpPort: whepHttpPort ?? c.whepHttpPort,
      videoCodec: videoCodec ?? c.videoCodec,
      width: width ?? c.width,
      height: height ?? c.height,
      fps: fps ?? c.fps,
      videoBitrateBps: videoBitrateBps ?? c.videoBitrateBps,
      gopSeconds: gopSeconds ?? c.gopSeconds,
      cameraLens: cameraLens ?? c.cameraLens,
      torchEnabled: torchEnabled ?? c.torchEnabled,
      mirrorHorizontal: mirrorHorizontal ?? c.mirrorHorizontal,
      audioOnly: audioOnly ?? c.audioOnly,
      micEnabled: micEnabled ?? c.micEnabled,
      noiseSuppression: noiseSuppression ?? c.noiseSuppression,
      audioCodec: audioCodec ?? c.audioCodec,
      audioFrameDuration: audioFrameDuration ?? c.audioFrameDuration,
      audioBitrateBps: audioBitrateBps ?? c.audioBitrateBps,
      audioInbandFec: audioInbandFec ?? c.audioInbandFec,
      isUsbSession: isUsbSession ?? c.isUsbSession,
      requirePqcOverUsb: requirePqcOverUsb ?? c.requirePqcOverUsb,
      webrtcCc: webrtcCc ?? c.webrtcCc,
      webrtcNackPli: webrtcNackPli ?? c.webrtcNackPli,
      webrtcJitter: webrtcJitter ?? c.webrtcJitter,
      webrtcSframePqc: webrtcSframePqc ?? c.webrtcSframePqc,
      webrtcHostOnlyIce: webrtcHostOnlyIce ?? c.webrtcHostOnlyIce,
      rtspTransport: rtspTransport ?? c.rtspTransport,
      rtspVersionPolicy: rtspVersionPolicy ?? c.rtspVersionPolicy,
      rtspStreamPath: rtspStreamPath ?? c.rtspStreamPath,
      rtspOpenAuthEnabled: rtspOpenAuthEnabled ?? c.rtspOpenAuthEnabled,
      rtspOpenAuthUser: rtspOpenAuthUser ?? c.rtspOpenAuthUser,
      rtspOpenAuthPass: rtspOpenAuthPass ?? c.rtspOpenAuthPass,
      srtLatencyMs: srtLatencyMs ?? c.srtLatencyMs,
      srtArqOverheadPct: srtArqOverheadPct ?? c.srtArqOverheadPct,
      srtTlpktdrop: srtTlpktdrop ?? c.srtTlpktdrop,
      srtOpenPassphrase: srtOpenPassphrase ?? c.srtOpenPassphrase,
    );
  }

  /// Computes the exact active wire URI matching Rust's `build_active_uri`.
  static String buildActiveUri(FfiStreamConfig c, String advertisedIp) {
    final host = advertisedIp.trim().isEmpty ? '127.0.0.1' : advertisedIp.trim();
    final effectiveProto = c.isUsbSession ? FfiStreamingProtocol.rtsp : c.protocol;
    final effectiveMode = (c.isUsbSession && !c.requirePqcOverUsb)
        ? FfiSecurityMode.open
        : c.securityMode;

    switch (effectiveProto) {
      case FfiStreamingProtocol.webRtc:
        return effectiveMode == FfiSecurityMode.open
            ? 'http://$host:${c.whepHttpPort}/whep'
            : 'koestream+webrtc://$host:${c.controlPort}';
      case FfiStreamingProtocol.rtsp:
        final scheme =
            effectiveMode == FfiSecurityMode.open ? 'rtsp' : 'rtsps';
        final rawPath = c.rtspStreamPath.trim();
        final path = (c.audioOnly && (rawPath.isEmpty || rawPath == '/live'))
            ? '/audio'
            : (rawPath.startsWith('/') ? rawPath : '/$rawPath');
        return '$scheme://$host:${c.rtspPort}$path';
      case FfiStreamingProtocol.srt:
        if (effectiveMode == FfiSecurityMode.zeroTrustPqc) {
          return 'koestream+srt://$host:${c.srtPort}';
        }
        final base = 'srt://$host:${c.srtPort}?mode=caller&latency=${c.srtLatencyMs}';
        final pass = c.srtOpenPassphrase.trim();
        return pass.isNotEmpty
            ? '$base&pbkeylen=32&passphrase=$pass'
            : base;
    }
  }
}

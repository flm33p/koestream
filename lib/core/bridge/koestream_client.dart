import 'dart:io';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'api.dart' as frb;
import 'frb_generated.dart';
import 'models.dart';

export 'models.dart';

/// Quick scenario presets mapping cleanly onto `FfiStreamConfig`.
enum StreamPreset {
  videoCall,
  obsBroadcast,
  batterySaver,
  audioOnly,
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
  Future<FfiVirtualDriverStatus> getVirtualDriverStatus();
  Future<void> restartVirtualCamera();

  Future<int> sendFilesToPeer({required List<String> filePaths});
  Future<void> sendClipboardToPeer({required String text});
  Future<void> cancelActiveTransfer();

  Stream<FfiStreamTelemetry> subscribeTelemetry();
  Stream<FfiPreviewFrame> subscribePreviewFrames();
  Stream<List<FfiDiscoveredDevice>> subscribeDiscoveredDevices();
  Stream<FfiTransferProgress?> subscribeTransferProgress();
  Stream<FfiClipboardNotice> subscribeClipboardNotices();
}

/// Production backend backed by `koestream-ffi` (`flutter_rust_bridge` v2).
class RustKoeStreamBackend implements KoeStreamBackend {
  bool _initialized = false;

  ExternalLibrary? _resolveExternalLibrary() {
    if (Platform.isWindows) {
      final exeDir = File(Platform.resolvedExecutable).parent.path;
      final candidates = [
        '$exeDir\\koestream_ffi.dll',
        'rust\\target\\release\\koestream_ffi.dll',
        'rust\\target\\debug\\koestream_ffi.dll',
      ];
      for (final path in candidates) {
        if (File(path).existsSync()) {
          return ExternalLibrary.open(path);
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
          return ExternalLibrary.open(path);
        }
      }
      return null;
    }
    return null;
  }

  @override
  Future<void> initialize() async {
    if (_initialized) return;
    await RustLib.init(externalLibrary: _resolveExternalLibrary());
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
  Future<FfiVirtualDriverStatus> getVirtualDriverStatus() =>
      frb.getVirtualDriverStatus();

  @override
  Future<void> restartVirtualCamera() => frb.restartVirtualCamera();

  @override
  Future<int> sendFilesToPeer({required List<String> filePaths}) =>
      frb.sendFilesToPeer(filePaths: filePaths);

  @override
  Future<void> sendClipboardToPeer({required String text}) =>
      frb.sendClipboardToPeer(text: text);

  @override
  Future<void> cancelActiveTransfer() => frb.cancelActiveTransfer();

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
          width: 1280,
          height: 720,
          fps: 30,
          videoBitrateBps: 4000000,
          audioBitrateBps: 128000,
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
          width: 960,
          height: 540,
          fps: 30,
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

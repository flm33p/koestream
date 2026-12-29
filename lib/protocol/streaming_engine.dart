import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import '../desktop/services/virtual_audio_service.dart';
import 'crypto_pairing_service.dart';
import 'discovery_service.dart';
import 'models.dart';
import 'rtp/rtp_packet.dart';
import 'transports/base_protocol_transport.dart';
import 'transports/protocol_transport_factory.dart';

// C-FFI Typedefs for native koestream_video_decoder.cpp (Windows Media Foundation)
typedef _VdecInitC = Int32 Function(
    Int32 codecId, Int32 width, Int32 height, Int32 fps);
typedef _VdecInitDart = int Function(
    int codecId, int width, int height, int fps);

typedef _VdecIsSupportedC = Int32 Function(Int32 codecId);
typedef _VdecIsSupportedDart = int Function(int codecId);

typedef _VdecSetRotationC = Void Function(Int32 quarterTurns);
typedef _VdecSetRotationDart = void Function(int quarterTurns);

typedef _VdecSetMirrorC = Void Function(Int32 mirrorHorizontal);
typedef _VdecSetMirrorDart = void Function(int mirrorHorizontal);

typedef _VdecGetBufC = Pointer<Uint8> Function(Int32 byteSize);
typedef _VdecGetBufDart = Pointer<Uint8> Function(int byteSize);

typedef _VdecDecodeNaluC = Int32 Function(
    Pointer<Uint8> naluBytes,
    Int32 naluLen,
    Int64 timestampUs,
    Int32 pushToVcam);
typedef _VdecDecodeNaluDart = int Function(
    Pointer<Uint8> naluBytes,
    int naluLen,
    int timestampUs,
    int pushToVcam);

typedef _VdecGetRgbaC = Pointer<Uint8> Function();
typedef _VdecGetRgbaDart = Pointer<Uint8> Function();

typedef _VdecGetIntC = Int32 Function();
typedef _VdecGetIntDart = int Function();

typedef _VdecCloseC = Void Function();
typedef _VdecCloseDart = void Function();

/// Native C-FFI Bridge to `native/video/koestream_video_decoder.cpp`
/// (Windows Media Foundation Hardware Decoder + Direct C++ Virtual Camera Injection).
class NativeVideoDecoderBridge {
  static final NativeVideoDecoderBridge instance = NativeVideoDecoderBridge._();

  _VdecInitDart? _init;
  _VdecIsSupportedDart? _isCodecSupported;
  _VdecSetRotationDart? _setRotation;
  _VdecSetMirrorDart? _setMirror;
  _VdecGetBufDart? _getInputBuf;
  _VdecDecodeNaluDart? _decodeNalu;
  _VdecGetRgbaDart? _getRgba;
  _VdecGetIntDart? _getWidth;
  _VdecGetIntDart? _getHeight;
  _VdecCloseDart? _close;

  NativeVideoDecoderBridge._() {
    if (!Platform.isWindows) return;
    try {
      final exe = DynamicLibrary.executable();
      _init = exe.lookupFunction<_VdecInitC, _VdecInitDart>(
          'koestream_vdec_init');
      try {
        _isCodecSupported = exe.lookupFunction<_VdecIsSupportedC, _VdecIsSupportedDart>(
            'koestream_vdec_is_codec_supported');
      } catch (_) {
        _isCodecSupported = null;
      }
      _setRotation = exe.lookupFunction<_VdecSetRotationC, _VdecSetRotationDart>(
          'koestream_vdec_set_rotation');
      try {
        _setMirror = exe.lookupFunction<_VdecSetMirrorC, _VdecSetMirrorDart>(
            'koestream_vdec_set_mirror');
      } catch (_) {
        _setMirror = null;
      }
      _getInputBuf = exe.lookupFunction<_VdecGetBufC, _VdecGetBufDart>(
          'koestream_vdec_get_input_buffer');
      _decodeNalu = exe.lookupFunction<_VdecDecodeNaluC, _VdecDecodeNaluDart>(
          'koestream_vdec_decode_nalu');
      _getRgba = exe.lookupFunction<_VdecGetRgbaC, _VdecGetRgbaDart>(
          'koestream_vdec_get_rgba_frame_ptr');
      _getWidth = exe.lookupFunction<_VdecGetIntC, _VdecGetIntDart>(
          'koestream_vdec_get_width');
      _getHeight = exe.lookupFunction<_VdecGetIntC, _VdecGetIntDart>(
          'koestream_vdec_get_height');
      _close = exe.lookupFunction<_VdecCloseC, _VdecCloseDart>(
          'koestream_vdec_close');
    } catch (_) {
      _init = null;
      _isCodecSupported = null;
      _setRotation = null;
      _setMirror = null;
      _getInputBuf = null;
      _decodeNalu = null;
      _getRgba = null;
      _getWidth = null;
      _getHeight = null;
      _close = null;
    }
  }

  bool get isSupported =>
      Platform.isWindows &&
      _init != null &&
      _decodeNalu != null &&
      _getRgba != null &&
      _getInputBuf != null;

  /// Checks if Windows Media Foundation has an active hardware or software decoder
  /// registered for the specified [VideoCodec].
  bool isCodecSupported(VideoCodec codec) {
    if (!Platform.isWindows) return codec == VideoCodec.h264;
    if (_isCodecSupported == null) return codec == VideoCodec.h264;
    final codecId = codec == VideoCodec.h265
        ? 1
        : (codec == VideoCodec.av1 ? 2 : 0);
    try {
      return _isCodecSupported!(codecId) == 1;
    } catch (_) {
      return codec == VideoCodec.h264;
    }
  }

  bool initDecoder({
    required VideoCodec codec,
    required int width,
    required int height,
    required int fps,
    int quarterTurns = 0,
    bool mirrorHorizontal = false,
  }) {
    if (!isSupported) return false;
    final codecId = codec == VideoCodec.h265
        ? 1
        : (codec == VideoCodec.av1 ? 2 : 0);
    try {
      final ok = _init!(codecId, width, height, fps) == 0;
      if (ok) {
        _setRotation?.call(quarterTurns);
        _setMirror?.call(mirrorHorizontal ? 1 : 0);
      }
      return ok;
    } catch (_) {
      return false;
    }
  }

  /// Sets the native hardware rotation (0 = 0°, 1 = 90° CW, 2 = 180°, 3 = 270° CW).
  void setRotation(int quarterTurns) {
    if (!isSupported || _setRotation == null) return;
    try {
      _setRotation!(quarterTurns);
    } catch (_) {}
  }

  /// Sets horizontal mirror mode (applied to both preview and Virtual Camera).
  void setMirror(bool mirrorHorizontal) {
    if (!isSupported || _setMirror == null) return;
    try {
      _setMirror!(mirrorHorizontal ? 1 : 0);
    } catch (_) {}
  }

  /// Decodes an encoded H.264/H.265 NALU in C++ via Windows Media Foundation
  /// and (when [pushToVcam] is true) injects the decoded frame directly in C++
  /// into `koestream_vcam.cpp` (`UnityCapture` / `OBS Virtual Camera`).
  int decodeNalu({
    required Uint8List naluBytes,
    required int timestampUs,
    bool pushToVcam = true,
  }) {
    if (!isSupported || naluBytes.isEmpty || _getInputBuf == null) return 0;
    try {
      final ptr = _getInputBuf!(naluBytes.length);
      if (ptr == nullptr) return 0;
      ptr.asTypedList(naluBytes.length).setRange(0, naluBytes.length, naluBytes);
      return _decodeNalu!(
        ptr,
        naluBytes.length,
        timestampUs,
        pushToVcam ? 1 : 0,
      );
    } catch (_) {
      return 0;
    }
  }

  /// Reads the latest decoded RGBA32 frame buffer for Flutter UI preview.
  (Uint8List rgbaBytes, int width, int height)? getLatestRgbaFrame() {
    if (!isSupported || _getRgba == null) return null;
    try {
      final ptr = _getRgba!();
      if (ptr == nullptr) return null;
      final w = _getWidth != null ? _getWidth!() : 0;
      final h = _getHeight != null ? _getHeight!() : 0;
      if (w <= 0 || h <= 0) return null;
      final len = w * h * 4;
      final view = ptr.asTypedList(len);
      return (Uint8List.fromList(view), w, h);
    } catch (_) {
      return null;
    }
  }

  void closeDecoder() {
    if (!isSupported) return;
    try {
      _close?.call();
    } catch (_) {}
  }
}

/// Lightweight pure-Flutter video frame holder replacing `RTCVideoRenderer`.
class NativeVideoRenderer {
  final ValueNotifier<ui.Image?> currentFrame = ValueNotifier<ui.Image?>(null);

  bool get renderVideo => currentFrame.value != null;

  Future<void> initialize() async {}

  void updateFrame(ui.Image nextImage) {
    final prev = currentFrame.value;
    currentFrame.value = nextImage;
    prev?.dispose();
  }

  Future<void> dispose() async {
    final prev = currentFrame.value;
    currentFrame.value = null;
    prev?.dispose();
  }
}

enum StreamConnectionState {
  idle,
  handshakingZeroTrust,
  streamingLive,
  reconnectingKeepAlive,
  stopped,
  error,
}

/// Represents a live streaming session with a single connected Android phone.
/// Delegates protocol-specific wire framing and signaling polymorphically to [transport].
class MobileStreamSession {
  final DiscoveredDevice device;
  StreamSettings settings;
  ProtocolTransport transport;
  StreamConnectionState state;
  final NativeVideoRenderer videoRenderer = NativeVideoRenderer();
  bool rendererInitialized = false;

  WebSocket? webSocket;
  Timer? pingTimer;
  Timer? statsTimer;

  final List<RtpPacket> pendingVideoRtpPackets = [];
  int totalBytesReceived = 0;
  int framesReceivedInWindow = 0;
  bool _isDecodingUiFrame = false;
  bool videoFrozen = false;

  double audioLevel = 0.0;
  double currentFps = 0.0;
  double bitrateMbps = 0.0;
  int rttMs = 12;
  int videoWidth = 1280;
  int videoHeight = 720;
  int prevBytesReceived = 0;
  DateTime? prevStatsTime;
  bool hasVideoTrack = false;
  bool hasAudioTrack = false;
  bool virtualAudioEnabled = true; // Active by default so VB-CABLE receives audio immediately
  bool audioMonitorEnabled = false; // Speaker monitor toggle in "Probar Audio y Vídeo"
  double audioMonitorVolume = 1.0; // Default 100% volume for VB-CABLE and monitor
  double micVolume = 1.0; // Default 100% microphone gain (0.0 to 2.0)
  String? activeAudioOutputDeviceId;
  int videoRotation = 0; // Default 0° horizontal / landscape
  bool mirrorHorizontal = false;

  MobileStreamSession({
    required this.device,
    required this.settings,
    ProtocolTransport? transport,
    this.state = StreamConnectionState.handshakingZeroTrust,
  }) : transport = transport ?? ProtocolTransportFactory.create(settings.protocol);

  Future<void> ensureRendererInitialized() async {
    if (Platform.environment.containsKey('FLUTTER_TEST')) return;
    if (!rendererInitialized) {
      await videoRenderer.initialize();
      rendererInitialized = true;
    }
  }

  /// Initializes the native Windows Media Foundation video decoder and WASAPI audio
  /// endpoint according to the session's active [settings].
  void initializeMediaPipeline() {
    if (Platform.environment.containsKey('FLUTTER_TEST')) return;

    final dims = settings.resolution.split('x');
    final w = dims.length == 2 ? (int.tryParse(dims[0]) ?? 1280) : 1280;
    final h = dims.length == 2 ? (int.tryParse(dims[1]) ?? 720) : 720;
    videoWidth = w;
    videoHeight = h;

    if (!settings.audioOnly) {
      NativeVideoDecoderBridge.instance.initDecoder(
        codec: settings.videoCodec,
        width: w,
        height: h,
        fps: settings.fps,
        quarterTurns: videoRotation,
        mirrorHorizontal: mirrorHorizontal || settings.mirrorHorizontal,
      );
    }

    if (audioMonitorEnabled) {
      setSpeakerMonitorMode(
        true,
        virtualCableDeviceId: activeAudioOutputDeviceId,
      );
    } else {
      routeAudioToDevice(activeAudioOutputDeviceId);
    }
  }

  /// Decodes an incoming video NALU in C++ (which immediately injects into
  /// `UnityCapture` / `OBS Virtual Camera` in C++) and updates the Flutter preview image.
  void decodeAndRenderVideoNalu(Uint8List naluBytes, int rtpTimestamp) {
    if (videoFrozen || settings.audioOnly) return;
    final decodedCount = NativeVideoDecoderBridge.instance.decodeNalu(
      naluBytes: naluBytes,
      timestampUs: rtpTimestamp * 11,
      pushToVcam: !videoFrozen,
    );
    if (decodedCount > 0 && !_isDecodingUiFrame) {
      final frame = NativeVideoDecoderBridge.instance.getLatestRgbaFrame();
      if (frame != null) {
        final (rgbaBytes, w, h) = frame;
        videoWidth = w;
        videoHeight = h;
        _isDecodingUiFrame = true;
        try {
          ui.decodeImageFromPixels(
            rgbaBytes,
            w,
            h,
            ui.PixelFormat.rgba8888,
            (ui.Image img) {
              _isDecodingUiFrame = false;
              videoRenderer.updateFrame(img);
            },
          );
        } catch (_) {
          _isDecodingUiFrame = false;
        }
      }
    }
  }

  /// Resolves the actual WASAPI playout deviceId for the active virtual audio cable
  /// (VB-CABLE, Virtual-Cables, VoiceMeeter, Sonar, Steam, etc.) and opens direct WASAPI output.
  ///
  /// When no virtual audio driver is installed on Windows, closes WASAPI playout instead
  /// of falling back to physical speakers so the mobile mic never causes speaker echo.
  Future<void> routeAudioToDevice(
    String? deviceId, {
    bool preserveMuteState = false,
  }) async {
    try {
      String? targetId = deviceId;
      final audioOutputs = NativeWasapiBridge.instance.listOutputDevices();

      if (targetId == null ||
          targetId.isEmpty ||
          targetId == 'wasapi_vbcable_input') {
        final virtualCandidates = audioOutputs
            .where((d) => WindowsWasapiAudioRouter.isSupportedVirtualEndpointName(
                d['name'] ?? ''))
            .toList()
          ..sort((a, b) {
            final pa = WindowsWasapiAudioRouter.driverPriority(
              WindowsWasapiAudioRouter.classifyEndpointName(a['name'] ?? '') ?? '',
            );
            final pb = WindowsWasapiAudioRouter.driverPriority(
              WindowsWasapiAudioRouter.classifyEndpointName(b['name'] ?? '') ?? '',
            );
            return pa.compareTo(pb);
          });
        targetId = virtualCandidates.firstOrNull?['id'];
      } else {
        final exact = audioOutputs
            .where((d) =>
                d['id'] == targetId &&
                !(d['name'] ?? '').toLowerCase().contains('16ch'))
            .firstOrNull;
        if (exact != null) {
          targetId = exact['id'];
        } else {
          final byLabel = audioOutputs
              .where((d) =>
                  !(d['name'] ?? '').toLowerCase().contains('16ch') &&
                  (d['name'] ?? '')
                      .toLowerCase()
                      .contains(targetId!.toLowerCase()))
              .firstOrNull;
          targetId = byLabel?['id'];
        }
      }

      if (!preserveMuteState) {
        virtualAudioEnabled = true;
      }

      if (targetId == null || targetId.isEmpty) {
        activeAudioOutputDeviceId = null;
        NativeWasapiBridge.instance.closeOutput();
      } else {
        activeAudioOutputDeviceId = targetId;
        final opened = NativeWasapiBridge.instance.openOutput(deviceId: targetId);
        if (!opened && NativeWasapiBridge.instance.isSupported) {
          NativeWasapiBridge.instance.closeOutput();
        }
      }
      applyAudioMonitorSettings();
    } catch (_) {}
  }

  /// Routes audio temporarily to the default PC physical speakers (when testing in "Escuchar micrófono en este PC")
  /// or back to VB-CABLE (`CABLE Input`) for Virtual Microphone operation.
  Future<void> setSpeakerMonitorMode(
    bool listenOnSpeakers, {
    String? virtualCableDeviceId,
  }) async {
    audioMonitorEnabled = listenOnSpeakers;
    if (virtualCableDeviceId != null && virtualCableDeviceId.isNotEmpty) {
      activeAudioOutputDeviceId = virtualCableDeviceId;
    }
    try {
      if (listenOnSpeakers) {
        NativeWasapiBridge.instance.openOutput(deviceId: 'default_physical');
      } else {
        await routeAudioToDevice(
          virtualCableDeviceId ?? activeAudioOutputDeviceId,
          preserveMuteState: true,
        );
      }
    } catch (_) {}
    applyAudioMonitorSettings();
  }

  void applyAudioMonitorSettings() {
    final shouldPlay = virtualAudioEnabled || audioMonitorEnabled;
    if (!shouldPlay) {
      audioLevel = 0.0;
    }
  }

  void updateSessionSettings(StreamSettings nextSettings) {
    final protocolChanged = settings.protocol != nextSettings.protocol;
    final codecOrResChanged = settings.videoCodec != nextSettings.videoCodec ||
        settings.resolution != nextSettings.resolution ||
        settings.fps != nextSettings.fps ||
        settings.audioOnly != nextSettings.audioOnly;
    final mirrorChanged =
        settings.mirrorHorizontal != nextSettings.mirrorHorizontal;
    settings = nextSettings;
    if (protocolChanged) {
      transport = ProtocolTransportFactory.create(nextSettings.protocol);
    }
    if (codecOrResChanged || protocolChanged) {
      pendingVideoRtpPackets.clear();
      NativeVideoDecoderBridge.instance.closeDecoder();
      initializeMediaPipeline();
    } else if (mirrorChanged) {
      NativeVideoDecoderBridge.instance.setMirror(
        mirrorHorizontal || nextSettings.mirrorHorizontal,
      );
    }
  }

  Future<void> dispose() async {
    pingTimer?.cancel();
    statsTimer?.cancel();
    await transport.disposeSession(this);
    try {
      await webSocket?.close();
    } catch (_) {}
    NativeVideoDecoderBridge.instance.closeDecoder();
    NativeWasapiBridge.instance.closeOutput();
    if (rendererInitialized) {
      await videoRenderer.dispose();
    }
  }
}

/// Real-time telemetry metrics updated during active KoeStream sessions.
class StreamTelemetry {
  final StreamConnectionState state;
  final DiscoveredDevice? connectedDevice;
  final List<MobileStreamSession> activeSessions;
  final String? activeEndpoint;
  final StreamingProtocol activeProtocol;
  final StreamSettings activeSettings;
  final bool audioOnly;
  final double currentFps;
  final double bitrateMbps;
  final double audioLevel;
  final int rttMs;
  final int droppedFrames;
  final bool isEncrypted;
  final bool isKeepAliveActive;

  const StreamTelemetry({
    this.state = StreamConnectionState.idle,
    this.connectedDevice,
    this.activeSessions = const [],
    this.activeEndpoint,
    this.activeProtocol = StreamingProtocol.webrtc,
    this.activeSettings = const StreamSettings(),
    this.audioOnly = false,
    this.currentFps = 0,
    this.bitrateMbps = 0,
    this.audioLevel = 0,
    this.rttMs = 0,
    this.droppedFrames = 0,
    this.isEncrypted = true,
    this.isKeepAliveActive = false,
  });
}

/// Multi-Device & Multi-Protocol Streaming Engine.
///
/// Uses the polymorphic [ProtocolTransport] hierarchy ([WebRtcProtocolTransport],
/// [Rtsp2ProtocolTransport], [SrtProtocolTransport]) to decouple session management
/// from protocol-specific signaling and media packetization.
class StreamingEngine {
  final CryptoPairingService cryptoService;
  void Function(Uint8List rgbFrame, int width, int height)? onVideoFrame;
  void Function(Uint8List pcmSamples, int sampleRate, int channels)?
      onAudioSamples;

  final Map<String, MobileStreamSession> _sessions = {};
  String? _activeSessionEndpoint;
  String? _lastConnectError;

  StreamConnectionState _state = StreamConnectionState.idle;
  StreamSettings _settings = const StreamSettings();
  Uint8List? _lastValidRgbFrame;
  Timer? _keepAliveTimer;
  int _reconnectAttempts = 0;

  final StreamController<StreamTelemetry> _telemetryController =
      StreamController<StreamTelemetry>.broadcast();

  StreamingEngine({
    required this.cryptoService,
    this.onVideoFrame,
    this.onAudioSamples,
  });

  Stream<StreamTelemetry> get telemetryStream => _telemetryController.stream;
  StreamConnectionState get state => _state;
  String? get lastConnectError => _lastConnectError;

  List<MobileStreamSession> get sessions => _sessions.values.toList();

  MobileStreamSession? get activeSession {
    if (_activeSessionEndpoint != null &&
        _sessions.containsKey(_activeSessionEndpoint)) {
      return _sessions[_activeSessionEndpoint];
    }
    return _sessions.values.firstOrNull;
  }

  DiscoveredDevice? get connectedDevice => activeSession?.device;
  StreamSettings get settings => activeSession?.settings ?? _settings;

  bool isDeviceConnected(String endpoint) => _sessions.containsKey(endpoint);

  void selectActiveSession(String endpoint) {
    if (_sessions.containsKey(endpoint)) {
      _activeSessionEndpoint = endpoint;
      _settings = _sessions[endpoint]!.settings;
      _emitTelemetry();
    }
  }

  void setSessionMicVolume({
    required String endpoint,
    required double volume,
  }) {
    final session = _sessions[endpoint];
    if (session == null) return;
    session.micVolume = volume.clamp(0.0, 2.0);
    session.audioMonitorVolume = session.micVolume;
    _emitTelemetry();
  }

  void setSessionAudioMonitor({
    required String endpoint,
    bool? enabled,
    double? volume,
    String? virtualCableDeviceId,
  }) {
    final session = _sessions[endpoint];
    if (session == null) return;
    if (volume != null) session.audioMonitorVolume = volume.clamp(0.0, 2.0);
    if (enabled != null) {
      session.setSpeakerMonitorMode(
        enabled,
        virtualCableDeviceId: virtualCableDeviceId,
      );
    } else {
      session.applyAudioMonitorSettings();
    }
    _emitTelemetry();
  }

  void setSessionAudioMuted({
    required String endpoint,
    required bool muted,
  }) {
    final session = _sessions[endpoint];
    if (session == null) return;
    session.virtualAudioEnabled = !muted;
    if (muted) {
      session.audioMonitorEnabled = false;
    }
    session.applyAudioMonitorSettings();
    _emitTelemetry();
  }

  void updateSettings(StreamSettings newSettings) {
    _settings = newSettings;
    if (activeSession != null) {
      activeSession!.updateSessionSettings(newSettings);
    }
    _emitTelemetry();
  }

  /// Connects to an Android Server, verifies the QR pairing code, synchronizes
  /// Mobile Server settings, and delegates protocol signaling and RTP framing to `session.transport`.
  Future<bool> connectToServer({
    required DiscoveredDevice device,
    StreamSettings? settings,
    String? localPeerId,
    String? localComputerName,
    String? pairingCode,
  }) async {
    _lastConnectError = null;
    final effectiveSettings = device.serverSettings ?? settings ?? _settings;

    // Enforce single active device connection at a time
    final existingSessions = _sessions.values.toList();
    _sessions.clear();
    _activeSessionEndpoint = null;
    for (final s in existingSessions) {
      await s.dispose();
    }

    // Determine effective pairing code from QR if explicitly provided or advertised
    final resolvedCode = pairingCode ??
        (device.acceptedQrTokens.isNotEmpty
            ? device.acceptedQrTokens.first
            : '');

    // Check pairing requirement when connecting in-memory / unit test mode
    if (effectiveSettings.requireMutualPairing &&
        device.discoverySource != 'USB' &&
        device.discoverySource != 'QR' &&
        !cryptoService.isPeerOrCodeAuthorized(
          device.deviceId,
          resolvedCode.isEmpty ? null : resolvedCode,
          publicKeyHex: device.publicKeyHex,
        )) {
      _lastConnectError = 'pairing_required';
      if (_sessions.isEmpty) {
        _setState(StreamConnectionState.error);
      } else {
        _emitTelemetry();
      }
      return false;
    }

    final session = MobileStreamSession(
      device: device,
      settings: effectiveSettings,
      state: StreamConnectionState.handshakingZeroTrust,
    );
    await session.ensureRendererInitialized();
    session.initializeMediaPipeline();
    _sessions[device.endpoint] = session;
    _activeSessionEndpoint = device.endpoint;
    _settings = effectiveSettings;
    _setState(StreamConnectionState.handshakingZeroTrust);

    try {
      final pubHex = await cryptoService.getPublicKeyHex();
      final client = HttpClient()
        ..connectionTimeout = const Duration(milliseconds: 2200);
      final uri = Uri.http('${device.hostIp}:${device.port}', '/api/connect');
      final req = await client.postUrl(uri);
      req.headers.contentType = ContentType.json;
      req.add(utf8.encode(json.encode({
        'peerId': localPeerId ?? 'pc-desktop',
        'computerName': localComputerName ?? Platform.localHostname,
        'publicKeyHex': pubHex,
        'pairingCode': resolvedCode,
        'signalingPort': DiscoveryService.defaultDesktopSignalingPort,
      })));
      final resp = await req.close().timeout(const Duration(seconds: 2));
      final raw = await utf8.decoder.bind(resp).join();
      client.close(force: true);

      if (resp.statusCode == HttpStatus.unauthorized) {
        _lastConnectError = 'pairing_required';
        final removed = _sessions.remove(device.endpoint);
        await removed?.dispose();
        _activeSessionEndpoint = _sessions.keys.firstOrNull;
        _setState(
          _sessions.isEmpty
              ? StreamConnectionState.error
              : StreamConnectionState.streamingLive,
        );
        return false;
      }

      String? wsSessionToken;
      if (resp.statusCode == HttpStatus.ok) {
        final map = json.decode(raw) as Map<String, dynamic>;
        wsSessionToken = map['sessionToken']?.toString();
        final remotePub = map['publicKeyHex']?.toString() ?? '';
        final remoteDeviceId = map['deviceId']?.toString() ?? device.deviceId;
        if (remotePub.isNotEmpty) {
          await cryptoService.pairAndTrustPeer(
            peerId: remoteDeviceId,
            computerName: device.displayName,
            remotePublicKeyHex: remotePub,
            pairingCode: resolvedCode,
          );
          if (remoteDeviceId != device.deviceId) {
            await cryptoService.pairAndTrustPeer(
              peerId: device.deviceId,
              computerName: device.displayName,
              remotePublicKeyHex: remotePub,
              pairingCode: resolvedCode,
            );
          }
        }
        if (map['settings'] is Map<String, dynamic>) {
          session.updateSessionSettings(
            StreamSettings.fromJson(
              map['settings'] as Map<String, dynamic>,
            ),
          );
          _settings = session.settings;
        }
      }

      // Open real-time WebSocket for protocol signaling, binary RTP media & live setting updates
      final wsQuery = (wsSessionToken != null && wsSessionToken.isNotEmpty)
          ? '?token=$wsSessionToken'
          : '';
      final ws = await WebSocket.connect(
        'ws://${device.hostIp}:${device.port}/ws$wsQuery',
      ).timeout(const Duration(seconds: 2));
      session.webSocket = ws;

      ws.listen(
        (data) async {
          if (data is List<int>) {
            session.transport.handleBinaryMediaPacket(
              session,
              data is Uint8List ? data : Uint8List.fromList(data),
              onTelemetryUpdated: () {
                if (_activeSessionEndpoint == session.device.endpoint) {
                  _emitTelemetry();
                }
              },
            );
            return;
          }
          if (data is! String) return;
          try {
            final msg = json.decode(data) as Map<String, dynamic>;
            final type = msg['type']?.toString();

            if (type == 'server_stopped' ||
                type == 'server_closed' ||
                type == 'disconnect') {
              await disconnectDevice(device.endpoint);
              return;
            }

            if (msg['settings'] is Map<String, dynamic>) {
              session.updateSessionSettings(
                StreamSettings.fromJson(
                  msg['settings'] as Map<String, dynamic>,
                ),
              );
              if (_activeSessionEndpoint == device.endpoint) {
                _settings = session.settings;
              }
              _emitTelemetry();
            }

            await session.transport.handleSignalingMessage(
              session,
              msg,
              onTelemetryUpdated: () {
                if (_activeSessionEndpoint == session.device.endpoint) {
                  _emitTelemetry();
                }
              },
            );
          } catch (_) {}
        },
        onDone: () async {
          if (_sessions.containsKey(device.endpoint)) {
            await disconnectDevice(device.endpoint);
          }
        },
        onError: (_) async {
          if (_sessions.containsKey(device.endpoint)) {
            await disconnectDevice(device.endpoint);
          }
        },
      );

      session.pingTimer = Timer.periodic(const Duration(seconds: 3), (_) {
        if (!_sessions.containsKey(device.endpoint)) return;
        try {
          ws.add('ping');
        } catch (_) {
          disconnectDevice(device.endpoint);
        }
      });
    } catch (e) {
      _lastConnectError = 'connection_failed: $e';
      final removed = _sessions.remove(device.endpoint);
      await removed?.dispose();
      _activeSessionEndpoint = _sessions.keys.firstOrNull;
      _setState(
        _sessions.isEmpty
            ? StreamConnectionState.error
            : StreamConnectionState.streamingLive,
      );
      return false;
    }

    session.state = StreamConnectionState.streamingLive;
    session.rttMs = device.pingMs;
    session.currentFps =
        session.settings.audioOnly ? 0.0 : session.settings.fps.toDouble();
    session.bitrateMbps = session.settings.audioOnly
        ? (session.settings.audioBitrateBps / 1000000.0)
        : ((session.settings.videoBitrateBps + session.settings.audioBitrateBps) /
            1000000.0);

    _reconnectAttempts = 0;
    _stopKeepAliveLoop();
    _setState(StreamConnectionState.streamingLive);
    return true;
  }

  /// Disconnects a specific mobile device while keeping any other connected phones active.
  Future<void> disconnectDevice(String endpoint) async {
    final removed = _sessions.remove(endpoint);
    await removed?.dispose();
    if (_activeSessionEndpoint == endpoint) {
      _activeSessionEndpoint = _sessions.keys.firstOrNull;
    }
    if (_sessions.isEmpty) {
      _stopKeepAliveLoop();
      _setState(StreamConnectionState.stopped);
    } else {
      _settings = activeSession!.settings;
      _emitTelemetry();
    }
  }

  /// Triggered automatically if socket/transport detects a transient WiFi drop.
  void handleTransientNetworkDrop({
    required DiscoveredDevice device,
    bool enableKeepAlive = true,
  }) {
    if (_state == StreamConnectionState.stopped) return;
    _setState(StreamConnectionState.reconnectingKeepAlive);

    if (enableKeepAlive && !_settings.audioOnly) {
      _startKeepAliveLoop();
    }

    _reconnectAttempts++;
    final backoffMs =
        (400 * (1 << _reconnectAttempts.clamp(0, 4))).clamp(400, 5000);
    Timer(Duration(milliseconds: backoffMs), () async {
      if (_state != StreamConnectionState.reconnectingKeepAlive) return;
      final ok = await connectToServer(device: device, settings: _settings);
      if (ok) {
        _stopKeepAliveLoop();
      } else {
        await disconnectDevice(device.endpoint);
      }
    });
  }

  void _startKeepAliveLoop() {
    _keepAliveTimer?.cancel();
    _keepAliveTimer = Timer.periodic(const Duration(milliseconds: 33), (_) {
      final frame = _lastValidRgbFrame ?? _generateStandbyFrame(640, 360);
      onVideoFrame?.call(frame, 640, 360);
    });
    _emitTelemetry(keepAlive: true);
  }

  void _stopKeepAliveLoop() {
    _keepAliveTimer?.cancel();
    _keepAliveTimer = null;
    _emitTelemetry(keepAlive: false);
  }

  void onDecodedVideoFrame(Uint8List rgbBytes, int width, int height) {
    _lastValidRgbFrame = rgbBytes;
    onVideoFrame?.call(rgbBytes, width, height);
  }

  Uint8List _generateStandbyFrame(int width, int height) {
    final bytes = Uint8List(width * height * 3);
    for (var i = 0; i < bytes.length; i += 3) {
      bytes[i] = 0x12;
      bytes[i + 1] = 0x14;
      bytes[i + 2] = 0x1C;
    }
    return bytes;
  }

  Future<void> _closeAllSessions() async {
    for (final s in _sessions.values.toList()) {
      await s.dispose();
    }
    _sessions.clear();
    _activeSessionEndpoint = null;
  }

  void stop() {
    _closeAllSessions();
    _stopKeepAliveLoop();
    _setState(StreamConnectionState.stopped);
  }

  void _setState(StreamConnectionState next) {
    _state = next;
    _emitTelemetry(
      keepAlive: next == StreamConnectionState.reconnectingKeepAlive,
    );
  }

  void _emitTelemetry({bool keepAlive = false}) {
    if (_telemetryController.isClosed) return;
    final current = activeSession;
    final isLive = _sessions.isNotEmpty &&
        (_state == StreamConnectionState.streamingLive ||
            current?.state == StreamConnectionState.streamingLive);
    final activeSettings = current?.settings ?? _settings;

    final effectiveBitrateMbps = isLive
        ? (current != null && current.bitrateMbps > 0
            ? current.bitrateMbps
            : (activeSettings.audioOnly
                ? (activeSettings.audioBitrateBps / 1000000.0)
                : ((activeSettings.videoBitrateBps +
                        activeSettings.audioBitrateBps) /
                    1000000.0)))
        : 0.0;

    _telemetryController.add(
      StreamTelemetry(
        state: _sessions.isEmpty ? _state : StreamConnectionState.streamingLive,
        connectedDevice: current?.device,
        activeSessions: _sessions.values.toList(),
        activeEndpoint: _activeSessionEndpoint,
        activeProtocol: activeSettings.protocol,
        activeSettings: activeSettings,
        audioOnly: activeSettings.audioOnly,
        currentFps: activeSettings.audioOnly
            ? 0.0
            : (isLive
                ? (current?.currentFps ?? activeSettings.fps.toDouble())
                : (keepAlive ? 30.0 : 0.0)),
        bitrateMbps: effectiveBitrateMbps,
        audioLevel: current?.audioLevel ?? 0.0,
        rttMs: isLive ? (current?.rttMs ?? 12) : 0,
        droppedFrames: 0,
        isEncrypted: activeSettings.encryptStreamE2E,
        isKeepAliveActive: keepAlive,
      ),
    );
  }

  void dispose() {
    _closeAllSessions();
    _stopKeepAliveLoop();
    _telemetryController.close();
  }
}

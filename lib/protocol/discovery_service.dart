import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'crypto_pairing_service.dart';
import 'file_transfer_service.dart';
import 'models.dart';
import 'rtp/rtp_packet.dart';
import 'rtp/rtp_payload_packetizer.dart';
import 'transports/rtsp2_protocol_transport.dart';
import 'transports/srt_protocol_transport.dart';

/// Triple-Layer Network Discovery, QR Pairing & Pure-Dart RTP Media Server for KoeStream:
/// 1. Live HTTP/WebSocket + RTP/WebRTC/RTSP2/SRT Media Server on Android (`0.0.0.0:8765`)
///    serving `/api/info`, `/api/connect`, and `/ws` (with RFC 8866 SDP signaling & binary RTP framing).
/// 2. UDP Broadcast Beacons (Port 8766) every 2 seconds.
/// 3. High-Speed Asynchronous Subnet Port Scanner (probes port 8765 across /24 subnet)
///    + Desktop QR Reverse-Pairing Listener (Port 8767).
class DiscoveryService {
  static const int defaultUdpBeaconPort = 8766;
  static const int defaultDesktopSignalingPort = 8767;
  static const String mdnsServiceType = '_koestream._tcp';
  static final Rtsp2ProtocolTransport _sharedRtspTransport =
      Rtsp2ProtocolTransport();

  static const MethodChannel _nativeChannel =
      MethodChannel('com.koestream.server/native');
  static const EventChannel _mediaEventChannel =
      EventChannel('com.koestream.server/media_stream');

  final Map<String, DiscoveredDevice> _devices = {};
  final StreamController<List<DiscoveredDevice>> _devicesController =
      StreamController<List<DiscoveredDevice>>.broadcast();
  final StreamController<int> _connectedClientsController =
      StreamController<int>.broadcast();
  final StreamController<IncomingPairingRequest> _pairingRequestController =
      StreamController<IncomingPairingRequest>.broadcast();
  final StreamController<String> _qrDetectedController =
      StreamController<String>.broadcast();

  RawDatagramSocket? _udpSocket;
  HttpServer? _mobileHttpServer;
  HttpServer? _desktopSignalingServer;
  final Set<WebSocket> _activeMobileWebSockets = {};
  StreamSubscription<dynamic>? _nativeMediaSub;

  int _videoRtpSeq = 1;
  int _audioRtpSeq = 1;
  int _srtPacketSeq = 1;
  int _srtMessageNo = 1;

  Timer? _beaconTimer;
  Timer? _subnetScanTimer;
  Timer? _deviceSweepTimer;

  String _mobileDeviceId = 'android-node';
  String _mobileDisplayName = 'KoeStream Mobile';
  String _mobilePublicKeyHex = '';
  StreamSettings _mobileSettings = const StreamSettings();
  final Set<String> _acceptedQrTokens = {};
  final Set<String> _trustedPeerIdsOnMobile = {};
  CryptoPairingService? _cryptoService;
  FileTransferService? fileTransferService;

  /// Callback invoked on Mobile when a Desktop PC connects or pairs.
  Future<void> Function({
    required String peerId,
    required String computerName,
    required String publicKeyHex,
    required String pairingCode,
    String hostIp,
    int signalingPort,
  })? onMobilePeerConnected;

  /// Callback invoked on Desktop when an Android phone scans the PC's QR code
  /// and sends a reverse pairing/connection request.
  Future<void> Function(
    DiscoveredDevice device,
    String otpToken,
  )? onDesktopQrPaired;

  Stream<List<DiscoveredDevice>> get devicesStream => _devicesController.stream;
  Stream<IncomingPairingRequest> get onPairingRequest =>
      _pairingRequestController.stream;
  Stream<int> get connectedClientsCountStream =>
      _connectedClientsController.stream;
  Stream<String> get qrDetectedStream => _qrDetectedController.stream;
  int get connectedClientsCount => _activeMobileWebSockets.length;

  List<DiscoveredDevice> get currentDevices => _devices.values.toList()
    ..sort((a, b) => a.pingMs.compareTo(b.pingMs));

  /// Enumerates all IPv4 LAN addresses of the current machine (filtering loopback/virtual).
  Future<List<String>> getLocalLanIps() async {
    final ips = <String>[];
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      for (final iface in interfaces) {
        final name = iface.name.toLowerCase();
        if (name.contains('docker') ||
            name.contains('vethernet') ||
            name.contains('wsl') ||
            name.contains('vmware') ||
            name.contains('virtualbox')) {
          continue;
        }
        for (final addr in iface.addresses) {
          if (!addr.isLoopback && !addr.address.startsWith('169.254.')) {
            ips.add(addr.address);
          }
        }
      }
    } catch (_) {}
    return ips.isEmpty ? ['127.0.0.1'] : ips;
  }

  /// Registers a QR pairing code scanned on the Android device.
  void registerAcceptedQrPairing(QrPairingPayload payload) {
    if (payload.otpToken.trim().isNotEmpty) {
      _acceptedQrTokens.add(payload.otpToken.trim());
      _cryptoService?.authorizeQrPairingCode(payload.otpToken.trim());
    }
    if (payload.pcPeerId.trim().isNotEmpty) {
      _trustedPeerIdsOnMobile.add(payload.pcPeerId.trim());
    }
  }

  /// Authorizes a 6-digit pairing PIN manually entered without scanning the QR code.
  void authorizePairingCode(String code) {
    final clean = code.trim().replaceAll('#', '');
    if (clean.isNotEmpty) {
      _acceptedQrTokens.add(clean);
      _cryptoService?.authorizeQrPairingCode(clean);
    }
  }

  void syncTrustedPeersOnMobile(
      Iterable<String> peerIds, Iterable<String> qrCodes) {
    _trustedPeerIdsOnMobile
      ..clear()
      ..addAll(peerIds);
    _acceptedQrTokens.addAll(qrCodes);
  }

  void _ensureMediaEventSubscription() {
    if (kIsWeb || !Platform.isAndroid || _nativeMediaSub != null) return;
    try {
      _nativeMediaSub =
          _mediaEventChannel.receiveBroadcastStream().listen((dynamic event) {
        if (event is! Map) return;
        final type = event['type']?.toString();
        if (type == 'qr_detected') {
          final raw = event['rawValue']?.toString() ?? '';
          if (raw.isNotEmpty && !_qrDetectedController.isClosed) {
            _qrDetectedController.add(raw);
          }
          return;
        }

        if (_activeMobileWebSockets.isEmpty) return;

        if (type == 'video_nalu' && !_mobileSettings.audioOnly) {
          final bytes = event['bytes'];
          if (bytes is! Uint8List || bytes.isEmpty) return;
          final isKey = event['isKeyframe'] == true;
          final tsUs = (event['timestampUs'] as num?)?.toInt() ??
              DateTime.now().microsecondsSinceEpoch;
          // Convert microseconds to 90 kHz RTP clock
          final rtpTs = ((tsUs * 9) ~/ 100) & 0xFFFFFFFF;
          // Use actual hardware encoder codec reported by Android (in case of fallback to H.264)
          final eventCodecStr = event['codec']?.toString();
          final effectiveCodec = eventCodecStr != null && eventCodecStr.isNotEmpty
              ? VideoCodec.fromId(eventCodecStr)
              : _mobileSettings.videoCodec;
          final packetizer =
              RtpPacketizerFactory.forVideoCodec(effectiveCodec);
          final rtpPackets = packetizer.packetizeFrame(
            frameBytes: bytes,
            rtpTimestamp: rtpTs,
            ssrc: 0x4B4F4556,
            startSequenceNumber: _videoRtpSeq,
            maxPayloadSize: 1200,
            isKeyframe: isKey,
          );
          _videoRtpSeq = (_videoRtpSeq + rtpPackets.length) & 0xFFFF;
          _broadcastRtpPackets(channel: 0, packets: rtpPackets, tsUs: tsUs);
        } else if (type == 'audio_pcm' &&
            (_mobileSettings.micEnabled || _mobileSettings.audioOnly)) {
          final bytes = event['bytes'];
          if (bytes is! Uint8List || bytes.isEmpty) return;
          final tsUs = (event['timestampUs'] as num?)?.toInt() ??
              DateTime.now().microsecondsSinceEpoch;
          // Convert microseconds to 48 kHz RTP clock
          final rtpTs = ((tsUs * 48) ~/ 1000) & 0xFFFFFFFF;
          final packetizer = RtpPacketizerFactory.forOpusAudio();
          final rtpPackets = packetizer.packetizeFrame(
            frameBytes: bytes,
            rtpTimestamp: rtpTs,
            ssrc: 0x4B4F4541,
            startSequenceNumber: _audioRtpSeq,
            maxPayloadSize: 1920,
          );
          _audioRtpSeq = (_audioRtpSeq + rtpPackets.length) & 0xFFFF;
          _broadcastRtpPackets(channel: 2, packets: rtpPackets, tsUs: tsUs);
        }
      }, onError: (_) {});
    } catch (_) {}
  }

  void _broadcastRtpPackets({
    required int channel,
    required List<RtpPacket> packets,
    required int tsUs,
  }) {
    if (_activeMobileWebSockets.isEmpty || packets.isEmpty) return;
    final isSrt = _mobileSettings.protocol == StreamingProtocol.srt;

    for (final pkt in packets) {
      Uint8List wireBytes;
      if (isSrt) {
        final srtPkt = SrtDataPacket(
          packetSequenceNumber: _srtPacketSeq,
          messageNumber: _srtMessageNo,
          timestampUs: tsUs & 0xFFFFFFFF,
          destinationSocketId: _mobileSettings.listenPort,
          payload: pkt.toBytes(),
        );
        _srtPacketSeq = (_srtPacketSeq + 1) & 0x7FFFFFFF;
        wireBytes = srtPkt.toBytes();
      } else {
        wireBytes = _sharedRtspTransport.packInterleavedRtpFrame(
          channel: channel,
          rtpPacket: pkt,
        );
      }

      for (final ws in _activeMobileWebSockets.toList()) {
        try {
          ws.add(wireBytes);
        } catch (_) {}
      }
    }
    _srtMessageNo = (_srtMessageNo + 1) & 0x03FFFFFF;
  }

  /// Initializes or updates the local camera/microphone hardware capture on Android
  /// using `NativeMediaEngine.kt` (`Camera2` + `MediaCodec` + `AudioRecord`).
  Future<void> _startOrUpdateMobileLocalMedia() async {
    if (kIsWeb || !Platform.isAndroid) return;
    if (Platform.environment.containsKey('FLUTTER_TEST')) return;
    try {
      _ensureMediaEventSubscription();

      final dims = _mobileSettings.resolution.split('x');
      var width = dims.length == 2 ? (int.tryParse(dims[0]) ?? 1920) : 1920;
      var height = dims.length == 2 ? (int.tryParse(dims[1]) ?? 1080) : 1080;

      if (_mobileSettings.orientation == 'landscape' && width < height) {
        final temp = width;
        width = height;
        height = temp;
      } else if (_mobileSettings.orientation == 'portrait' && width > height) {
        final temp = width;
        width = height;
        height = temp;
      }

      await _nativeChannel.invokeMethod('startNativeCapture', {
        'audioOnly': _mobileSettings.audioOnly,
        'micEnabled': _mobileSettings.micEnabled,
        'noiseSuppression': _mobileSettings.noiseSuppression,
        'videoCodec': _mobileSettings.videoCodec.id,
        'width': width,
        'height': height,
        'fps': _mobileSettings.fps,
        'videoBitrateBps': _mobileSettings.videoBitrateBps,
        'cameraLens': _mobileSettings.cameraLens,
        'torchEnabled': _mobileSettings.torchEnabled,
      });
    } catch (_) {}
  }

  Future<void> _stopMobileLocalMedia() async {
    if (kIsWeb || !Platform.isAndroid) return;
    if (Platform.environment.containsKey('FLUTTER_TEST')) return;
    try {
      await _nativeChannel.invokeMethod('stopNativeCapture');
    } catch (_) {}
  }

  /// Temporarily releases the streaming camera before opening the native QR scanner on Android.
  Future<void> pauseLocalMediaForQrScanner() async {
    await _stopMobileLocalMedia();
  }

  /// Re-acquires camera/microphone after the QR scanner closes on Android.
  Future<void> resumeLocalMediaAfterQrScanner() async {
    if (_mobileHttpServer != null) {
      await _startOrUpdateMobileLocalMedia();
      for (final ws in _activeMobileWebSockets.toList()) {
        await _negotiateWebRtcForClient(ws);
      }
    }
  }

  /// Starts the native Camera2 + ZXing QR code scanner on Android and returns the preview textureId.
  Future<int?> startNativeQrScanner() async {
    if (kIsWeb || !Platform.isAndroid) return null;
    _ensureMediaEventSubscription();
    try {
      final res = await _nativeChannel.invokeMethod<int>('startQrScanner');
      return res;
    } catch (_) {
      return null;
    }
  }

  Future<void> stopNativeQrScanner() async {
    if (kIsWeb || !Platform.isAndroid) return;
    try {
      await _nativeChannel.invokeMethod('stopQrScanner');
    } catch (_) {}
  }

  Future<bool> toggleNativeScannerTorch() async {
    if (kIsWeb || !Platform.isAndroid) return false;
    try {
      final res =
          await _nativeChannel.invokeMethod<bool>('toggleScannerTorch');
      return res ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<void> switchNativeScannerCamera() async {
    if (kIsWeb || !Platform.isAndroid) return;
    try {
      await _nativeChannel.invokeMethod('switchScannerCamera');
    } catch (_) {}
  }

  /// Starts the HTTP/WebSocket + RTP Media Server on [settings.listenPort] AND the UDP
  /// Broadcast beacon transmitter on the Android Server when "Start Server" is active.
  Future<void> startServerBeacon({
    required String deviceId,
    required String displayName,
    required StreamSettings settings,
    required String publicKeyHex,
    CryptoPairingService? cryptoService,
    int udpPort = defaultUdpBeaconPort,
  }) async {
    await stopServerBeacon();
    _cryptoService = cryptoService;
    _mobileDeviceId = deviceId;
    _mobileDisplayName = displayName;
    _mobileSettings = settings;
    _mobilePublicKeyHex = publicKeyHex;

    // 1. Acquire local camera & microphone on Android
    await _startOrUpdateMobileLocalMedia();

    // 2. Start real HTTP + WebSocket server on settings.listenPort (e.g. 8765)
    try {
      _mobileHttpServer = await HttpServer.bind(
        InternetAddress.anyIPv4,
        settings.listenPort,
        shared: true,
      );
      _mobileHttpServer!.listen(_handleMobileHttpRequest, onError: (_) {});
    } catch (_) {}

    // 3. Start UDP broadcast beacon on port 8766
    try {
      _udpSocket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        0,
      );
      _udpSocket!.broadcastEnabled = true;

      await _sendMobileBeaconPacket(udpPort: udpPort);
      _beaconTimer = Timer.periodic(const Duration(seconds: 2), (_) {
        _sendMobileBeaconPacket(udpPort: udpPort);
      });
    } catch (_) {}
  }

  Future<void> _sendMobileBeaconPacket({
    int udpPort = defaultUdpBeaconPort,
  }) async {
    try {
      final localIps = await getLocalLanIps();
      final payload = json.encode({
        'magic': 'KOESTREAM_V2_BEACON',
        'deviceId': _mobileDeviceId,
        'displayName': _mobileDisplayName,
        'hostIp': localIps.first,
        'port': _mobileSettings.listenPort,
        'protocol': _mobileSettings.protocol.id,
        'audioOnly': _mobileSettings.audioOnly,
        'e2eeEnabled': _mobileSettings.encryptStreamE2E,
        'requireMutualPairing': _mobileSettings.requireMutualPairing,
        'publicKeyHex': _mobilePublicKeyHex,
        'settings': _mobileSettings.toJson(),
      });
      final bytes = utf8.encode(payload);
      _udpSocket?.send(
        bytes,
        InternetAddress('255.255.255.255'),
        udpPort,
      );
    } catch (_) {}
  }

  /// Injects custom bitrate (b=AS, b=TIAS) and fmtp parameters into SDP.
  static String injectBitrateToSdp(
    String sdp,
    int bitrateBps,
    int fps, {
    VideoCodec? preferredCodec,
  }) =>
      WebRtcSdpUtils.injectBitrateToSdp(
        sdp,
        bitrateBps,
        fps,
        preferredCodec: preferredCodec,
      );

  /// Updates the active mobile server settings in real time, reconfigures
  /// camera/microphone tracks, and broadcasts changes to all connected Desktop clients.
  Future<void> updateServerSettings(StreamSettings newSettings) async {
    final structuralChanged = _mobileSettings.audioOnly != newSettings.audioOnly ||
        _mobileSettings.protocol != newSettings.protocol ||
        _mobileSettings.videoCodec != newSettings.videoCodec ||
        _mobileSettings.cameraLens != newSettings.cameraLens ||
        _mobileSettings.resolution != newSettings.resolution ||
        _mobileSettings.fps != newSettings.fps ||
        _mobileSettings.orientation != newSettings.orientation;

    final bitrateChanged =
        _mobileSettings.videoBitrateBps != newSettings.videoBitrateBps;

    _mobileSettings = newSettings;

    if (structuralChanged) {
      // 1. Inform all connected clients to reset their decoder and RTP frame queues
      final restartMsg = json.encode({
        'type': 'stream_restart',
        'settings': _mobileSettings.toJson(),
      });
      for (final ws in _activeMobileWebSockets.toList()) {
        try {
          ws.add(restartMsg);
        } catch (_) {}
      }

      if (_mobileHttpServer != null) {
        // 2. Stop current media capture cleanly to release Camera2 and MediaCodec surfaces
        await _stopMobileLocalMedia();
        await Future<void>.delayed(const Duration(milliseconds: 100));

        // 3. Reset RTP and SRT sequence counters
        _videoRtpSeq = 0;
        _audioRtpSeq = 0;
        _srtPacketSeq = 0;
        _srtMessageNo = 0;

        // 4. Start media capture with the new configuration
        await _startOrUpdateMobileLocalMedia();

        // 5. Re-negotiate or request keyframe
        for (final ws in _activeMobileWebSockets.toList()) {
          if (_mobileSettings.protocol == StreamingProtocol.webrtc) {
            await _negotiateWebRtcForClient(ws);
          }
        }
        if (!Platform.environment.containsKey('FLUTTER_TEST')) {
          try {
            await _nativeChannel.invokeMethod('requestKeyFrame');
          } catch (_) {}
        }
      }
    } else {
      // Non-structural change: update bitrate in real-time without restarting the stream
      if (bitrateChanged && !kIsWeb && Platform.isAndroid) {
        try {
          await _nativeChannel.invokeMethod('setDynamicBitrate', {
            'videoBitrateBps': newSettings.videoBitrateBps,
          });
        } catch (_) {}
      }

      final msg = json.encode({
        'type': 'settings_update',
        'settings': _mobileSettings.toJson(),
      });
      for (final ws in _activeMobileWebSockets.toList()) {
        try {
          ws.add(msg);
        } catch (_) {}
      }
    }
  }

  Future<void> _negotiateWebRtcForClient(WebSocket ws) async {
    if (kIsWeb || !Platform.isAndroid) return;
    try {
      final localIps = await getLocalLanIps();
      final rtsp = Rtsp2ProtocolTransport();
      final baseSdp = rtsp.buildSdpDescription(
        serverIp: localIps.first,
        settings: _mobileSettings,
        sessionName: 'KoeStream Native WebRTC/RTP Studio',
      );
      final enhancedSdp = injectBitrateToSdp(
        baseSdp,
        _mobileSettings.videoBitrateBps,
        _mobileSettings.fps,
        preferredCodec: _mobileSettings.videoCodec,
      );

      ws.add(json.encode({
        'type': 'webrtc_offer',
        'sdp': enhancedSdp,
        'sdpType': 'offer',
      }));

      if (!Platform.environment.containsKey('FLUTTER_TEST')) {
        try {
          await _nativeChannel.invokeMethod('requestKeyFrame');
        } catch (_) {}
      }
    } catch (_) {}
  }

  Future<void> _handleMobileHttpRequest(HttpRequest request) async {
    request.response.headers.set('Access-Control-Allow-Origin', '*');
    final path = request.uri.path;

    if (fileTransferService != null &&
        (path.startsWith('/api/transfer/') || path == '/api/clipboard')) {
      final handled = await fileTransferService!.handleHttpRequest(request);
      if (handled) return;
    }

    if (request.method == 'GET' && path == '/api/info') {
      final localIps = await getLocalLanIps();
      final body = json.encode({
        'magic': 'KOESTREAM_V2_SERVER',
        'deviceId': _mobileDeviceId,
        'displayName': _mobileDisplayName,
        'hostIp': localIps.first,
        'port': _mobileSettings.listenPort,
        'protocol': _mobileSettings.protocol.id,
        'audioOnly': _mobileSettings.audioOnly,
        'e2eeEnabled': _mobileSettings.encryptStreamE2E,
        'requireMutualPairing': _mobileSettings.requireMutualPairing,
        'publicKeyHex': _mobilePublicKeyHex,
        'settings': _mobileSettings.toJson(),
      });
      request.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.json
        ..write(body);
      await request.response.close();
      return;
    }

    if (request.method == 'POST' && path == '/api/pair-request') {
      try {
        final raw = await utf8.decoder.bind(request).join();
        final map = json.decode(raw) as Map<String, dynamic>;
        final peerId = map['peerId']?.toString() ?? 'pc-client';
        final computerName = map['computerName']?.toString() ?? 'Desktop PC';
        final pubHex = map['publicKeyHex']?.toString() ?? '';
        final signalingPort = (map['signalingPort'] as num?)?.toInt() ??
            defaultDesktopSignalingPort;
        final remoteAddr =
            request.connectionInfo?.remoteAddress.address ?? '';

        _pairingRequestController.add(IncomingPairingRequest(
          peerId: peerId,
          computerName: computerName,
          remoteAddress: remoteAddr,
          signalingPort: signalingPort,
          publicKeyHex: pubHex,
        ));

        request.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.json
          ..write(json.encode({'status': 'pending_user_pairing'}));
        await request.response.close();
      } catch (e) {
        request.response
          ..statusCode = HttpStatus.badRequest
          ..write(json.encode({'error': e.toString()}));
        await request.response.close();
      }
      return;
    }

    if (request.method == 'POST' && path == '/api/connect') {
      try {
        final raw = await utf8.decoder.bind(request).join();
        final map = json.decode(raw) as Map<String, dynamic>;
        final peerId = map['peerId']?.toString() ?? 'pc-client';
        final computerName = map['computerName']?.toString() ?? 'Desktop PC';
        final pubHex = map['publicKeyHex']?.toString() ?? '';
        final pairingCode = map['pairingCode']?.toString().trim() ?? '';

        final isLoopback =
            request.connectionInfo?.remoteAddress.isLoopback == true;
        if (_mobileSettings.requireMutualPairing && !isLoopback) {
          final isAlreadyTrusted = _trustedPeerIdsOnMobile.contains(peerId) ||
              (_cryptoService != null &&
                  pubHex.isNotEmpty &&
                  _cryptoService!.isPeerTrusted(peerId, publicKeyHex: pubHex));
          final hasValidQrCode =
              pairingCode.isNotEmpty && _acceptedQrTokens.contains(pairingCode);
          if (!isAlreadyTrusted && !hasValidQrCode) {
            final remoteAddr =
                request.connectionInfo?.remoteAddress.address ?? '';
            final signalingPort = (map['signalingPort'] as num?)?.toInt() ??
                defaultDesktopSignalingPort;
            _pairingRequestController.add(IncomingPairingRequest(
              peerId: peerId,
              computerName: computerName,
              remoteAddress: remoteAddr,
              signalingPort: signalingPort,
              publicKeyHex: pubHex,
            ));
            request.response
              ..statusCode = HttpStatus.unauthorized
              ..headers.contentType = ContentType.json
              ..write(json.encode({
                'error': 'pairing_required',
                'message': 'Scan the PC QR code from the Android app to pair.',
              }));
            await request.response.close();
            return;
          }
        }

        _trustedPeerIdsOnMobile.add(peerId);
        if (pairingCode.isNotEmpty) {
          _acceptedQrTokens.add(pairingCode);
        }

        if (pubHex.isNotEmpty && onMobilePeerConnected != null) {
          final remoteAddr =
              request.connectionInfo?.remoteAddress.address ?? '';
          final signalingPort = (map['signalingPort'] as num?)?.toInt() ??
              defaultDesktopSignalingPort;
          await onMobilePeerConnected!(
            peerId: peerId,
            computerName: computerName,
            publicKeyHex: pubHex,
            pairingCode: pairingCode,
            hostIp: remoteAddr,
            signalingPort: signalingPort,
          );
        }

        final sessionToken = _cryptoService?.generateSessionToken() ?? '';
        final resp = json.encode({
          'status': 'ok',
          'deviceId': _mobileDeviceId,
          'displayName': _mobileDisplayName,
          'publicKeyHex': _mobilePublicKeyHex,
          'sessionToken': sessionToken,
          'settings': _mobileSettings.toJson(),
        });
        request.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.json
          ..write(resp);
        await request.response.close();
      } catch (e) {
        request.response
          ..statusCode = HttpStatus.badRequest
          ..write(json.encode({'error': e.toString()}));
        await request.response.close();
      }
      return;
    }

    if (path == '/ws' && WebSocketTransformer.isUpgradeRequest(request)) {
      final isLoopback =
          request.connectionInfo?.remoteAddress.isLoopback == true;
      final token = request.uri.queryParameters['token'] ?? '';
      if (_mobileSettings.requireMutualPairing &&
          !isLoopback &&
          _cryptoService != null &&
          !_cryptoService!.isSessionTokenValid(token)) {
        request.response
          ..statusCode = HttpStatus.unauthorized
          ..write('Unauthorized WebSocket connection');
        await request.response.close();
        return;
      }
      try {
        final ws = await WebSocketTransformer.upgrade(request);
        _activeMobileWebSockets.add(ws);
        _emitClientsCount();

        // Send initial settings & live state immediately
        ws.add(json.encode({
          'type': 'welcome',
          'deviceId': _mobileDeviceId,
          'displayName': _mobileDisplayName,
          'settings': _mobileSettings.toJson(),
        }));

        // Start pure-Dart SDP/RTP negotiation over this WebSocket
        await _negotiateWebRtcForClient(ws);

        ws.listen(
          (data) async {
            if (data is! String) return;
            if (data == 'ping') {
              ws.add(json.encode({
                'type': 'pong',
                'settings': _mobileSettings.toJson(),
              }));
              return;
            }
            try {
              final msg = json.decode(data) as Map<String, dynamic>;
              final type = msg['type']?.toString();
              if (type == 'webrtc_answer') {
                if (!kIsWeb &&
                    Platform.isAndroid &&
                    !Platform.environment.containsKey('FLUTTER_TEST')) {
                  try {
                    await _nativeChannel.invokeMethod('requestKeyFrame');
                  } catch (_) {}
                }
              } else if (type == 'request_webrtc_offer') {
                await _negotiateWebRtcForClient(ws);
              } else if (type == 'rtsp2_request' && msg['raw'] is String) {
                final rtsp = Rtsp2ProtocolTransport();
                final req = Rtsp2Request.parse(msg['raw'] as String);
                final localIps = await getLocalLanIps();
                final resp = rtsp.processRtsp2Request(
                  req,
                  serverIp: localIps.first,
                  settings: _mobileSettings,
                );
                ws.add(json.encode({
                  'type': 'rtsp2_response',
                  'raw': resp.serialize(),
                }));
                if (req.method == 'PLAY' &&
                    !kIsWeb &&
                    Platform.isAndroid &&
                    !Platform.environment.containsKey('FLUTTER_TEST')) {
                  try {
                    await _nativeChannel.invokeMethod('requestKeyFrame');
                  } catch (_) {}
                }
              }
            } catch (_) {}
          },
          onDone: () async {
            _activeMobileWebSockets.remove(ws);
            _emitClientsCount();
          },
          onError: (_) async {
            _activeMobileWebSockets.remove(ws);
            _emitClientsCount();
          },
        );
      } catch (_) {}
      return;
    }

    request.response
      ..statusCode = HttpStatus.ok
      ..write('KoeStream Mobile Server Active');
    await request.response.close();
  }

  void _emitClientsCount() {
    if (!_connectedClientsController.isClosed) {
      _connectedClientsController.add(_activeMobileWebSockets.length);
    }
  }

  Future<void> stopServerBeacon() async {
    _beaconTimer?.cancel();
    _beaconTimer = null;
    _udpSocket?.close();
    _udpSocket = null;

    final stopMsg = json.encode({
      'type': 'server_stopped',
      'reason': 'user_stopped_server',
    });
    for (final ws in _activeMobileWebSockets.toList()) {
      try {
        ws.add(stopMsg);
      } catch (_) {}
    }
    await Future.delayed(const Duration(milliseconds: 50));

    for (final ws in _activeMobileWebSockets.toList()) {
      try {
        await ws.close(WebSocketStatus.normalClosure, 'server_stopped');
      } catch (_) {}
    }
    _activeMobileWebSockets.clear();
    await _stopMobileLocalMedia();
    _emitClientsCount();
    try {
      await _mobileHttpServer?.close(force: true);
    } catch (_) {}
    _mobileHttpServer = null;
  }

  /// Sends a reverse pairing & connection notification from the Android phone
  /// to the PC after scanning the PC's QR code, and also broadcasts a UDP beacon
  /// with the accepted QR pairing code so the PC detects it even through a firewall.
  Future<bool> sendQrReversePairing({
    required QrPairingPayload qrPayload,
    required String mobileDeviceId,
    required String mobileDisplayName,
    required String mobileHostIp,
    required String mobilePublicKeyHex,
    required StreamSettings mobileSettings,
  }) async {
    registerAcceptedQrPairing(qrPayload);
    await _sendMobileBeaconPacket();

    final client = HttpClient()
      ..connectionTimeout = const Duration(milliseconds: 1800);
    var anySuccess = false;
    final bodyBytes = utf8.encode(json.encode({
      'deviceId': mobileDeviceId,
      'displayName': mobileDisplayName,
      'hostIp': mobileHostIp,
      'port': mobileSettings.listenPort,
      'protocol': mobileSettings.protocol.id,
      'audioOnly': mobileSettings.audioOnly,
      'e2eeEnabled': mobileSettings.encryptStreamE2E,
      'requireMutualPairing': mobileSettings.requireMutualPairing,
      'publicKeyHex': mobilePublicKeyHex,
      'otpToken': qrPayload.otpToken,
      'acceptedQrTokens': _acceptedQrTokens.toList(),
      'settings': mobileSettings.toJson(),
    }));

    try {
      final futures = qrPayload.localIps.map((pcIp) async {
        try {
          final uri = Uri.http(
            '$pcIp:${qrPayload.signalingPort}',
            '/api/qr-pair',
          );
          final req = await client.postUrl(uri);
          req.headers.contentType = ContentType.json;
          req.add(bodyBytes);
          final resp = await req.close().timeout(const Duration(seconds: 2));
          if (resp.statusCode == HttpStatus.ok) {
            anySuccess = true;
          }
        } catch (_) {}
      });
      await Future.wait(futures);
    } finally {
      client.close(force: true);
    }
    return anySuccess;
  }

  /// Sends an incoming pairing notification to a mobile device so that the mobile
  /// screen automatically pops up the PIN entry / QR scan prompt.
  Future<bool> sendPairingRequestToDevice(
    DiscoveredDevice dev, {
    required String localPeerId,
    required String localComputerName,
    required String localPublicKeyHex,
    int signalingPort = defaultDesktopSignalingPort,
  }) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(milliseconds: 3000);
    try {
      final uri = Uri.http('${dev.hostIp}:${dev.port}', '/api/pair-request');
      final req = await client.postUrl(uri);
      req.headers.contentType = ContentType.json;
      req.add(utf8.encode(json.encode({
        'peerId': localPeerId,
        'computerName': localComputerName,
        'publicKeyHex': localPublicKeyHex,
        'signalingPort': signalingPort,
      })));
      final resp = await req.close().timeout(const Duration(seconds: 3));
      return resp.statusCode == HttpStatus.ok;
    } catch (_) {
      return false;
    } finally {
      client.close(force: true);
    }
  }

  /// Sends reverse authorization of a manually entered 6-digit PIN from the mobile app
  /// to the Desktop PC signaling server on port 8767.
  Future<bool> sendReversePinAuthorization({
    required String remoteIp,
    int signalingPort = defaultDesktopSignalingPort,
    required String pinCode,
    required String mobileDeviceId,
    required String mobileDisplayName,
    required String mobileHostIp,
    required String mobilePublicKeyHex,
    required StreamSettings mobileSettings,
  }) async {
    final cleanPin = pinCode.trim();
    authorizePairingCode(cleanPin);
    await _sendMobileBeaconPacket();

    final client = HttpClient()
      ..connectionTimeout = const Duration(milliseconds: 1800);
    var anySuccess = false;
    final bodyBytes = utf8.encode(json.encode({
      'deviceId': mobileDeviceId,
      'displayName': mobileDisplayName,
      'hostIp': mobileHostIp,
      'port': mobileSettings.listenPort,
      'protocol': mobileSettings.protocol.id,
      'audioOnly': mobileSettings.audioOnly,
      'e2eeEnabled': mobileSettings.encryptStreamE2E,
      'requireMutualPairing': mobileSettings.requireMutualPairing,
      'publicKeyHex': mobilePublicKeyHex,
      'otpToken': cleanPin,
      'acceptedQrTokens': _acceptedQrTokens.toList(),
      'settings': mobileSettings.toJson(),
    }));

    try {
      final uri = Uri.http(
        '$remoteIp:$signalingPort',
        '/api/qr-pair',
      );
      final req = await client.postUrl(uri);
      req.headers.contentType = ContentType.json;
      req.add(bodyBytes);
      final resp = await req.close().timeout(const Duration(seconds: 2));
      if (resp.statusCode == HttpStatus.ok) {
        anySuccess = true;
      }
    } catch (_) {
    } finally {
      client.close(force: true);
    }
    return anySuccess;
  }

  /// Starts listening for UDP Beacons, QR reverse-pairing requests, and subnet scans on Desktop.
  Future<void> startDesktopDiscovery({
    int targetServerPort = 8765,
    int desktopSignalingPort = defaultDesktopSignalingPort,
    Set<String> trustedPeerIds = const {},
    Set<String> activeQrTokens = const {},
  }) async {
    // 1. Start Desktop QR Reverse-Pairing HTTP Listener
    try {
      _desktopSignalingServer ??= await HttpServer.bind(
        InternetAddress.anyIPv4,
        desktopSignalingPort,
        shared: true,
      );
      _desktopSignalingServer!.listen((HttpRequest req) async {
        req.response.headers.set('Access-Control-Allow-Origin', '*');
        final path = req.uri.path;
        if (fileTransferService != null &&
            (path.startsWith('/api/transfer/') || path == '/api/clipboard')) {
          final handled = await fileTransferService!.handleHttpRequest(req);
          if (handled) return;
        }
        if (req.method == 'POST' && path == '/api/qr-pair') {
          try {
            final raw = await utf8.decoder.bind(req).join();
            final map = json.decode(raw) as Map<String, dynamic>;
            final senderIp =
                req.connectionInfo?.remoteAddress.address ??
                map['hostIp']?.toString() ??
                '127.0.0.1';
            final hostIp = (map['hostIp']?.toString().isNotEmpty == true &&
                    map['hostIp'] != '127.0.0.1')
                ? map['hostIp'].toString()
                : senderIp;
            final settingsMap = map['settings'] is Map<String, dynamic>
                ? map['settings'] as Map<String, dynamic>
                : null;
            final parsedSettings = settingsMap != null
                ? StreamSettings.fromJson(settingsMap)
                : null;
            final otp = map['otpToken']?.toString() ?? '';
            final tokens = (map['acceptedQrTokens'] as List<dynamic>?)
                    ?.map((e) => e.toString())
                    .toList() ??
                (otp.isNotEmpty ? [otp] : const <String>[]);
            final dev = DiscoveredDevice(
              deviceId: map['deviceId']?.toString() ?? 'android-$hostIp',
              displayName:
                  map['displayName']?.toString() ?? 'KoeStream Mobile ($hostIp)',
              hostIp: hostIp,
              port: (map['port'] as num?)?.toInt() ?? targetServerPort,
              protocol: StreamingProtocol.fromId(
                map['protocol']?.toString() ?? 'webrtc',
              ),
              audioOnly: map['audioOnly'] as bool? ??
                  parsedSettings?.audioOnly ??
                  false,
              e2eeEnabled: map['e2eeEnabled'] as bool? ??
                  parsedSettings?.encryptStreamE2E ??
                  true,
              requireMutualPairing: map['requireMutualPairing'] as bool? ??
                  parsedSettings?.requireMutualPairing ??
                  true,
              isPairedTrusted: true,
              pingMs: 2,
              discoverySource: 'QR',
              publicKeyHex: map['publicKeyHex']?.toString() ?? '',
              acceptedQrTokens: tokens,
              serverSettings: parsedSettings,
            );
            _upsertDevice(dev);
            if (onDesktopQrPaired != null) {
              await onDesktopQrPaired!(dev, otp);
            }
            req.response
              ..statusCode = HttpStatus.ok
              ..headers.contentType = ContentType.json
              ..write(json.encode({'status': 'paired'}));
            await req.response.close();
            return;
          } catch (_) {}
        }
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
      }, onError: (_) {});
    } catch (_) {}

    // 2. Start UDP Beacon Listener
    try {
      if (_udpSocket == null) {
        _udpSocket = await RawDatagramSocket.bind(
          InternetAddress.anyIPv4,
          defaultUdpBeaconPort,
          reuseAddress: true,
        );
        _udpSocket!.listen((RawSocketEvent event) {
          if (event == RawSocketEvent.read) {
            final dg = _udpSocket!.receive();
            if (dg == null) return;
            _handleIncomingBeacon(
              dg.data,
              dg.address.address,
              trustedPeerIds: trustedPeerIds,
            );
          }
        });
      }
    } catch (_) {}

    // 3. Periodic sweep of stale WiFi devices (e.g. server stopped on mobile)
    _deviceSweepTimer?.cancel();
    _deviceSweepTimer = Timer.periodic(const Duration(seconds: 2), (_) {
      final now = DateTime.now();
      final toRemove = <String>[];
      for (final entry in _devices.entries) {
        if (entry.value.discoverySource != 'USB') {
          final last = entry.value.lastSeen ?? now;
          if (now.difference(last).inSeconds >= 4) {
            toRemove.add(entry.key);
          }
        }
      }
      if (toRemove.isNotEmpty) {
        for (final ep in toRemove) {
          _devices.remove(ep);
        }
        if (!_devicesController.isClosed) {
          _devicesController.add(currentDevices);
        }
      }
    });

    // 4. Scan Subnet on targetServerPort
    await scanSubnetByPort(
      port: targetServerPort,
      trustedPeerIds: trustedPeerIds,
    );
  }

  void _handleIncomingBeacon(
    List<int> data,
    String senderIp, {
    required Set<String> trustedPeerIds,
  }) {
    try {
      final map = json.decode(utf8.decode(data)) as Map<String, dynamic>;
      if (map['magic'] != 'KOESTREAM_V2_BEACON') return;
      final id = map['deviceId']?.toString() ?? senderIp;
      final settingsMap = map['settings'] is Map<String, dynamic>
          ? map['settings'] as Map<String, dynamic>
          : null;
      final parsedSettings =
          settingsMap != null ? StreamSettings.fromJson(settingsMap) : null;
      final tokens = (map['acceptedQrTokens'] as List<dynamic>?)
              ?.map((e) => e.toString())
              .toList() ??
          const <String>[];
      final dev = DiscoveredDevice(
        deviceId: id,
        displayName:
            map['displayName']?.toString() ?? 'Android Server ($senderIp)',
        hostIp: senderIp,
        port: (map['port'] as num?)?.toInt() ?? 8765,
        protocol:
            StreamingProtocol.fromId(map['protocol']?.toString() ?? 'webrtc'),
        audioOnly:
            map['audioOnly'] as bool? ?? parsedSettings?.audioOnly ?? false,
        e2eeEnabled: map['e2eeEnabled'] as bool? ??
            parsedSettings?.encryptStreamE2E ??
            true,
        requireMutualPairing: map['requireMutualPairing'] as bool? ??
            parsedSettings?.requireMutualPairing ??
            true,
        isPairedTrusted: trustedPeerIds.contains(id),
        pingMs: 4,
        discoverySource: 'UDP',
        publicKeyHex: map['publicKeyHex']?.toString() ?? '',
        acceptedQrTokens: tokens,
        serverSettings: parsedSettings,
      );
      _upsertDevice(dev);
    } catch (_) {}
  }

  /// Scans a /24 subnet on [port] in parallel batches, measuring connection latency
  /// and updating the live device list.
  Future<List<DiscoveredDevice>> scanSubnetByPort({
    required int port,
    String? subnetPrefixOverride,
    Duration timeout = const Duration(milliseconds: 260),
    Set<String> trustedPeerIds = const {},
  }) async {
    final prefixes = <String>{};
    if (subnetPrefixOverride != null && subnetPrefixOverride.isNotEmpty) {
      prefixes.add(subnetPrefixOverride);
    } else {
      final localIps = await getLocalLanIps();
      for (final ip in localIps) {
        final parts = ip.split('.');
        if (parts.length == 4 && ip != '127.0.0.1') {
          prefixes.add('${parts[0]}.${parts[1]}.${parts[2]}');
        }
      }
    }

    const batchSize = 48;
    for (final prefix in prefixes) {
      for (var start = 1; start <= 254; start += batchSize) {
        final end = (start + batchSize - 1).clamp(1, 254);
        final futures = <Future<void>>[];
        for (var host = start; host <= end; host++) {
          final candidateIp = '$prefix.$host';
          futures.add(_probeHostPort(
            candidateIp,
            port,
            timeout: timeout,
            trustedPeerIds: trustedPeerIds,
          ));
        }
        await Future.wait(futures);
      }
    }
    return currentDevices;
  }

  /// Probes a single IP:Port and fetches server info + latency.
  Future<DiscoveredDevice?> probeSingleEndpoint(
    String hostIp,
    int port, {
    Duration timeout = const Duration(milliseconds: 900),
    Set<String> trustedPeerIds = const {},
  }) async {
    return _probeHostPort(
      hostIp,
      port,
      timeout: timeout,
      trustedPeerIds: trustedPeerIds,
    );
  }

  Future<DiscoveredDevice?> _probeHostPort(
    String ip,
    int port, {
    required Duration timeout,
    required Set<String> trustedPeerIds,
  }) async {
    final sw = Stopwatch()..start();
    Socket? sock;
    try {
      sock = await Socket.connect(ip, port, timeout: timeout);
      sw.stop();
      final rtt = sw.elapsedMilliseconds.clamp(1, 9999);
      sock.destroy();
      sock = null;

      try {
        final client = HttpClient()..connectionTimeout = timeout;
        final req = await client
            .getUrl(Uri.http('$ip:$port', '/api/info'))
            .timeout(timeout);
        final resp = await req.close().timeout(timeout);
        if (resp.statusCode == HttpStatus.ok) {
          final body = await utf8.decoder.bind(resp).join();
          final map = json.decode(body) as Map<String, dynamic>;
          client.close(force: true);
          if (map['magic'] == 'KOESTREAM_V2_SERVER') {
            final id = map['deviceId']?.toString() ?? 'node-$ip-$port';
            final settingsMap = map['settings'] is Map<String, dynamic>
                ? map['settings'] as Map<String, dynamic>
                : null;
            final parsedSettings = settingsMap != null
                ? StreamSettings.fromJson(settingsMap)
                : null;
            final tokens = (map['acceptedQrTokens'] as List<dynamic>?)
                    ?.map((e) => e.toString())
                    .toList() ??
                const <String>[];
            final dev = DiscoveredDevice(
              deviceId: id,
              displayName:
                  map['displayName']?.toString() ?? 'KoeStream Android ($ip)',
              hostIp: ip,
              port: port,
              protocol: StreamingProtocol.fromId(
                map['protocol']?.toString() ?? 'webrtc',
              ),
              audioOnly: map['audioOnly'] as bool? ??
                  parsedSettings?.audioOnly ??
                  false,
              e2eeEnabled: map['e2eeEnabled'] as bool? ??
                  parsedSettings?.encryptStreamE2E ??
                  true,
              requireMutualPairing: map['requireMutualPairing'] as bool? ??
                  parsedSettings?.requireMutualPairing ??
                  true,
              isPairedTrusted: trustedPeerIds.contains(id),
              pingMs: rtt,
              discoverySource: 'PortScan',
              publicKeyHex: map['publicKeyHex']?.toString() ?? '',
              acceptedQrTokens: tokens,
              serverSettings: parsedSettings,
            );
            _upsertDevice(dev);
            return dev;
          }
        }
        client.close(force: true);
      } catch (_) {}

      final id = 'node-$ip-$port';
      final dev = DiscoveredDevice(
        deviceId: id,
        displayName: 'KoeStream Android ($ip)',
        hostIp: ip,
        port: port,
        protocol: StreamingProtocol.webrtc,
        e2eeEnabled: true,
        isPairedTrusted: trustedPeerIds.contains(id),
        pingMs: rtt,
        discoverySource: 'PortScan',
        publicKeyHex: '',
      );
      _upsertDevice(dev);
      return dev;
    } catch (_) {
      return null;
    } finally {
      sock?.destroy();
    }
  }

  void registerUsbTunnelDevice({
    required int forwardedPort,
    required String serial,
    String? model,
  }) {
    final dev = DiscoveredDevice(
      deviceId: 'usb-$serial',
      displayName: model != null ? '$model (USB)' : 'USB Tunnel ($serial)',
      hostIp: '127.0.0.1',
      port: forwardedPort,
      protocol: StreamingProtocol.webrtc,
      e2eeEnabled: false,
      requireMutualPairing: false,
      isPairedTrusted: true,
      pingMs: 0,
      discoverySource: 'USB',
      publicKeyHex: '',
    );
    _upsertDevice(dev);
  }

  void _upsertDevice(DiscoveredDevice device) {
    _devices[device.endpoint] = device.copyWith(lastSeen: DateTime.now());
    if (!_devicesController.isClosed) {
      _devicesController.add(currentDevices);
    }
  }

  void removeDevice(String endpoint) {
    if (_devices.remove(endpoint) != null) {
      if (!_devicesController.isClosed) {
        _devicesController.add(currentDevices);
      }
    }
  }

  void dispose() {
    stopServerBeacon();
    _nativeMediaSub?.cancel();
    _nativeMediaSub = null;
    try {
      _desktopSignalingServer?.close(force: true);
    } catch (_) {}
    _subnetScanTimer?.cancel();
    _deviceSweepTimer?.cancel();
    _devicesController.close();
    _connectedClientsController.close();
    _pairingRequestController.close();
    _qrDetectedController.close();
  }
}

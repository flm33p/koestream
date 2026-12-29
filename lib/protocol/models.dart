import 'dart:convert';
import 'transports/protocol_transport_factory.dart';

/// Supported real-time transport protocols in KoeStream.
///
/// Focused on modern, secure, low-latency LAN and broadcast protocols:
/// - [webrtc]: Adaptive UDP (`DTLS-SRTP`) for general WiFi and video calls.
/// - [rtsp]: Native **RTSP 2.0** (`RFC 7826` + `RFC 8866` + `RFC 3550`) for local network streaming.
/// - [srt]: Broadcast **SRT** (`draft-sharabayko-srt`, AES-256) for direct OBS Studio ingest.
enum StreamingProtocol {
  webrtc(
    id: 'webrtc',
    displayName: 'WebRTC',
    typicalLatencyMs: '35-70 ms',
    encryptionScheme: 'DTLS-SRTP (AES-GCM)',
    supportsDirectObsUrl: false,
  ),
  rtsp(
    id: 'rtsp',
    displayName: 'RTSP 2.0 (RFC 7826 LAN)',
    typicalLatencyMs: '25-65 ms',
    encryptionScheme: 'RTSP 2.0 Session + Token',
    supportsDirectObsUrl: true,
  ),
  srt(
    id: 'srt',
    displayName: 'SRT Broadcast (UDP)',
    typicalLatencyMs: '50-120 ms',
    encryptionScheme: 'SRT AES-256 Passphrase',
    supportsDirectObsUrl: true,
  );

  final String id;
  final String displayName;
  final String typicalLatencyMs;
  final String encryptionScheme;
  final bool supportsDirectObsUrl;

  const StreamingProtocol({
    required this.id,
    required this.displayName,
    required this.typicalLatencyMs,
    required this.encryptionScheme,
    required this.supportsDirectObsUrl,
  });

  static StreamingProtocol fromId(String id) {
    return StreamingProtocol.values.firstWhere(
      (p) => p.id == id,
      orElse: () => StreamingProtocol.webrtc,
    );
  }
}

/// Supported hardware video codecs packetized over RTP (`RFC 6184`, `RFC 7798`, `AV1-RTP`).
enum VideoCodec {
  h264(
    id: 'h264',
    displayName: 'H.264 (AVC)',
    sdpMimeName: 'H264',
    rfcSpecification: 'RFC 6184',
    bitrateEfficiencyFactor: 1.0,
  ),
  h265(
    id: 'h265',
    displayName: 'H.265 (HEVC)',
    sdpMimeName: 'H265',
    rfcSpecification: 'RFC 7798',
    bitrateEfficiencyFactor: 0.70,
  ),
  av1(
    id: 'av1',
    displayName: 'AV1',
    sdpMimeName: 'AV1',
    rfcSpecification: 'IETF AVTCORE AV1-RTP',
    bitrateEfficiencyFactor: 0.60,
  );

  final String id;
  final String displayName;
  final String sdpMimeName;
  final String rfcSpecification;
  final double bitrateEfficiencyFactor;

  const VideoCodec({
    required this.id,
    required this.displayName,
    required this.sdpMimeName,
    required this.rfcSpecification,
    required this.bitrateEfficiencyFactor,
  });

  static VideoCodec fromId(String id) {
    final normalized = id.toLowerCase().trim();
    if (normalized == 'hevc') return VideoCodec.h265;
    return VideoCodec.values.firstWhere(
      (c) => c.id == normalized,
      orElse: () => VideoCodec.h264,
    );
  }
}

/// One-click scenario presets configured on the Mobile Server.
enum ScenarioPreset {
  videoCall,
  obsBroadcast,
  batterySaver,
  audioOnly,
  custom,
}

/// Complete media, network, and security configuration for the KoeStream Server.
class StreamSettings {
  final StreamingProtocol protocol;
  final VideoCodec videoCodec;
  final String resolution; // '3840x2160', '1920x1080', '1280x720', '960x540'
  final int fps; // 60, 30, 15
  final int videoBitrateBps;
  final int audioBitrateBps;
  final String cameraLens; // 'back_main', 'back_ultrawide', 'front'
  final String audioCodec; // 'opus', 'aac', 'pcm'
  final String orientation; // 'landscape', 'portrait', 'auto'
  final bool audioOnly;
  final bool micEnabled;
  final bool noiseSuppression;
  final bool torchEnabled;
  final bool mirrorHorizontal;
  final bool encryptStreamE2E;
  final bool requireMutualPairing;
  final int listenPort;

  const StreamSettings({
    this.protocol = StreamingProtocol.webrtc,
    this.videoCodec = VideoCodec.h264,
    this.resolution = '1920x1080',
    this.fps = 30,
    this.videoBitrateBps = 5000000,
    this.audioBitrateBps = 128000,
    this.cameraLens = 'back_main',
    this.audioCodec = 'opus',
    this.orientation = 'landscape',
    this.audioOnly = false,
    this.micEnabled = true,
    this.noiseSuppression = true,
    this.torchEnabled = false,
    this.mirrorHorizontal = false,
    this.encryptStreamE2E = true,
    this.requireMutualPairing = true,
    this.listenPort = 8765,
  });

  /// Calculates the optimal high-fidelity bitrate in bps by delegating polymorphically
  /// to the [ProtocolTransport] associated with [protocol] and [videoCodec].
  static int defaultBitrateFor(
    String resolution,
    int fps, {
    StreamingProtocol protocol = StreamingProtocol.webrtc,
    VideoCodec videoCodec = VideoCodec.h264,
  }) {
    final dims = resolution.split('x');
    final w = dims.length == 2 ? (int.tryParse(dims[0]) ?? 1920) : 1920;
    final h = dims.length == 2 ? (int.tryParse(dims[1]) ?? 1080) : 1080;
    final transport = ProtocolTransportFactory.create(protocol);
    return transport.calculateRecommendedBitrate(
      width: w,
      height: h,
      fps: fps,
      videoCodec: videoCodec,
    );
  }

  /// Factory for 1-click scenario presets on Mobile.
  factory StreamSettings.fromPreset(
    ScenarioPreset preset, {
    int port = 8765,
    bool? encryptStreamE2E,
    bool? requireMutualPairing,
  }) {
    final e2ee = encryptStreamE2E ?? true;
    final mutual = requireMutualPairing ?? true;
    switch (preset) {
      case ScenarioPreset.videoCall:
        return StreamSettings(
          protocol: StreamingProtocol.webrtc,
          videoCodec: VideoCodec.h264,
          resolution: '1280x720',
          fps: 30,
          videoBitrateBps: 4000000,
          audioBitrateBps: 128000,
          audioCodec: 'opus',
          audioOnly: false,
          micEnabled: true,
          noiseSuppression: true,
          encryptStreamE2E: e2ee,
          requireMutualPairing: mutual,
          listenPort: port,
        );
      case ScenarioPreset.obsBroadcast:
        return StreamSettings(
          protocol: StreamingProtocol.srt,
          videoCodec: VideoCodec.h264,
          resolution: '1920x1080',
          fps: 30,
          videoBitrateBps: 6000000,
          audioBitrateBps: 192000,
          audioCodec: 'opus',
          audioOnly: false,
          micEnabled: true,
          noiseSuppression: false,
          encryptStreamE2E: e2ee,
          requireMutualPairing: mutual,
          listenPort: port,
        );
      case ScenarioPreset.batterySaver:
        return StreamSettings(
          protocol: StreamingProtocol.rtsp,
          videoCodec: VideoCodec.h264,
          resolution: '960x540',
          fps: 30,
          videoBitrateBps: 2000000,
          audioBitrateBps: 96000,
          audioCodec: 'opus',
          audioOnly: false,
          micEnabled: true,
          noiseSuppression: true,
          encryptStreamE2E: e2ee,
          requireMutualPairing: mutual,
          listenPort: port,
        );
      case ScenarioPreset.audioOnly:
        return StreamSettings(
          protocol: StreamingProtocol.webrtc,
          videoCodec: VideoCodec.h264,
          resolution: '960x540',
          fps: 15,
          videoBitrateBps: 0,
          audioBitrateBps: 192000,
          audioCodec: 'opus',
          audioOnly: true,
          micEnabled: true,
          noiseSuppression: true,
          encryptStreamE2E: e2ee,
          requireMutualPairing: mutual,
          listenPort: port,
        );
      case ScenarioPreset.custom:
        return StreamSettings(
          listenPort: port,
          encryptStreamE2E: e2ee,
          requireMutualPairing: mutual,
        );
    }
  }

  StreamSettings copyWith({
    StreamingProtocol? protocol,
    VideoCodec? videoCodec,
    String? resolution,
    int? fps,
    int? videoBitrateBps,
    int? audioBitrateBps,
    String? cameraLens,
    String? audioCodec,
    String? orientation,
    bool? audioOnly,
    bool? micEnabled,
    bool? noiseSuppression,
    bool? torchEnabled,
    bool? mirrorHorizontal,
    bool? encryptStreamE2E,
    bool? requireMutualPairing,
    int? listenPort,
  }) {
    final nextAudioOnly = audioOnly ?? this.audioOnly;
    return StreamSettings(
      protocol: protocol ?? this.protocol,
      videoCodec: videoCodec ?? this.videoCodec,
      resolution: resolution ?? this.resolution,
      fps: fps ?? this.fps,
      videoBitrateBps: videoBitrateBps ?? this.videoBitrateBps,
      audioBitrateBps: audioBitrateBps ?? this.audioBitrateBps,
      cameraLens: cameraLens ?? this.cameraLens,
      audioCodec: audioCodec ?? this.audioCodec,
      orientation: orientation ?? this.orientation,
      audioOnly: nextAudioOnly,
      micEnabled: nextAudioOnly ? true : (micEnabled ?? this.micEnabled),
      noiseSuppression: noiseSuppression ?? this.noiseSuppression,
      torchEnabled: nextAudioOnly ? false : (torchEnabled ?? this.torchEnabled),
      mirrorHorizontal: mirrorHorizontal ?? this.mirrorHorizontal,
      encryptStreamE2E: encryptStreamE2E ?? this.encryptStreamE2E,
      requireMutualPairing: requireMutualPairing ?? this.requireMutualPairing,
      listenPort: listenPort ?? this.listenPort,
    );
  }

  /// Generates the external connection URL for OBS/VLC/Desktop by delegating
  /// polymorphically to the active [ProtocolTransport].
  String buildExternalStreamUrl(String ip, {String? sessionToken}) {
    final transport = ProtocolTransportFactory.create(protocol);
    return transport.buildStreamUrl(
      ip,
      port: listenPort,
      settings: this,
      sessionToken: sessionToken,
    );
  }

  Map<String, dynamic> toJson() => {
        'protocol': protocol.id,
        'videoCodec': videoCodec.id,
        'resolution': resolution,
        'fps': fps,
        'videoBitrateBps': videoBitrateBps,
        'audioBitrateBps': audioBitrateBps,
        'cameraLens': cameraLens,
        'audioCodec': audioCodec,
        'orientation': orientation,
        'audioOnly': audioOnly,
        'micEnabled': micEnabled,
        'noiseSuppression': noiseSuppression,
        'torchEnabled': torchEnabled,
        'mirrorHorizontal': mirrorHorizontal,
        'encryptStreamE2E': encryptStreamE2E,
        'requireMutualPairing': requireMutualPairing,
        'listenPort': listenPort,
      };

  factory StreamSettings.fromJson(Map<String, dynamic> json) {
    return StreamSettings(
      protocol:
          StreamingProtocol.fromId(json['protocol']?.toString() ?? 'webrtc'),
      videoCodec: VideoCodec.fromId(json['videoCodec']?.toString() ?? 'h264'),
      resolution: json['resolution']?.toString() ?? '1920x1080',
      fps: (json['fps'] as num?)?.toInt() ?? 30,
      videoBitrateBps: (json['videoBitrateBps'] as num?)?.toInt() ?? 8000000,
      audioBitrateBps: (json['audioBitrateBps'] as num?)?.toInt() ?? 128000,
      cameraLens: json['cameraLens']?.toString() ?? 'back_main',
      audioCodec: json['audioCodec']?.toString() ?? 'opus',
      orientation: json['orientation']?.toString() ?? 'landscape',
      audioOnly: json['audioOnly'] as bool? ?? false,
      micEnabled: json['micEnabled'] as bool? ?? true,
      noiseSuppression: json['noiseSuppression'] as bool? ?? true,
      torchEnabled: json['torchEnabled'] as bool? ?? false,
      mirrorHorizontal: json['mirrorHorizontal'] as bool? ?? false,
      encryptStreamE2E: json['encryptStreamE2E'] as bool? ?? true,
      requireMutualPairing: json['requireMutualPairing'] as bool? ?? true,
      listenPort: (json['listenPort'] as num?)?.toInt() ?? 8765,
    );
  }
}

/// Represents an Android device discovered on the local network or via USB tunnel.
class DiscoveredDevice {
  final String deviceId;
  final String displayName;
  final String hostIp;
  final int port;
  final StreamingProtocol protocol;
  final bool audioOnly;
  final bool e2eeEnabled;
  final bool requireMutualPairing;
  final bool isPairedTrusted;
  final int pingMs;
  final String discoverySource; // 'mDNS', 'UDP', 'PortScan', 'USB', 'QR'
  final String publicKeyHex;
  final List<String> acceptedQrTokens;
  final StreamSettings? serverSettings;
  final DateTime? lastSeen;

  const DiscoveredDevice({
    required this.deviceId,
    required this.displayName,
    required this.hostIp,
    required this.port,
    required this.protocol,
    this.audioOnly = false,
    required this.e2eeEnabled,
    this.requireMutualPairing = true,
    required this.isPairedTrusted,
    required this.pingMs,
    required this.discoverySource,
    required this.publicKeyHex,
    this.acceptedQrTokens = const [],
    this.serverSettings,
    this.lastSeen,
  });

  DiscoveredDevice copyWith({
    String? deviceId,
    String? displayName,
    String? hostIp,
    int? port,
    StreamingProtocol? protocol,
    bool? audioOnly,
    bool? e2eeEnabled,
    bool? requireMutualPairing,
    bool? isPairedTrusted,
    int? pingMs,
    String? discoverySource,
    String? publicKeyHex,
    List<String>? acceptedQrTokens,
    StreamSettings? serverSettings,
    DateTime? lastSeen,
  }) {
    return DiscoveredDevice(
      deviceId: deviceId ?? this.deviceId,
      displayName: displayName ?? this.displayName,
      hostIp: hostIp ?? this.hostIp,
      port: port ?? this.port,
      protocol: protocol ?? this.protocol,
      audioOnly: audioOnly ?? this.audioOnly,
      e2eeEnabled: e2eeEnabled ?? this.e2eeEnabled,
      requireMutualPairing: requireMutualPairing ?? this.requireMutualPairing,
      isPairedTrusted: isPairedTrusted ?? this.isPairedTrusted,
      pingMs: pingMs ?? this.pingMs,
      discoverySource: discoverySource ?? this.discoverySource,
      publicKeyHex: publicKeyHex ?? this.publicKeyHex,
      acceptedQrTokens: acceptedQrTokens ?? this.acceptedQrTokens,
      serverSettings: serverSettings ?? this.serverSettings,
      lastSeen: lastSeen ?? this.lastSeen,
    );
  }

  String get endpoint => '$hostIp:$port';

  Map<String, dynamic> toJson() => {
        'deviceId': deviceId,
        'displayName': displayName,
        'hostIp': hostIp,
        'port': port,
        'protocol': protocol.id,
        'audioOnly': audioOnly,
        'e2eeEnabled': e2eeEnabled,
        'requireMutualPairing': requireMutualPairing,
        'isPairedTrusted': isPairedTrusted,
        'pingMs': pingMs,
        'discoverySource': discoverySource,
        'publicKeyHex': publicKeyHex,
        'acceptedQrTokens': acceptedQrTokens,
        if (serverSettings != null) 'settings': serverSettings!.toJson(),
      };

  factory DiscoveredDevice.fromJson(Map<String, dynamic> json) {
    final settingsMap = json['settings'] is Map<String, dynamic>
        ? json['settings'] as Map<String, dynamic>
        : null;
    final parsedSettings =
        settingsMap != null ? StreamSettings.fromJson(settingsMap) : null;
    return DiscoveredDevice(
      deviceId: json['deviceId']?.toString() ?? 'unknown',
      displayName: json['displayName']?.toString() ?? 'Android Device',
      hostIp: json['hostIp']?.toString() ?? '127.0.0.1',
      port: (json['port'] as num?)?.toInt() ?? 8765,
      protocol:
          StreamingProtocol.fromId(json['protocol']?.toString() ?? 'webrtc'),
      audioOnly:
          json['audioOnly'] as bool? ?? parsedSettings?.audioOnly ?? false,
      e2eeEnabled: json['e2eeEnabled'] as bool? ??
          parsedSettings?.encryptStreamE2E ??
          true,
      requireMutualPairing: json['requireMutualPairing'] as bool? ??
          parsedSettings?.requireMutualPairing ??
          true,
      isPairedTrusted: json['isPairedTrusted'] as bool? ?? false,
      pingMs: (json['pingMs'] as num?)?.toInt() ?? 1,
      discoverySource: json['discoverySource']?.toString() ?? 'PortScan',
      publicKeyHex: json['publicKeyHex']?.toString() ?? '',
      acceptedQrTokens: (json['acceptedQrTokens'] as List<dynamic>?)
              ?.map((e) => e.toString())
              .toList() ??
          const [],
      serverSettings: parsedSettings,
    );
  }
}

/// Represents a paired and trusted Desktop PC stored on the Android Server.
class TrustedPeer {
  final String peerId;
  final String computerName;
  final String publicKeyHex;
  final String fingerprint;
  final String pairedAtIso;
  final String pairingCode;
  final String hostIp;
  final int signalingPort;

  const TrustedPeer({
    required this.peerId,
    required this.computerName,
    required this.publicKeyHex,
    required this.fingerprint,
    required this.pairedAtIso,
    this.pairingCode = '',
    this.hostIp = '',
    this.signalingPort = 8767,
  });

  String get remotePublicKeyHex => publicKeyHex;

  TrustedPeer copyWith({
    String? peerId,
    String? computerName,
    String? publicKeyHex,
    String? fingerprint,
    String? pairedAtIso,
    String? pairingCode,
    String? hostIp,
    int? signalingPort,
  }) {
    return TrustedPeer(
      peerId: peerId ?? this.peerId,
      computerName: computerName ?? this.computerName,
      publicKeyHex: publicKeyHex ?? this.publicKeyHex,
      fingerprint: fingerprint ?? this.fingerprint,
      pairedAtIso: pairedAtIso ?? this.pairedAtIso,
      pairingCode: pairingCode ?? this.pairingCode,
      hostIp: hostIp ?? this.hostIp,
      signalingPort: signalingPort ?? this.signalingPort,
    );
  }

  Map<String, dynamic> toJson() => {
        'peerId': peerId,
        'computerName': computerName,
        'publicKeyHex': publicKeyHex,
        'fingerprint': fingerprint,
        'pairedAtIso': pairedAtIso,
        'pairingCode': pairingCode,
        'hostIp': hostIp,
        'signalingPort': signalingPort,
      };

  factory TrustedPeer.fromJson(Map<String, dynamic> json) => TrustedPeer(
        peerId: json['peerId']?.toString() ?? '',
        computerName: json['computerName']?.toString() ?? 'Desktop PC',
        publicKeyHex: json['publicKeyHex']?.toString() ?? '',
        fingerprint: json['fingerprint']?.toString() ?? '',
        pairedAtIso: json['pairedAtIso']?.toString() ?? '',
        pairingCode: json['pairingCode']?.toString() ?? '',
        hostIp: json['hostIp']?.toString() ?? '',
        signalingPort: (json['signalingPort'] as num?)?.toInt() ?? 8767,
      );
}

/// QR Code payload generated on the PC and scanned by the Android camera
/// for Zero-Touch Mutual Pairing + Reverse Connection.
class QrPairingPayload {
  final String pcPeerId;
  final String pcName;
  final List<String> localIps;
  final int signalingPort;
  final String publicKeyHex;
  final String otpToken;

  const QrPairingPayload({
    required this.pcPeerId,
    required this.pcName,
    required this.localIps,
    required this.signalingPort,
    required this.publicKeyHex,
    required this.otpToken,
  });

  /// Encodes the payload into a compact `koestream://pair?data=<base64url>` URI.
  String toQrUri() {
    final jsonStr = json.encode({
      'id': pcPeerId,
      'name': pcName,
      'ips': localIps,
      'port': signalingPort,
      'pub': publicKeyHex,
      'otp': otpToken,
    });
    final b64 = base64UrlEncode(utf8.encode(jsonStr));
    return 'koestream://pair?data=$b64';
  }

  /// Parses and validates a scanned `koestream://pair?data=...` URI.
  static QrPairingPayload? tryParse(String rawQr) {
    try {
      final uri = Uri.parse(rawQr.trim());
      if (uri.scheme != 'koestream' || uri.host != 'pair') return null;
      final b64 = uri.queryParameters['data'];
      if (b64 == null || b64.isEmpty) return null;
      final decoded = utf8.decode(base64Url.decode(b64));
      final Map<String, dynamic> map = json.decode(decoded);
      return QrPairingPayload(
        pcPeerId: map['id']?.toString() ?? '',
        pcName: map['name']?.toString() ?? 'PC',
        localIps: (map['ips'] as List<dynamic>?)
                ?.map((e) => e.toString())
                .toList() ??
            const [],
        signalingPort: (map['port'] as num?)?.toInt() ?? 8767,
        publicKeyHex: map['pub']?.toString() ?? '',
        otpToken: map['otp']?.toString() ?? '',
      );
    } catch (_) {
      return null;
    }
  }
}

/// Represents an incoming connection / pairing request from an untrusted PC
/// that automatically triggers the mobile pairing dialog.
class IncomingPairingRequest {
  final String peerId;
  final String computerName;
  final String remoteAddress;
  final int signalingPort;
  final String publicKeyHex;
  final DateTime timestamp;

  IncomingPairingRequest({
    required this.peerId,
    required this.computerName,
    required this.remoteAddress,
    this.signalingPort = 8767,
    required this.publicKeyHex,
    DateTime? timestamp,
  }) : timestamp = timestamp ?? DateTime.now();

  Map<String, dynamic> toJson() => {
        'peerId': peerId,
        'computerName': computerName,
        'remoteAddress': remoteAddress,
        'signalingPort': signalingPort,
        'publicKeyHex': publicKeyHex,
        'timestamp': timestamp.toIso8601String(),
      };
}

/// WebRTC SDP bitrate, framerate & video codec preference optimization utilities.
class WebRtcSdpUtils {
  /// Injects custom bitrate (`b=AS`, `b=TIAS`), framerate, and optional codec preference
  /// (`H264`, `H265`, `AV1`) into SDP while strictly preserving **RFC 8866 Section 5**
  /// line ordering (`m=` -> `c=` -> `b=` -> `a=`) and avoiding duplicate `a=fmtp` attributes.
  static String injectBitrateToSdp(
    String sdp,
    int bitrateBps,
    int fps, {
    VideoCodec? preferredCodec,
  }) {
    if (bitrateBps <= 0) return sdp;
    final bitrateKbps = (bitrateBps / 1000).round();
    final minBitrateKbps = (bitrateKbps / 4).round().clamp(1000, 100000);
    final startBitrateKbps = (bitrateKbps / 2).round().clamp(2000, 100000);

    final lines = sdp.split(RegExp(r'\r?\n'));

    // Discover payload types for preferredCodec if specified.
    final preferredPts = <String>[];
    if (preferredCodec != null) {
      final targetMime = preferredCodec == VideoCodec.av1
          ? 'AV1'
          : (preferredCodec == VideoCodec.h265 ? 'H265' : 'H264');
      for (final line in lines) {
        if (line.startsWith('a=rtpmap:')) {
          final upper = line.toUpperCase();
          if (upper.contains(' $targetMime/')) {
            final pt = line.substring('a=rtpmap:'.length).split(' ').first.trim();
            if (pt.isNotEmpty) preferredPts.add(pt);
          }
        }
      }
    }

    final result = <String>[];
    var inVideoSection = false;
    var bandwidthInjectedInVideo = false;

    for (var i = 0; i < lines.length; i++) {
      var line = lines[i];

      if (line.startsWith('m=video')) {
        inVideoSection = true;
        bandwidthInjectedInVideo = false;
        // Prioritize preferredCodec on m=video payload types per RFC 8866
        if (preferredPts.isNotEmpty) {
          final parts = line.split(' ');
          if (parts.length > 3) {
            final header = parts.sublist(0, 3);
            final pts = parts.sublist(3);
            final prioritized = <String>[
              ...pts.where((pt) => preferredPts.contains(pt)),
              ...pts.where((pt) => !preferredPts.contains(pt)),
            ];
            line = [...header, ...prioritized].join(' ');
          }
        }
        result.add(line);
        continue;
      } else if (line.startsWith('m=')) {
        inVideoSection = false;
      }

      // Only inject x-google-*-bitrate into codec fmtp lines, NEVER into RTX 'apt=' lines!
      if (inVideoSection &&
          line.startsWith('a=fmtp:') &&
          !line.contains('apt=')) {
        line = '$line;x-google-min-bitrate=$minBitrateKbps;x-google-max-bitrate=$bitrateKbps;x-google-start-bitrate=$startBitrateKbps';
      }

      result.add(line);

      // In RFC 8866 Section 5, 'b=' lines MUST appear immediately after 'c='
      if (inVideoSection && !bandwidthInjectedInVideo && line.startsWith('c=IN')) {
        result.add('b=AS:$bitrateKbps');
        result.add('b=TIAS:$bitrateBps');
        bandwidthInjectedInVideo = true;
      }
    }

    return result.join('\r\n');
  }
}

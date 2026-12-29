import 'dart:convert';
import 'dart:typed_data';
import '../models.dart';
import '../rtp/rtp_packet.dart';
import '../streaming_engine.dart';
import 'base_protocol_transport.dart';

/// RTSP 2.0 Server/Client Session States as specified in **IETF RFC 7826 Appendix B**.
enum Rtsp2SessionState {
  init,
  ready,
  playing,
}

/// Parsed RTSP 2.0 Request message per **IETF RFC 7826 Section 6**.
class Rtsp2Request {
  final String method;
  final String uri;
  final String version;
  final Map<String, String> headers;
  final String body;

  const Rtsp2Request({
    required this.method,
    required this.uri,
    this.version = 'RTSP/2.0',
    required this.headers,
    this.body = '',
  });

  int get cseq => int.tryParse(headers['CSeq'] ?? headers['cseq'] ?? '0') ?? 0;
  String? get sessionId => headers['Session'] ?? headers['session'];
  String? get transport => headers['Transport'] ?? headers['transport'];

  /// Serializes this [Rtsp2Request] into a wire-compliant `RTSP/2.0` string with CRLF line endings.
  String serialize() {
    final sb = StringBuffer();
    sb.write('$method $uri $version\r\n');
    headers.forEach((key, value) {
      sb.write('$key: $value\r\n');
    });
    if (body.isNotEmpty && !headers.containsKey('Content-Length')) {
      sb.write('Content-Length: ${utf8.encode(body).length}\r\n');
    }
    sb.write('\r\n');
    if (body.isNotEmpty) {
      sb.write(body);
    }
    return sb.toString();
  }

  /// Parses a raw RTSP 2.0 request string per **RFC 7826 Section 6.1**.
  factory Rtsp2Request.parse(String raw) {
    final normalized = raw.replaceAll('\r\n', '\n');
    final splitIndex = normalized.indexOf('\n\n');
    final headerPart =
        splitIndex >= 0 ? normalized.substring(0, splitIndex) : normalized;
    final bodyPart =
        splitIndex >= 0 ? normalized.substring(splitIndex + 2) : '';

    final lines = headerPart.split('\n');
    if (lines.isEmpty || lines.first.trim().isEmpty) {
      throw const FormatException('Empty RTSP 2.0 request');
    }

    final reqLine = lines.first.trim().split(RegExp(r'\s+'));
    if (reqLine.length < 3) {
      throw FormatException('Malformed RTSP request line: ${lines.first}');
    }

    final headers = <String, String>{};
    for (var i = 1; i < lines.length; i++) {
      final line = lines[i];
      final colon = line.indexOf(':');
      if (colon > 0) {
        final k = line.substring(0, colon).trim();
        final v = line.substring(colon + 1).trim();
        headers[k] = v;
      }
    }

    return Rtsp2Request(
      method: reqLine[0].toUpperCase(),
      uri: reqLine[1],
      version: reqLine[2],
      headers: headers,
      body: bodyPart,
    );
  }
}

/// Parsed RTSP 2.0 Response message per **IETF RFC 7826 Section 7**.
class Rtsp2Response {
  final String version;
  final int statusCode;
  final String reasonPhrase;
  final Map<String, String> headers;
  final String body;

  const Rtsp2Response({
    this.version = 'RTSP/2.0',
    required this.statusCode,
    required this.reasonPhrase,
    required this.headers,
    this.body = '',
  });

  int get cseq => int.tryParse(headers['CSeq'] ?? headers['cseq'] ?? '0') ?? 0;
  String? get sessionId =>
      (headers['Session'] ?? headers['session'])?.split(';').first.trim();

  /// Serializes this [Rtsp2Response] into a wire-compliant `RTSP/2.0` message.
  String serialize() {
    final sb = StringBuffer();
    sb.write('$version $statusCode $reasonPhrase\r\n');
    headers.forEach((key, value) {
      sb.write('$key: $value\r\n');
    });
    if (body.isNotEmpty && !headers.containsKey('Content-Length')) {
      sb.write('Content-Length: ${utf8.encode(body).length}\r\n');
    }
    sb.write('\r\n');
    if (body.isNotEmpty) {
      sb.write(body);
    }
    return sb.toString();
  }

  /// Parses a raw RTSP 2.0 response string per **RFC 7826 Section 7.1**.
  factory Rtsp2Response.parse(String raw) {
    final normalized = raw.replaceAll('\r\n', '\n');
    final splitIndex = normalized.indexOf('\n\n');
    final headerPart =
        splitIndex >= 0 ? normalized.substring(0, splitIndex) : normalized;
    final bodyPart =
        splitIndex >= 0 ? normalized.substring(splitIndex + 2) : '';

    final lines = headerPart.split('\n');
    if (lines.isEmpty || lines.first.trim().isEmpty) {
      throw const FormatException('Empty RTSP 2.0 response');
    }

    final statusParts = lines.first.trim().split(RegExp(r'\s+'));
    if (statusParts.length < 3) {
      throw FormatException('Malformed RTSP status line: ${lines.first}');
    }

    final version = statusParts[0];
    final code = int.tryParse(statusParts[1]) ?? 500;
    final reason = statusParts.sublist(2).join(' ');

    final headers = <String, String>{};
    for (var i = 1; i < lines.length; i++) {
      final line = lines[i];
      final colon = line.indexOf(':');
      if (colon > 0) {
        final k = line.substring(0, colon).trim();
        final v = line.substring(colon + 1).trim();
        headers[k] = v;
      }
    }

    return Rtsp2Response(
      version: version,
      statusCode: code,
      reasonPhrase: reason,
      headers: headers,
      body: bodyPart,
    );
  }
}

/// Pure Dart implementation of **RTSP 2.0 (IETF RFC 7826)** and **SDP (IETF RFC 8866)**.
///
/// Designed for ultra-low-latency local network (LAN) streaming without third-party
/// RTSP libraries:
/// - Implements the RFC 7826 state machine (`Init` -> `Ready` -> `Playing`).
/// - Generates RFC 8866 SDP descriptions dynamically using polymorphic
///   [RtpPayloadPacketizer] instances (`H.264`, `H.265/HEVC`, `AV1`, and `Opus`).
/// - Frames RTP/RTCP packets over TCP using RFC 7826 Section 14 Interleaved Binary Data
///   (`0x24 '$'` + 1-byte channel ID + 2-byte length + RTP payload).
class Rtsp2ProtocolTransport extends ProtocolTransport {
  static const int interleavedMagicDollar = 0x24; // '$'

  Rtsp2SessionState _sessionState = Rtsp2SessionState.init;
  String _activeSessionId = 'koestream-rtsp2-session';

  Rtsp2ProtocolTransport();

  Rtsp2SessionState get sessionState => _sessionState;
  String get activeSessionId => _activeSessionId;

  @override
  StreamingProtocol get protocol => StreamingProtocol.rtsp;

  @override
  String get protocolVersion => 'RTSP/2.0';

  @override
  String get rfcSpecification => 'RFC 7826 (RTSP 2.0) + RFC 8866 (SDP) + RFC 3550 (RTP)';

  @override
  String buildStreamUrl(
    String hostIp, {
    required int port,
    required StreamSettings settings,
    String? sessionToken,
  }) {
    final tokenSuffix =
        (sessionToken != null && sessionToken.isNotEmpty) ? '?token=$sessionToken' : '';
    if (settings.audioOnly) {
      return 'rtsp://$hostIp:$port/audio/${settings.audioCodec}$tokenSuffix';
    }
    return 'rtsp://$hostIp:$port/live/${settings.videoCodec.id}$tokenSuffix';
  }

  /// Generates a complete **RFC 8866 Session Description Protocol (SDP)** payload
  /// advertising the configured [VideoCodec] (`H.264`, `H.265`, or `AV1`) and `Opus` audio.
  String buildSdpDescription({
    required String serverIp,
    required StreamSettings settings,
    String sessionName = 'KoeStream RTSP 2.0 LAN Studio',
  }) {
    final lines = <String>[
      'v=0',
      'o=koestream 3890214500 3890214501 IN IP4 $serverIp',
      's=$sessionName',
      'c=IN IP4 $serverIp',
      't=0 0',
      'a=control:*',
    ];

    if (!settings.audioOnly) {
      final videoPacketizer = resolveVideoPacketizer(settings.videoCodec);
      final pt = videoPacketizer.defaultPayloadType;
      final kbps = (settings.videoBitrateBps / 1000).round();
      lines.add('m=video 0 RTP/AVP $pt');
      lines.add('b=AS:$kbps');
      lines.addAll(
        videoPacketizer.buildSdpAttributes(
          payloadType: pt,
          bitrateBps: settings.videoBitrateBps,
          fps: settings.fps,
        ),
      );
      lines.add('a=control:trackID=0');
    }

    if (settings.micEnabled || settings.audioOnly) {
      final audioPacketizer = resolveAudioPacketizer();
      final pt = audioPacketizer.defaultPayloadType;
      lines.add('m=audio 0 RTP/AVP $pt');
      lines.addAll(
        audioPacketizer.buildSdpAttributes(
          payloadType: pt,
          bitrateBps: settings.audioBitrateBps,
        ),
      );
      lines.add('a=control:trackID=1');
    }

    return '${lines.join('\r\n')}\r\n';
  }

  /// Processes an incoming `RTSP/2.0` [Rtsp2Request] according to the **RFC 7826**
  /// server state machine (`OPTIONS`, `DESCRIBE`, `SETUP`, `PLAY`, `PAUSE`, `TEARDOWN`).
  Rtsp2Response processRtsp2Request(
    Rtsp2Request request, {
    required String serverIp,
    required StreamSettings settings,
  }) {
    final cseq = request.cseq.toString();
    final baseHeaders = <String, String>{
      'CSeq': cseq,
      'Server': 'KoeStream/2.0 (RTSP/2.0; RFC7826)',
    };
    if (request.headers.containsKey('Pipelines')) {
      baseHeaders['Pipelines'] = request.headers['Pipelines']!;
    }

    switch (request.method) {
      case 'OPTIONS':
        return Rtsp2Response(
          statusCode: 200,
          reasonPhrase: 'OK',
          headers: {
            ...baseHeaders,
            'Public': 'OPTIONS, DESCRIBE, SETUP, PLAY, PAUSE, TEARDOWN',
            'Supported': 'play.basic, setup.rtp.rtcp.mux',
          },
        );

      case 'DESCRIBE':
        final sdp = buildSdpDescription(
          serverIp: serverIp,
          settings: settings,
        );
        return Rtsp2Response(
          statusCode: 200,
          reasonPhrase: 'OK',
          headers: {
            ...baseHeaders,
            'Content-Type': 'application/sdp',
            'Content-Base': request.uri.endsWith('/') ? request.uri : '${request.uri}/',
          },
          body: sdp,
        );

      case 'SETUP':
        _sessionState = Rtsp2SessionState.ready;
        _activeSessionId =
            request.sessionId ?? 'ks-${DateTime.now().millisecondsSinceEpoch}';
        final clientTransport =
            request.transport ?? 'RTP/AVP/TCP;unicast;interleaved=0-1';
        return Rtsp2Response(
          statusCode: 200,
          reasonPhrase: 'OK',
          headers: {
            ...baseHeaders,
            'Session': '$_activeSessionId;timeout=60',
            'Transport': clientTransport,
            'Accept-Ranges': 'npt',
          },
        );

      case 'PLAY':
        if (_sessionState == Rtsp2SessionState.init) {
          return Rtsp2Response(
            statusCode: 455,
            reasonPhrase: 'Method Not Valid in This State',
            headers: baseHeaders,
          );
        }
        _sessionState = Rtsp2SessionState.playing;
        return Rtsp2Response(
          statusCode: 200,
          reasonPhrase: 'OK',
          headers: {
            ...baseHeaders,
            'Session': _activeSessionId,
            'Range': 'npt=now-',
            'RTP-Info': 'url="${request.uri}/trackID=0";seq=1;rtptime=0',
          },
        );

      case 'PAUSE':
        if (_sessionState != Rtsp2SessionState.playing) {
          return Rtsp2Response(
            statusCode: 455,
            reasonPhrase: 'Method Not Valid in This State',
            headers: baseHeaders,
          );
        }
        _sessionState = Rtsp2SessionState.ready;
        return Rtsp2Response(
          statusCode: 200,
          reasonPhrase: 'OK',
          headers: {
            ...baseHeaders,
            'Session': _activeSessionId,
          },
        );

      case 'TEARDOWN':
        _sessionState = Rtsp2SessionState.init;
        return Rtsp2Response(
          statusCode: 200,
          reasonPhrase: 'OK',
          headers: {
            ...baseHeaders,
            'Session': _activeSessionId,
            'Connection': 'close',
          },
        );

      default:
        return Rtsp2Response(
          statusCode: 501,
          reasonPhrase: 'Not Implemented',
          headers: baseHeaders,
        );
    }
  }

  /// Packs an [RtpPacket] into an **RTSP 2.0 Interleaved Binary Frame** per
  /// **RFC 7826 Section 14**:
  /// ```text
  /// Byte 0: 0x24 ('$')
  /// Byte 1: Channel ID (e.g. 0 = Video RTP, 1 = Video RTCP, 2 = Audio RTP)
  /// Bytes 2..3: Length of encapsulated RTP packet in bytes (uint16 big-endian)
  /// Bytes 4..N: Raw RTP packet bytes
  /// ```
  Uint8List packInterleavedRtpFrame({
    required int channel,
    required RtpPacket rtpPacket,
  }) {
    final rtpBytes = rtpPacket.toBytes();
    final frame = Uint8List(4 + rtpBytes.length);
    final bd = ByteData.sublistView(frame);
    bd.setUint8(0, interleavedMagicDollar);
    bd.setUint8(1, channel & 0xFF);
    bd.setUint16(2, rtpBytes.length & 0xFFFF, Endian.big);
    frame.setRange(4, frame.length, rtpBytes);
    return frame;
  }

  /// Unpacks an **RTSP 2.0 Interleaved Binary Frame** (`RFC 7826 Section 14`) into
  /// its `(channel, RtpPacket)` pair.
  (int channel, RtpPacket packet) unpackInterleavedRtpFrame(Uint8List frameBytes) {
    if (frameBytes.length < 4 + RtpPacket.fixedHeaderSize ||
        frameBytes[0] != interleavedMagicDollar) {
      throw const FormatException('Invalid RTSP 2.0 interleaved binary frame');
    }
    final bd = ByteData.sublistView(frameBytes);
    final channel = bd.getUint8(1);
    final length = bd.getUint16(2, Endian.big);
    if (frameBytes.length < 4 + length) {
      throw const FormatException('Truncated RTSP 2.0 interleaved RTP payload');
    }
    final rtpSlice = Uint8List.sublistView(frameBytes, 4, 4 + length);
    return (channel, RtpPacket.fromBytes(rtpSlice));
  }

  @override
  Future<void> handleSignalingMessage(
    MobileStreamSession session,
    Map<String, dynamic> message, {
    required void Function() onTelemetryUpdated,
  }) async {
    final type = message['type']?.toString();

    // Initiate RFC 7826 RTSP 2.0 pipelined SETUP + PLAY handshake when session welcomes or updates
    if (type == 'welcome' ||
        type == 'settings_update' ||
        type == 'stream_restart') {
      final setupReq = Rtsp2Request(
        method: 'SETUP',
        uri: 'rtsp://${session.device.hostIp}:${session.device.port}/live/trackID=0',
        headers: const {
          'CSeq': '1',
          'Transport': 'RTP/AVP/TCP;unicast;interleaved=0-1',
          'Pipelines': '100',
        },
      );
      final playReq = Rtsp2Request(
        method: 'PLAY',
        uri: 'rtsp://${session.device.hostIp}:${session.device.port}/live',
        headers: {
          'CSeq': '2',
          'Session': _activeSessionId,
          'Pipelines': '100',
        },
      );
      try {
        session.webSocket?.add(json.encode({
          'type': 'rtsp2_request',
          'raw': setupReq.serialize(),
        }));
        session.webSocket?.add(json.encode({
          'type': 'rtsp2_request',
          'raw': playReq.serialize(),
        }));
      } catch (_) {}
    } else if (type == 'rtsp2_request' && message['raw'] is String) {
      final req = Rtsp2Request.parse(message['raw'] as String);
      final resp = processRtsp2Request(
        req,
        serverIp: session.device.hostIp,
        settings: session.settings,
      );
      session.webSocket?.add(
        json.encode({
          'type': 'rtsp2_response',
          'raw': resp.serialize(),
        }),
      );
      onTelemetryUpdated();
    } else if (type == 'rtsp2_response' && message['raw'] is String) {
      final resp = Rtsp2Response.parse(message['raw'] as String);
      if (resp.statusCode == 200) {
        if (resp.sessionId != null && resp.sessionId!.isNotEmpty) {
          _activeSessionId = resp.sessionId!;
        }
        _sessionState = Rtsp2SessionState.playing;
      }
      onTelemetryUpdated();
    }

    // Delegate to parent ProtocolTransport so live hardware video + audio tracks attach seamlessly
    await super.handleSignalingMessage(
      session,
      message,
      onTelemetryUpdated: onTelemetryUpdated,
    );
  }
}

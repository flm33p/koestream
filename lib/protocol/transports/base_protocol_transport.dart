import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import '../../desktop/services/virtual_audio_service.dart';
import '../models.dart';
import '../rtp/rtp_packet.dart';
import '../rtp/rtp_payload_packetizer.dart';
import '../streaming_engine.dart';

/// Abstract Object-Oriented base class for all KoeStream transport protocols.
///
/// Implements the **Strategy & Template Method** OOP patterns in 100% pure Dart
/// (zero `flutter_webrtc` dependency):
/// - Subclasses ([WebRtcProtocolTransport], [Rtsp2ProtocolTransport], [SrtProtocolTransport])
///   inherit the common hardware-accelerated RTP media packet receiver (video NALU
///   reassembly -> C++ Windows Media Foundation decoder -> Direct Virtual Camera injection,
///   plus audio PCM routing -> C++ WASAPI `CABLE Input` / speakers), bitrate calculation,
///   and codec packetizer resolution, while adding their own RFC-compliant session control
///   and wire framing.
abstract class ProtocolTransport {
  /// Binary framing magic byte (`0x24` = `'$'`) per **RFC 7826 Section 14**.
  static const int interleavedMagicDollar = 0x24;

  /// The enum identifier associated with this transport implementation.
  StreamingProtocol get protocol;

  /// Human-readable protocol name & version (e.g., `'RTSP/2.0'`, `'WebRTC 1.0'`, `'SRT v1.5'`).
  String get protocolVersion;

  /// Official IETF RFC(s) implemented by this transport class.
  String get rfcSpecification;

  /// Default network port used when none is explicitly configured.
  int get defaultPort => 8765;

  /// Overhead multiplier for transport headers (e.g. 1.0 for WebRTC/RTSP2, 1.2 for SRT MPEG-TS).
  double get transportBitrateOverheadFactor => 1.0;

  const ProtocolTransport();

  /// Resolves the polymorphic [RtpPayloadPacketizer] corresponding to the active [VideoCodec].
  RtpPayloadPacketizer resolveVideoPacketizer(VideoCodec codec) =>
      RtpPacketizerFactory.forVideoCodec(codec);

  /// Resolves the polymorphic [RtpPayloadPacketizer] for Opus/PCM audio (`RFC 7587`).
  RtpPayloadPacketizer resolveAudioPacketizer() =>
      RtpPacketizerFactory.forOpusAudio();

  /// Template method that computes the optimal video bitrate in bps based on resolution,
  /// frame rate, active [VideoCodec] compression efficiency, and transport overhead.
  int calculateRecommendedBitrate({
    required int width,
    required int height,
    required int fps,
    VideoCodec videoCodec = VideoCodec.h264,
  }) {
    final pixels = width * height;
    int baseBps;
    if (pixels >= 3840 * 2160) {
      baseBps = fps >= 60 ? 32000000 : 22000000;
    } else if (pixels >= 1920 * 1080) {
      baseBps = fps >= 60 ? 14000000 : 8000000;
    } else if (pixels >= 1280 * 720) {
      baseBps = fps >= 60 ? 7000000 : 4500000;
    } else {
      baseBps = 2500000;
    }

    final codecAdjusted = (baseBps * videoCodec.bitrateEfficiencyFactor).round();
    return (codecAdjusted * transportBitrateOverheadFactor).round();
  }

  /// Builds the external ingest or connection URI for OBS Studio, VLC, or Desktop clients.
  String buildStreamUrl(
    String hostIp, {
    required int port,
    required StreamSettings settings,
    String? sessionToken,
  });

  /// Base template method that handles real-time control signaling and initializes
  /// native video decoding + WASAPI audio routing across all transport subclasses.
  Future<void> handleSignalingMessage(
    MobileStreamSession session,
    Map<String, dynamic> message, {
    required void Function() onTelemetryUpdated,
  }) async {
    final type = message['type']?.toString();
    if (type == 'welcome' ||
        type == 'settings_update' ||
        type == 'stream_restart') {
      if (message['settings'] is Map<String, dynamic>) {
        final parsed = StreamSettings.fromJson(
          message['settings'] as Map<String, dynamic>,
        );
        session.updateSessionSettings(parsed);
      } else {
        session.initializeMediaPipeline();
      }
      onTelemetryUpdated();
    } else if (type == 'webrtc_offer') {
      await establishHardwareMediaTracks(
        session,
        message,
        onTelemetryUpdated: onTelemetryUpdated,
      );
    }
  }

  /// Negotiates the RFC 8866 SDP Answer in pure Dart (zero `libwebrtc`), initializes
  /// the native Windows Media Foundation decoder & WASAPI audio output router, and starts
  /// the RTP telemetry polling timer.
  Future<void> establishHardwareMediaTracks(
    MobileStreamSession session,
    Map<String, dynamic> msg, {
    required void Function() onTelemetryUpdated,
  }) async {
    try {
      session.initializeMediaPipeline();

      final offerSdp = msg['sdp']?.toString() ?? '';
      final answerSdp = WebRtcSdpUtils.injectBitrateToSdp(
        offerSdp.isNotEmpty
            ? offerSdp.replaceAll('a=sendonly', 'a=recvonly')
            : _buildDefaultAnswerSdp(session),
        session.settings.videoBitrateBps,
        session.settings.fps,
        preferredCodec: session.settings.videoCodec,
      );

      session.webSocket?.add(json.encode({
        'type': 'webrtc_answer',
        'sdp': answerSdp,
        'sdpType': 'answer',
      }));

      session.statsTimer?.cancel();
      session.statsTimer = Timer.periodic(
        const Duration(milliseconds: 250),
        (_) => pollRtpMediaStats(session, onTelemetryUpdated),
      );

      onTelemetryUpdated();
    } catch (_) {}
  }

  String _buildDefaultAnswerSdp(MobileStreamSession session) {
    final vp = resolveVideoPacketizer(session.settings.videoCodec);
    final ap = resolveAudioPacketizer();
    return [
      'v=0',
      'o=koestream-desktop 1 1 IN IP4 0.0.0.0',
      's=KoeStream Pure-Dart WebRTC Session',
      't=0 0',
      if (!session.settings.audioOnly) ...[
        'm=video 9 UDP/TLS/RTP/SAVPF ${vp.defaultPayloadType}',
        'c=IN IP4 0.0.0.0',
        ...vp.buildSdpAttributes(
          bitrateBps: session.settings.videoBitrateBps,
          fps: session.settings.fps,
        ),
        'a=recvonly',
      ],
      if (session.settings.micEnabled || session.settings.audioOnly) ...[
        'm=audio 9 UDP/TLS/RTP/SAVPF ${ap.defaultPayloadType}',
        'c=IN IP4 0.0.0.0',
        ...ap.buildSdpAttributes(
          bitrateBps: session.settings.audioBitrateBps,
        ),
        'a=recvonly',
      ],
    ].join('\r\n');
  }

  /// Processes an incoming binary media frame (`RFC 7826` interleaved RTP `$` frame
  /// or `draft-sharabayko-srt` `SrtDataPacket`) received from the Android Server.
  void handleBinaryMediaPacket(
    MobileStreamSession session,
    Uint8List frameBytes, {
    required void Function() onTelemetryUpdated,
  }) {
    if (frameBytes.length < 4 + RtpPacket.fixedHeaderSize) return;
    session.totalBytesReceived += frameBytes.length;

    int channel = 0;
    RtpPacket rtpPacket;

    try {
      if (frameBytes[0] == interleavedMagicDollar) {
        final bd = ByteData.sublistView(frameBytes);
        channel = bd.getUint8(1);
        final length = bd.getUint16(2, Endian.big);
        if (frameBytes.length < 4 + length) return;
        rtpPacket = RtpPacket.fromBytes(
          Uint8List.sublistView(frameBytes, 4, 4 + length),
        );
      } else if (frameBytes.length >= 16 + RtpPacket.fixedHeaderSize &&
          (frameBytes[0] & 0x80) == 0) {
        // SRT Data Packet (F=0, 16-byte header + RTP payload)
        rtpPacket = RtpPacket.fromBytes(
          Uint8List.sublistView(frameBytes, 16),
        );
        channel = rtpPacket.payloadType == 111 ? 2 : 0;
      } else {
        rtpPacket = RtpPacket.fromBytes(frameBytes);
        channel = rtpPacket.payloadType == 111 ? 2 : 0;
      }
    } catch (_) {
      return;
    }

    // Channel 2 or PayloadType 111 = Audio RTP packet
    if (channel == 2 || rtpPacket.payloadType == 111) {
      session.hasAudioTrack = true;
      final shouldPlay =
          session.virtualAudioEnabled || session.audioMonitorEnabled;
      final effectiveGain = shouldPlay ? session.micVolume : 0.0;
      final vu = NativeWasapiBridge.instance.pushPcm16Bytes(
        rtpPacket.payload,
        volumeGain: effectiveGain,
      );
      session.audioLevel = vu;
      return;
    }

    // Channel 0 = Video RTP packet
    if (session.settings.audioOnly) return;
    session.hasVideoTrack = true;

    // Synchronize video codec dynamically from inbound RTP Payload Type
    // (96 = H.264, 97 = H.265/HEVC, 98 = AV1) to avoid mismatches
    VideoCodec packetCodec = session.settings.videoCodec;
    if (rtpPacket.payloadType == 96) {
      packetCodec = VideoCodec.h264;
    } else if (rtpPacket.payloadType == 97) {
      packetCodec = VideoCodec.h265;
    } else if (rtpPacket.payloadType == 98) {
      packetCodec = VideoCodec.av1;
    }
    if (packetCodec != session.settings.videoCodec) {
      session.updateSessionSettings(
        session.settings.copyWith(videoCodec: packetCodec),
      );
    }

    // Flush any pending packets from a previous frame if a new timestamp arrived
    if (session.pendingVideoRtpPackets.isNotEmpty &&
        session.pendingVideoRtpPackets.first.timestamp != rtpPacket.timestamp) {
      _flushPendingVideoPackets(session);
    }

    session.pendingVideoRtpPackets.add(rtpPacket);

    // Complete frame received (marker bit set) or safety limit reached (2048 packets ~2.4MB)
    if (rtpPacket.marker || session.pendingVideoRtpPackets.length >= 2048) {
      _flushPendingVideoPackets(session);
    }
  }

  void _flushPendingVideoPackets(MobileStreamSession session) {
    if (session.pendingVideoRtpPackets.isEmpty) return;

    // Sort packets by RTP sequence number accounting for 16-bit wrap-around
    session.pendingVideoRtpPackets.sort((a, b) {
      final diff = (a.sequenceNumber - b.sequenceNumber) & 0xFFFF;
      return diff > 32768 ? -1 : (diff == 0 ? 0 : 1);
    });

    final frameTimestamp = session.pendingVideoRtpPackets.first.timestamp;
    final packetizer = resolveVideoPacketizer(session.settings.videoCodec);
    final naluBytes = packetizer.depacketizePackets(
      session.pendingVideoRtpPackets,
    );
    session.pendingVideoRtpPackets.clear();

    if (naluBytes.isNotEmpty) {
      session.framesReceivedInWindow++;
      session.decodeAndRenderVideoNalu(naluBytes, frameTimestamp);
    }
  }

  /// Polls inbound RTP telemetry (video FPS, bitrate, resolution, and audio VU level).
  Future<void> pollRtpMediaStats(
    MobileStreamSession session,
    void Function() onTelemetryUpdated,
  ) async {
    final now = DateTime.now();
    final totalBytes = session.totalBytesReceived;

    if (session.prevStatsTime != null) {
      final elapsedSec =
          now.difference(session.prevStatsTime!).inMilliseconds / 1000.0;
      if (elapsedSec > 0) {
        if (totalBytes > session.prevBytesReceived) {
          final deltaBits = (totalBytes - session.prevBytesReceived) * 8.0;
          session.bitrateMbps = (deltaBits / elapsedSec) / 1000000.0;
        }
        if (!session.settings.audioOnly && session.framesReceivedInWindow > 0) {
          session.currentFps =
              (session.framesReceivedInWindow / elapsedSec).clamp(1.0, 120.0);
          session.framesReceivedInWindow = 0;
        }
      }
    }

    session.prevBytesReceived = totalBytes;
    session.prevStatsTime = now;
    onTelemetryUpdated();
  }

  /// Cleans up protocol-specific timers and native media resources when a session ends.
  Future<void> disposeSession(MobileStreamSession session) async {
    session.statsTimer?.cancel();
    session.pendingVideoRtpPackets.clear();
  }
}

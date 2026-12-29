import 'dart:typed_data';
import '../models.dart';
import 'rtp_packet.dart';

/// Abstract Object-Oriented base class for all RTP Media Payload Packetizers.
///
/// Defines the polymorphic contract for packetizing raw encoded media frames
/// (H.264 NALUs, H.265/HEVC NALUs, AV1 OBUs, or Opus audio frames) into
/// RFC-compliant [RtpPacket] sequences and reassembling them on the receiver,
/// as well as generating the codec-specific SDP media attributes (`RFC 8866`).
abstract class RtpPayloadPacketizer {
  /// Standard SDP media subtype name (e.g. `'H264'`, `'H265'`, `'AV1'`, `'opus'`).
  String get codecMimeSubtype;

  /// Dynamic RTP Payload Type (96..127 per RFC 3551).
  int get defaultPayloadType;

  /// RTP timestamp clock rate in Hz (90000 for video codecs, 48000 for Opus).
  int get clockRateHz;

  /// Official IETF RFC or standards document implemented by this class.
  String get rfcSpecification;

  const RtpPayloadPacketizer();

  /// Generates the SDP (`RFC 8866`) `a=rtpmap` and `a=fmtp` lines for this codec.
  List<String> buildSdpAttributes({
    int? payloadType,
    int bitrateBps = 8000000,
    int fps = 30,
  });

  /// Splits an encoded media access unit / frame into one or more RTP payloads
  /// respecting [maxPayloadSize] (default 1200 bytes to avoid IP fragmentation),
  /// and wraps each fragment in an [RtpPacket] (**RFC 3550**).
  List<RtpPacket> packetizeFrame({
    required Uint8List frameBytes,
    required int rtpTimestamp,
    required int ssrc,
    required int startSequenceNumber,
    int maxPayloadSize = 1200,
    bool isKeyframe = false,
  }) {
    if (frameBytes.isEmpty) return const [];

    // For AV1 (which is raw OBUs, not Annex-B), treat as single access unit
    if (codecMimeSubtype == 'AV1') {
      final cleanFrame = stripAnnexBStartCode(frameBytes);
      final rawPayloads = buildRtpPayloads(
        cleanFrame,
        maxPayloadSize: maxPayloadSize,
        isKeyframe: isKeyframe,
      );
      final packets = <RtpPacket>[];
      for (var i = 0; i < rawPayloads.length; i++) {
        final isLast = i == rawPayloads.length - 1;
        packets.add(
          RtpPacket(
            marker: isLast,
            payloadType: defaultPayloadType,
            sequenceNumber: (startSequenceNumber + i) & 0xFFFF,
            timestamp: rtpTimestamp & 0xFFFFFFFF,
            ssrc: ssrc & 0xFFFFFFFF,
            payload: rawPayloads[i],
          ),
        );
      }
      return packets;
    }

    // For H.264 and H.265, split multiple NAL units (e.g. VPS, SPS, PPS, IDR)
    final nalus = splitAnnexBNalUnits(frameBytes);
    final allPayloads = <Uint8List>[];

    for (final nalu in nalus) {
      if (nalu.isEmpty) continue;
      final payloads = buildRtpPayloads(
        nalu,
        maxPayloadSize: maxPayloadSize,
        isKeyframe: isKeyframe,
      );
      allPayloads.addAll(payloads);
    }

    final packets = <RtpPacket>[];
    for (var i = 0; i < allPayloads.length; i++) {
      final isLast = i == allPayloads.length - 1;
      packets.add(
        RtpPacket(
          marker: isLast,
          payloadType: defaultPayloadType,
          sequenceNumber: (startSequenceNumber + i) & 0xFFFF,
          timestamp: rtpTimestamp & 0xFFFFFFFF,
          ssrc: ssrc & 0xFFFFFFFF,
          payload: allPayloads[i],
        ),
      );
    }
    return packets;
  }

  /// Splits an Annex-B elementary bitstream containing one or more NAL units
  /// separated by 3-byte (`0x000001`) or 4-byte (`0x00000001`) start codes into
  /// a list of individual raw NAL units (without start code prefixes).
  static List<Uint8List> splitAnnexBNalUnits(Uint8List data) {
    if (data.isEmpty) return const [];
    final nalus = <Uint8List>[];
    var i = 0;
    var start = -1;

    while (i <= data.length - 3) {
      if (data[i] == 0 &&
          data[i + 1] == 0 &&
          (data[i + 2] == 1 ||
              (data[i + 2] == 0 && i <= data.length - 4 && data[i + 3] == 1))) {
        final prefixLen = (data[i + 2] == 1) ? 3 : 4;
        if (start != -1 && i > start) {
          nalus.add(Uint8List.sublistView(data, start, i));
        }
        start = i + prefixLen;
        i += prefixLen;
      } else {
        i++;
      }
    }
    if (start != -1 && start < data.length) {
      nalus.add(Uint8List.sublistView(data, start, data.length));
    } else if (start == -1 && data.isNotEmpty) {
      nalus.add(data);
    }
    return nalus;
  }

  /// Codec-specific fragmentation of a single NAL unit / OBU / audio frame into
  /// RTP payload chunks no larger than [maxPayloadSize].
  List<Uint8List> buildRtpPayloads(
    Uint8List cleanFrameBytes, {
    int maxPayloadSize = 1200,
    bool isKeyframe = false,
  });

  /// Reassembles a sequence of RTP packets belonging to the same timestamp/access unit
  /// back into the original elementary bitstream unit.
  Uint8List depacketizePackets(List<RtpPacket> packets);

  /// Utility to strip leading Annex-B start codes (`0x000001` or `0x00000001`) if present.
  static Uint8List stripAnnexBStartCode(Uint8List data) {
    if (data.length >= 4 &&
        data[0] == 0x00 &&
        data[1] == 0x00 &&
        data[2] == 0x00 &&
        data[3] == 0x01) {
      return Uint8List.sublistView(data, 4);
    }
    if (data.length >= 3 &&
        data[0] == 0x00 &&
        data[1] == 0x00 &&
        data[2] == 0x01) {
      return Uint8List.sublistView(data, 3);
    }
    return data;
  }
}

/// **H.264 (AVC)** RTP Payload Packetizer implementing **IETF RFC 6184**.
///
/// Supports:
/// - **Single NAL Unit Packet** (RFC 6184 Section 5.6) when NAL unit <= `maxPayloadSize`.
/// - **STAP-A Aggregation Packet** (Type 24, RFC 6184 Section 5.7.1) for SPS/PPS parameter sets.
/// - **FU-A Fragmentation Units** (Type 28, RFC 6184 Section 5.8) when NAL unit > `maxPayloadSize`.
///
/// ### RFC 6184 FU-A Header Structure (2 bytes):
/// - **FU indicator (1 byte)**: `[F (1b) | NRI (2b) | Type=28 (5b)]`
/// - **FU header (1 byte)**: `[S (1b) | E (1b) | R=0 (1b) | OrigNALType (5b)]`
class H264RtpPacketizer extends RtpPayloadPacketizer {
  static const int nalTypeStapA = 24;
  static const int nalTypeFuA = 28;

  const H264RtpPacketizer();

  @override
  String get codecMimeSubtype => 'H264';

  @override
  int get defaultPayloadType => 96;

  @override
  int get clockRateHz => 90000;

  @override
  String get rfcSpecification => 'RFC 6184';

  @override
  List<String> buildSdpAttributes({
    int? payloadType,
    int bitrateBps = 8000000,
    int fps = 30,
  }) {
    final pt = payloadType ?? defaultPayloadType;
    return [
      'a=rtpmap:$pt H264/$clockRateHz',
      'a=fmtp:$pt packetization-mode=1;profile-level-id=42e01f;sprop-parameter-sets=Z0LgH5ZUCg+I,aM4BqA==',
      'a=framerate:$fps',
    ];
  }

  @override
  List<Uint8List> buildRtpPayloads(
    Uint8List cleanFrameBytes, {
    int maxPayloadSize = 1200,
    bool isKeyframe = false,
  }) {
    if (cleanFrameBytes.isEmpty) return const [];

    // Single NAL Unit Mode (RFC 6184 Section 5.6)
    if (cleanFrameBytes.length <= maxPayloadSize) {
      return [Uint8List.fromList(cleanFrameBytes)];
    }

    // FU-A Fragmentation Mode (RFC 6184 Section 5.8)
    final nalHeader = cleanFrameBytes[0];
    final fnri = nalHeader & 0xE0; // Preserve F (1 bit) and NRI (2 bits)
    final origNalType = nalHeader & 0x1F;
    final fuIndicator = fnri | nalTypeFuA;

    final nalBody = Uint8List.sublistView(cleanFrameBytes, 1);
    final maxChunk = (maxPayloadSize - 2).clamp(1, maxPayloadSize);
    final payloads = <Uint8List>[];

    var offset = 0;
    while (offset < nalBody.length) {
      final remaining = nalBody.length - offset;
      final chunkLen = remaining > maxChunk ? maxChunk : remaining;
      final isFirst = offset == 0;
      final isLast = (offset + chunkLen) >= nalBody.length;

      final fuHeader = ((isFirst ? 1 : 0) << 7) |
          ((isLast ? 1 : 0) << 6) |
          origNalType;

      final packetPayload = Uint8List(2 + chunkLen);
      packetPayload[0] = fuIndicator;
      packetPayload[1] = fuHeader;
      packetPayload.setRange(2, 2 + chunkLen, nalBody, offset);
      payloads.add(packetPayload);

      offset += chunkLen;
    }
    return payloads;
  }

  /// Packs multiple small H.264 NAL units (e.g., SPS + PPS) into a single
  /// STAP-A (Type 24) Aggregation Packet per **RFC 6184 Section 5.7.1**.
  Uint8List buildStapAPacket(List<Uint8List> nalUnits) {
    var maxNri = 0;
    final out = BytesBuilder(copy: false);
    for (final nalu in nalUnits) {
      if (nalu.isEmpty) continue;
      final nri = (nalu[0] >> 5) & 0x03;
      if (nri > maxNri) maxNri = nri;
    }
    final stapHeader = ((maxNri & 0x03) << 5) | nalTypeStapA;
    out.addByte(stapHeader);
    for (final nalu in nalUnits) {
      if (nalu.isEmpty) continue;
      out.addByte((nalu.length >> 8) & 0xFF);
      out.addByte(nalu.length & 0xFF);
      out.add(nalu);
    }
    return out.toBytes();
  }

  @override
  Uint8List depacketizePackets(List<RtpPacket> packets) {
    if (packets.isEmpty) return Uint8List(0);
    final nalUnits = <Uint8List>[];
    final fuBuffer = BytesBuilder(copy: false);
    int activeFuNalHeader = -1;
    bool fuHasStart = false;

    void resetFu() {
      fuBuffer.clear();
      activeFuNalHeader = -1;
      fuHasStart = false;
    }

    for (final pkt in packets) {
      final p = pkt.payload;
      if (p.isEmpty) continue;
      final nalType = p[0] & 0x1F;

      if (nalType == nalTypeFuA) {
        if (p.length < 2) continue;
        final fuIndicator = p[0];
        final fuHeader = p[1];
        final isStart = ((fuHeader >> 7) & 0x01) == 1;
        final isEnd = ((fuHeader >> 6) & 0x01) == 1;

        if (isStart) {
          resetFu();
          activeFuNalHeader = (fuIndicator & 0xE0) | (fuHeader & 0x1F);
          fuHasStart = true;
          fuBuffer.add(Uint8List.sublistView(p, 2));
        } else if (fuHasStart) {
          fuBuffer.add(Uint8List.sublistView(p, 2));
        }

        if (isEnd && fuHasStart && activeFuNalHeader != -1) {
          final b = BytesBuilder(copy: false);
          b.addByte(activeFuNalHeader);
          b.add(fuBuffer.takeBytes());
          nalUnits.add(b.toBytes());
          resetFu();
        }
      } else if (nalType == nalTypeStapA) {
        resetFu();
        var offset = 1;
        while (offset + 2 <= p.length) {
          final naluLen = (p[offset] << 8) | p[offset + 1];
          offset += 2;
          if (offset + naluLen <= p.length) {
            nalUnits.add(Uint8List.sublistView(p, offset, offset + naluLen));
            offset += naluLen;
          } else {
            break;
          }
        }
      } else if (nalType >= 1 && nalType <= 23) {
        resetFu();
        nalUnits.add(Uint8List.fromList(p));
      }
    }
    resetFu();

    if (nalUnits.isEmpty) return Uint8List(0);

    final out = BytesBuilder(copy: false);
    for (final nalu in nalUnits) {
      if (nalu.length >= 4 &&
          nalu[0] == 0 && nalu[1] == 0 && nalu[2] == 0 && nalu[3] == 1) {
        out.add(nalu);
      } else if (nalu.length >= 3 &&
          nalu[0] == 0 && nalu[1] == 0 && nalu[2] == 1) {
        out.add(const [0x00]);
        out.add(nalu);
      } else {
        out.add(const [0x00, 0x00, 0x00, 0x01]);
        out.add(nalu);
      }
    }
    return out.toBytes();
  }
}

/// **H.265 (HEVC)** RTP Payload Packetizer implementing **IETF RFC 7798**.
///
/// Supports:
/// - **2-byte HEVC NAL Unit Header** (`[F(1b) | Type(6b) | LayerId(6b) | TID(3b)]`, RFC 7798 Section 1.1.4).
/// - **Single NAL Unit Packet** (RFC 7798 Section 4.4.1).
/// - **Aggregation Packet (AP, Type=48)** (RFC 7798 Section 4.4.2).
/// - **Fragmentation Unit (FU, Type=49)** (RFC 7798 Section 4.4.3) with 2-byte `PayloadHdr` + 1-byte `FU header`.
class H265RtpPacketizer extends RtpPayloadPacketizer {
  static const int hevcTypeAp = 48;
  static const int hevcTypeFu = 49;

  const H265RtpPacketizer();

  @override
  String get codecMimeSubtype => 'H265';

  @override
  int get defaultPayloadType => 97;

  @override
  int get clockRateHz => 90000;

  @override
  String get rfcSpecification => 'RFC 7798';

  @override
  List<String> buildSdpAttributes({
    int? payloadType,
    int bitrateBps = 8000000,
    int fps = 30,
  }) {
    final pt = payloadType ?? defaultPayloadType;
    return [
      'a=rtpmap:$pt H265/$clockRateHz',
      'a=fmtp:$pt profile-space=0;profile-id=1;tier-flag=0;level-id=120;interop-constraints=B00000000000;sprop-vps=QAEMAf//AWAAAAMAsAAAAwAAAwB7rAk=;sprop-sps=QgEBAWAAAAMAsAAAAwAAAwB7oAUAgC3lwC0wA4k1kAE=;sprop-pps=RAHA8vA8kA==',
      'a=framerate:$fps',
    ];
  }

  @override
  List<Uint8List> buildRtpPayloads(
    Uint8List cleanFrameBytes, {
    int maxPayloadSize = 1200,
    bool isKeyframe = false,
  }) {
    if (cleanFrameBytes.length < 2) return const [];

    // Single NAL Unit Packet (RFC 7798 Section 4.4.1)
    if (cleanFrameBytes.length <= maxPayloadSize) {
      return [Uint8List.fromList(cleanFrameBytes)];
    }

    // Fragmentation Unit (FU, Type=49) per RFC 7798 Section 4.4.3:
    // Original 2-byte HEVC NAL header:
    // Byte 0: [F(1b) | Type(6b) | LayerId_hi(1b)]
    // Byte 1: [LayerId_lo(5b) | TID(3b)]
    final origByte0 = cleanFrameBytes[0];
    final origByte1 = cleanFrameBytes[1];
    final origNalType = (origByte0 >> 1) & 0x3F;

    // Set Type = 49 (hevcTypeFu) in PayloadHdr while preserving F, LayerId, TID
    final payloadHdr0 = (origByte0 & 0x81) | ((hevcTypeFu & 0x3F) << 1);
    final payloadHdr1 = origByte1;

    final nalBody = Uint8List.sublistView(cleanFrameBytes, 2);
    final maxChunk = (maxPayloadSize - 3).clamp(1, maxPayloadSize);
    final payloads = <Uint8List>[];

    var offset = 0;
    while (offset < nalBody.length) {
      final remaining = nalBody.length - offset;
      final chunkLen = remaining > maxChunk ? maxChunk : remaining;
      final isFirst = offset == 0;
      final isLast = (offset + chunkLen) >= nalBody.length;

      // 1-byte FU header: [S(1b) | E(1b) | FuType(6b)]
      final fuHeader = ((isFirst ? 1 : 0) << 7) |
          ((isLast ? 1 : 0) << 6) |
          (origNalType & 0x3F);

      final packetPayload = Uint8List(3 + chunkLen);
      packetPayload[0] = payloadHdr0;
      packetPayload[1] = payloadHdr1;
      packetPayload[2] = fuHeader;
      packetPayload.setRange(3, 3 + chunkLen, nalBody, offset);
      payloads.add(packetPayload);

      offset += chunkLen;
    }

    return payloads;
  }

  @override
  Uint8List depacketizePackets(List<RtpPacket> packets) {
    if (packets.isEmpty) return Uint8List(0);
    final nalUnits = <Uint8List>[];
    final fuBuffer = BytesBuilder(copy: false);
    int activeFuByte0 = -1;
    int activeFuByte1 = -1;
    bool fuHasStart = false;

    void resetFu() {
      fuBuffer.clear();
      activeFuByte0 = -1;
      activeFuByte1 = -1;
      fuHasStart = false;
    }

    for (final pkt in packets) {
      final p = pkt.payload;
      if (p.length < 2) continue;
      final payloadType = (p[0] >> 1) & 0x3F;

      if (payloadType == hevcTypeFu) {
        if (p.length < 3) continue;
        final fuHeader = p[2];
        final isStart = ((fuHeader >> 7) & 0x01) == 1;
        final isEnd = ((fuHeader >> 6) & 0x01) == 1;
        if (isStart) {
          resetFu();
          final origType = fuHeader & 0x3F;
          activeFuByte0 = (p[0] & 0x81) | (origType << 1);
          activeFuByte1 = p[1];
          fuHasStart = true;
          fuBuffer.add(Uint8List.sublistView(p, 3));
        } else if (fuHasStart) {
          fuBuffer.add(Uint8List.sublistView(p, 3));
        }

        if (isEnd && fuHasStart && activeFuByte0 != -1) {
          final b = BytesBuilder(copy: false);
          b.addByte(activeFuByte0);
          b.addByte(activeFuByte1);
          b.add(fuBuffer.takeBytes());
          nalUnits.add(b.toBytes());
          resetFu();
        }
      } else if (payloadType == hevcTypeAp) {
        resetFu();
        // Aggregation Packet (AP) per RFC 7798 Section 4.4.2
        var offset = 2; // Skip 2-byte AP PayloadHdr
        while (offset + 2 <= p.length) {
          final naluLen = (p[offset] << 8) | p[offset + 1];
          offset += 2;
          if (offset + naluLen <= p.length) {
            nalUnits.add(Uint8List.sublistView(p, offset, offset + naluLen));
            offset += naluLen;
          } else {
            break;
          }
        }
      } else if (payloadType < 48) {
        // Single HEVC NAL unit (VPS=32, SPS=33, PPS=34, IDR=19/20, etc.)
        resetFu();
        nalUnits.add(Uint8List.fromList(p));
      }
    }
    resetFu();

    if (nalUnits.isEmpty) return Uint8List(0);

    final out = BytesBuilder(copy: false);
    for (final nalu in nalUnits) {
      if (nalu.length >= 4 &&
          nalu[0] == 0 && nalu[1] == 0 && nalu[2] == 0 && nalu[3] == 1) {
        out.add(nalu);
      } else if (nalu.length >= 3 &&
          nalu[0] == 0 && nalu[1] == 0 && nalu[2] == 1) {
        out.add(const [0x00]);
        out.add(nalu);
      } else {
        out.add(const [0x00, 0x00, 0x00, 0x01]);
        out.add(nalu);
      }
    }
    return out.toBytes();
  }
}

/// **AV1** RTP Payload Packetizer implementing the **AOMedia / IETF AV1 RTP Payload Format**.
///
/// ### AV1 Aggregation Header (1 byte):
/// ```text
///  0 1 2 3 4 5 6 7
/// +-+-+-+-+-+-+-+-+
/// |Z|Y| W |N|-|-|-|
/// +-+-+-+-+-+-+-+-+
/// ```
/// - `Z` (bit 7): `1` if the first OBU element is a continuation of an OBU fragment from the previous RTP packet.
/// - `Y` (bit 6): `1` if the last OBU element will continue in the next RTP packet.
/// - `W` (bits 5..4): Number of OBU elements in the packet (`1..3`, or `0` if each OBU is preceded by a `leb128` length field).
/// - `N` (bit 3): `1` if this packet starts a new coded video sequence (Keyframe).
class Av1RtpPacketizer extends RtpPayloadPacketizer {
  const Av1RtpPacketizer();

  @override
  String get codecMimeSubtype => 'AV1';

  @override
  int get defaultPayloadType => 98;

  @override
  int get clockRateHz => 90000;

  @override
  String get rfcSpecification => 'IETF AVTCORE AV1-RTP / AOMedia v1.0';

  @override
  List<String> buildSdpAttributes({
    int? payloadType,
    int bitrateBps = 8000000,
    int fps = 30,
  }) {
    final pt = payloadType ?? defaultPayloadType;
    return [
      'a=rtpmap:$pt AV1/$clockRateHz',
      'a=fmtp:$pt profile=0;level-idx=8;tier=0',
      'a=framerate:$fps',
    ];
  }

  /// Encodes an unsigned integer as an AV1 `leb128` variable-length byte sequence.
  static Uint8List encodeLeb128(int value) {
    final bytes = <int>[];
    var remaining = value;
    do {
      var byte = remaining & 0x7F;
      remaining >>= 7;
      if (remaining > 0) {
        byte |= 0x80;
      }
      bytes.add(byte);
    } while (remaining > 0);
    return Uint8List.fromList(bytes);
  }

  /// Decodes a `leb128` integer at [offset], returning `(value, bytesRead)`.
  static (int value, int bytesRead) decodeLeb128(Uint8List data, int offset) {
    var value = 0;
    var shift = 0;
    var bytesRead = 0;
    while (offset + bytesRead < data.length) {
      final byte = data[offset + bytesRead];
      value |= (byte & 0x7F) << shift;
      bytesRead++;
      if ((byte & 0x80) == 0) break;
      shift += 7;
    }
    return (value, bytesRead);
  }

  @override
  List<Uint8List> buildRtpPayloads(
    Uint8List cleanFrameBytes, {
    int maxPayloadSize = 1200,
    bool isKeyframe = false,
  }) {
    if (cleanFrameBytes.isEmpty) return const [];

    // Single OBU element with W=1 (implicit length = remaining RTP payload)
    if (cleanFrameBytes.length + 1 <= maxPayloadSize) {
      final aggHeader = (0 << 7) | // Z=0
          (0 << 6) | // Y=0
          (1 << 4) | // W=1 (1 OBU element without explicit leb128 prefix)
          ((isKeyframe ? 1 : 0) << 3);
      final packet = Uint8List(1 + cleanFrameBytes.length);
      packet[0] = aggHeader;
      packet.setRange(1, packet.length, cleanFrameBytes);
      return [packet];
    }

    // Fragmented OBU across multiple RTP packets using Z and Y continuation flags (W=1)
    final maxChunk = (maxPayloadSize - 1).clamp(1, maxPayloadSize);
    final payloads = <Uint8List>[];
    var offset = 0;

    while (offset < cleanFrameBytes.length) {
      final remaining = cleanFrameBytes.length - offset;
      final chunkLen = remaining > maxChunk ? maxChunk : remaining;
      final isFirst = offset == 0;
      final isLast = (offset + chunkLen) >= cleanFrameBytes.length;

      final zBit = isFirst ? 0 : 1; // Z=1 on continuation fragments
      final yBit = isLast ? 0 : 1; // Y=1 when fragment continues in next packet
      final nBit = (isFirst && isKeyframe) ? 1 : 0;

      final aggHeader = (zBit << 7) | (yBit << 6) | (1 << 4) | (nBit << 3);
      final packetPayload = Uint8List(1 + chunkLen);
      packetPayload[0] = aggHeader;
      packetPayload.setRange(1, 1 + chunkLen, cleanFrameBytes, offset);
      payloads.add(packetPayload);

      offset += chunkLen;
    }

    return payloads;
  }

  @override
  Uint8List depacketizePackets(List<RtpPacket> packets) {
    if (packets.isEmpty) return Uint8List(0);
    final out = BytesBuilder(copy: false);
    for (final pkt in packets) {
      final p = pkt.payload;
      if (p.length < 2) continue;
      final aggHeader = p[0];
      final wField = (aggHeader >> 4) & 0x03;
      if (wField == 0) {
        // Length-prefixed OBU elements (leb128)
        var offset = 1;
        while (offset < p.length) {
          final (obuLen, read) = decodeLeb128(p, offset);
          offset += read;
          final end = (offset + obuLen).clamp(offset, p.length);
          out.add(Uint8List.sublistView(p, offset, end));
          offset = end;
        }
      } else {
        // W=1 single/fragmented OBU element
        final zBit = (aggHeader >> 7) & 0x01;
        // Skip orphan continuation fragments if we missed the start of this OBU
        if (zBit == 1 && out.isEmpty) continue;
        out.add(Uint8List.sublistView(p, 1));
      }
    }
    return out.toBytes();
  }
}

/// **Opus Audio** RTP Payload Packetizer implementing **IETF RFC 7587**.
class OpusRtpPacketizer extends RtpPayloadPacketizer {
  const OpusRtpPacketizer();

  @override
  String get codecMimeSubtype => 'opus';

  @override
  int get defaultPayloadType => 111;

  @override
  int get clockRateHz => 48000;

  @override
  String get rfcSpecification => 'RFC 7587';

  @override
  List<String> buildSdpAttributes({
    int? payloadType,
    int bitrateBps = 128000,
    int fps = 30,
  }) {
    final pt = payloadType ?? defaultPayloadType;
    return [
      'a=rtpmap:$pt opus/$clockRateHz/2',
      'a=fmtp:$pt minptime=10;useinbandfec=1;maxaveragebitrate=$bitrateBps;stereo=0',
    ];
  }

  @override
  List<Uint8List> buildRtpPayloads(
    Uint8List cleanFrameBytes, {
    int maxPayloadSize = 1200,
    bool isKeyframe = false,
  }) {
    if (cleanFrameBytes.isEmpty) return const [];
    return [Uint8List.fromList(cleanFrameBytes)];
  }

  @override
  Uint8List depacketizePackets(List<RtpPacket> packets) {
    if (packets.isEmpty) return Uint8List(0);
    final out = BytesBuilder(copy: false);
    for (final pkt in packets) {
      out.add(pkt.payload);
    }
    return out.toBytes();
  }
}

/// Factory resolving the polymorphic [RtpPayloadPacketizer] for any [VideoCodec] or audio codec.
class RtpPacketizerFactory {
  static const H264RtpPacketizer _h264 = H264RtpPacketizer();
  static const H265RtpPacketizer _h265 = H265RtpPacketizer();
  static const Av1RtpPacketizer _av1 = Av1RtpPacketizer();
  static const OpusRtpPacketizer _opus = OpusRtpPacketizer();

  static RtpPayloadPacketizer forVideoCodec(VideoCodec codec) {
    switch (codec) {
      case VideoCodec.h264:
        return _h264;
      case VideoCodec.h265:
        return _h265;
      case VideoCodec.av1:
        return _av1;
    }
  }

  static RtpPayloadPacketizer forOpusAudio() => _opus;
}

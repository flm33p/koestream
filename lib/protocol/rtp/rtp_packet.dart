import 'dart:typed_data';

/// Pure Dart implementation of the Real-Time Transport Protocol (RTP) and RTCP
/// binary packet structures as specified in **IETF RFC 3550 Section 5.1 & Section 6.4**.
///
/// Zero external libraries are used; all bit manipulation is performed directly
/// on [ByteData] and [Uint8List] buffers in network byte order (Big-Endian).
///
/// ### RFC 3550 Fixed RTP Header Layout (12 bytes minimum):
/// ```text
///  0                   1                   2                   3
///  0 1 2 3 4 5 6 7 8 9 0 1 2 3 4 5 6 7 8 9 0 1 2 3 4 5 6 7 8 9 0 1
/// +-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
/// |V=2|P|X|  CC   |M|     PT      |       sequence number         |
/// +-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
/// |                           timestamp                           |
/// +-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
/// |           synchronization source (SSRC) identifier            |
/// +=+=+=+=+=+=+=+=+=+=+=+=+=+=+=+=+=+=+=+=+=+=+=+=+=+=+=+=+=+=+=+=+
/// |            contributing source (CSRC) identifiers             |
/// |                             ....                              |
/// +-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
/// ```
class RtpPacket {
  static const int rtpVersion = 2;
  static const int fixedHeaderSize = 12;

  /// Protocol version (always 2 per RFC 3550).
  final int version;

  /// Padding flag (1 bit): if set, packet contains trailing padding octets.
  final bool padding;

  /// Extension flag (1 bit): if set, fixed header is followed by 1 header extension.
  final bool extension;

  /// Marker bit (1 bit): marks significant events such as frame boundaries (end of Access Unit).
  final bool marker;

  /// 7-bit RTP Payload Type (e.g., 96 = H.264, 97 = H.265/HEVC, 98 = AV1, 111 = Opus).
  final int payloadType;

  /// 16-bit monotonically incrementing sequence number (wraps at 65536).
  final int sequenceNumber;

  /// 32-bit sampling instant timestamp (90 kHz clock for video, 48 kHz for Opus audio).
  final int timestamp;

  /// 32-bit Synchronization Source (SSRC) identifier.
  final int ssrc;

  /// Contributing source (CSRC) identifiers (0 to 15 items).
  final List<int> csrcs;

  /// Media payload bytes (NAL unit fragment, OBU aggregation, or Opus frame).
  final Uint8List payload;

  const RtpPacket({
    this.version = rtpVersion,
    this.padding = false,
    this.extension = false,
    required this.marker,
    required this.payloadType,
    required this.sequenceNumber,
    required this.timestamp,
    required this.ssrc,
    this.csrcs = const [],
    required this.payload,
  });

  /// Serializes this [RtpPacket] into a raw binary datagram per RFC 3550 Section 5.1.
  Uint8List toBytes() {
    final cc = csrcs.length.clamp(0, 15);
    final headerLen = fixedHeaderSize + (cc * 4);
    final buffer = Uint8List(headerLen + payload.length);
    final bd = ByteData.sublistView(buffer);

    // Byte 0: V (2 bits) | P (1 bit) | X (1 bit) | CC (4 bits)
    final byte0 = ((version & 0x03) << 6) |
        ((padding ? 1 : 0) << 5) |
        ((extension ? 1 : 0) << 4) |
        (cc & 0x0F);
    bd.setUint8(0, byte0);

    // Byte 1: M (1 bit) | PT (7 bits)
    final byte1 = ((marker ? 1 : 0) << 7) | (payloadType & 0x7F);
    bd.setUint8(1, byte1);

    // Bytes 2..3: Sequence Number (16-bit unsigned big-endian)
    bd.setUint16(2, sequenceNumber & 0xFFFF, Endian.big);

    // Bytes 4..7: Timestamp (32-bit unsigned big-endian)
    bd.setUint32(4, timestamp & 0xFFFFFFFF, Endian.big);

    // Bytes 8..11: SSRC (32-bit unsigned big-endian)
    bd.setUint32(8, ssrc & 0xFFFFFFFF, Endian.big);

    // Optional CSRC list
    for (var i = 0; i < cc; i++) {
      bd.setUint32(fixedHeaderSize + (i * 4), csrcs[i] & 0xFFFFFFFF, Endian.big);
    }

    // Copy payload
    buffer.setRange(headerLen, buffer.length, payload);
    return buffer;
  }

  /// Parses a raw binary buffer into an [RtpPacket] per RFC 3550 Section 5.1.
  /// Throws [FormatException] if the packet is shorter than 12 bytes or version != 2.
  factory RtpPacket.fromBytes(Uint8List bytes) {
    if (bytes.length < fixedHeaderSize) {
      throw FormatException(
        'Invalid RTP packet: length ${bytes.length} < $fixedHeaderSize bytes (RFC 3550)',
      );
    }
    final bd = ByteData.sublistView(bytes);
    final byte0 = bd.getUint8(0);
    final version = (byte0 >> 6) & 0x03;
    if (version != rtpVersion) {
      throw FormatException('Unsupported RTP version: $version (expected 2)');
    }

    final padding = ((byte0 >> 5) & 0x01) == 1;
    final extension = ((byte0 >> 4) & 0x01) == 1;
    final cc = byte0 & 0x0F;

    final byte1 = bd.getUint8(1);
    final marker = ((byte1 >> 7) & 0x01) == 1;
    final payloadType = byte1 & 0x7F;

    final sequenceNumber = bd.getUint16(2, Endian.big);
    final timestamp = bd.getUint32(4, Endian.big);
    final ssrc = bd.getUint32(8, Endian.big);

    var offset = fixedHeaderSize;
    if (bytes.length < offset + (cc * 4)) {
      throw const FormatException('Invalid RTP packet: truncated CSRC list');
    }

    final csrcs = <int>[];
    for (var i = 0; i < cc; i++) {
      csrcs.add(bd.getUint32(offset, Endian.big));
      offset += 4;
    }

    // Skip optional RTP header extension if X=1 (RFC 3550 Section 5.3.1)
    if (extension) {
      if (bytes.length < offset + 4) {
        throw const FormatException('Invalid RTP packet: truncated extension header');
      }
      final extLengthWords = bd.getUint16(offset + 2, Endian.big);
      offset += 4 + (extLengthWords * 4);
      if (bytes.length < offset) {
        throw const FormatException('Invalid RTP packet: truncated extension payload');
      }
    }

    var endOffset = bytes.length;
    if (padding && endOffset > offset) {
      final padCount = bytes[endOffset - 1];
      if (padCount > 0 && offset + padCount <= endOffset) {
        endOffset -= padCount;
      }
    }

    return RtpPacket(
      version: version,
      padding: padding,
      extension: extension,
      marker: marker,
      payloadType: payloadType,
      sequenceNumber: sequenceNumber,
      timestamp: timestamp,
      ssrc: ssrc,
      csrcs: csrcs,
      payload: Uint8List.fromList(bytes.sublist(offset, endOffset)),
    );
  }
}

/// Pure Dart implementation of an RTCP Sender Report (SR, PT=200) per **RFC 3550 Section 6.4.1**.
class RtcpSenderReport {
  static const int packetTypeSr = 200;

  final int senderSsrc;
  final int ntpTimestampMsw;
  final int ntpTimestampLsw;
  final int rtpTimestamp;
  final int senderPacketCount;
  final int senderOctetCount;

  const RtcpSenderReport({
    required this.senderSsrc,
    required this.ntpTimestampMsw,
    required this.ntpTimestampLsw,
    required this.rtpTimestamp,
    required this.senderPacketCount,
    required this.senderOctetCount,
  });

  /// Builds the 28-byte RTCP Sender Report header + sender info block.
  Uint8List toBytes() {
    final buffer = Uint8List(28);
    final bd = ByteData.sublistView(buffer);
    // V=2, P=0, RC=0
    bd.setUint8(0, 0x80);
    bd.setUint8(1, packetTypeSr);
    // Length in 32-bit words minus one: (28 / 4) - 1 = 6
    bd.setUint16(2, 6, Endian.big);
    bd.setUint32(4, senderSsrc & 0xFFFFFFFF, Endian.big);
    bd.setUint32(8, ntpTimestampMsw & 0xFFFFFFFF, Endian.big);
    bd.setUint32(12, ntpTimestampLsw & 0xFFFFFFFF, Endian.big);
    bd.setUint32(16, rtpTimestamp & 0xFFFFFFFF, Endian.big);
    bd.setUint32(20, senderPacketCount & 0xFFFFFFFF, Endian.big);
    bd.setUint32(24, senderOctetCount & 0xFFFFFFFF, Endian.big);
    return buffer;
  }

  factory RtcpSenderReport.fromBytes(Uint8List bytes) {
    if (bytes.length < 28) {
      throw const FormatException('RTCP Sender Report requires at least 28 bytes');
    }
    final bd = ByteData.sublistView(bytes);
    final pt = bd.getUint8(1);
    if (pt != packetTypeSr) {
      throw FormatException('Unexpected RTCP packet type: $pt (expected 200)');
    }
    return RtcpSenderReport(
      senderSsrc: bd.getUint32(4, Endian.big),
      ntpTimestampMsw: bd.getUint32(8, Endian.big),
      ntpTimestampLsw: bd.getUint32(12, Endian.big),
      rtpTimestamp: bd.getUint32(16, Endian.big),
      senderPacketCount: bd.getUint32(20, Endian.big),
      senderOctetCount: bd.getUint32(24, Endian.big),
    );
  }
}

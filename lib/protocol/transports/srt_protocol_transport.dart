import 'dart:convert';
import 'dart:typed_data';
import '../models.dart';
import '../streaming_engine.dart';
import 'base_protocol_transport.dart';

/// SRT Control Packet Types per **IETF Draft `draft-sharabayko-srt` Section 3.2 (Table 1)**.
enum SrtControlType {
  handshake(0x0000),
  keepAlive(0x0001),
  ack(0x0002),
  nak(0x0003),
  congestionWarning(0x0004),
  shutdown(0x0005),
  ackAck(0x0006),
  dropReq(0x0007),
  peerError(0x0008);

  final int code;
  const SrtControlType(this.code);

  static SrtControlType fromCode(int code) {
    return SrtControlType.values.firstWhere(
      (c) => c.code == code,
      orElse: () => SrtControlType.keepAlive,
    );
  }
}

/// Pure Dart binary structure for an **SRT Data Packet** (`F=0`) per
/// **`draft-sharabayko-srt` Section 3.1 (Figure 3)**:
/// ```text
///  0                   1                   2                   3
///  0 1 2 3 4 5 6 7 8 9 0 1 2 3 4 5 6 7 8 9 0 1 2 3 4 5 6 7 8 9 0 1
/// +-+-+-+-+-+-+-+-+-+-+-+-+-+- SRT Header +-+-+-+-+-+-+-+-+-+-+-+-+
/// |0|                    Packet Sequence Number                   |
/// +-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
/// |P P|O|K K|R|               Message Number                      |
/// +-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
/// |                           Timestamp                           |
/// +-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
/// |                     Destination Socket ID                     |
/// +-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
/// ```
class SrtDataPacket {
  static const int headerSize = 16;

  /// 31-bit sequential packet number.
  final int packetSequenceNumber;

  /// 2-bit Packet Position flag (`0b10` first, `0b00` middle, `0b01` last, `0b11` single packet).
  final int packetPosition;

  /// 1-bit Order flag (`1` if in-order delivery is required).
  final bool inOrder;

  /// 2-bit Key-based Encryption flag (`00` unencrypted, `01` Even Key, `10` Odd Key).
  final int encryptionKeyFlag;

  /// 1-bit Retransmitted Packet flag (`1` when resent via ARQ NAK).
  final bool retransmitted;

  /// 26-bit Message Number.
  final int messageNumber;

  /// 32-bit microsecond timestamp relative to SRT socket creation.
  final int timestampUs;

  /// 32-bit destination SRT socket ID.
  final int destinationSocketId;

  /// Encrypted or clear MPEG-TS / codec payload.
  final Uint8List payload;

  const SrtDataPacket({
    required this.packetSequenceNumber,
    this.packetPosition = 0x03, // Single packet by default (11b)
    this.inOrder = false,
    this.encryptionKeyFlag = 0x01, // Even AES key encrypted by default
    this.retransmitted = false,
    required this.messageNumber,
    required this.timestampUs,
    required this.destinationSocketId,
    required this.payload,
  });

  Uint8List toBytes() {
    final buffer = Uint8List(headerSize + payload.length);
    final bd = ByteData.sublistView(buffer);

    // Word 0: F=0 (1 bit) | Packet Sequence Number (31 bits)
    final word0 = packetSequenceNumber & 0x7FFFFFFF;
    bd.setUint32(0, word0, Endian.big);

    // Word 1: PP (2b) | O (1b) | KK (2b) | R (1b) | Message Number (26b)
    final flags6Bits = ((packetPosition & 0x03) << 4) |
        ((inOrder ? 1 : 0) << 3) |
        ((encryptionKeyFlag & 0x03) << 1) |
        (retransmitted ? 1 : 0);
    final word1 = (flags6Bits << 26) | (messageNumber & 0x03FFFFFF);
    bd.setUint32(4, word1, Endian.big);

    // Word 2: Timestamp (32 bits)
    bd.setUint32(8, timestampUs & 0xFFFFFFFF, Endian.big);

    // Word 3: Destination Socket ID (32 bits)
    bd.setUint32(12, destinationSocketId & 0xFFFFFFFF, Endian.big);

    buffer.setRange(headerSize, buffer.length, payload);
    return buffer;
  }

  factory SrtDataPacket.fromBytes(Uint8List bytes) {
    if (bytes.length < headerSize) {
      throw const FormatException('SRT Data Packet requires at least 16 bytes');
    }
    final bd = ByteData.sublistView(bytes);
    final word0 = bd.getUint32(0, Endian.big);
    if ((word0 & 0x80000000) != 0) {
      throw const FormatException('Expected SRT Data Packet (F=0), got Control Packet (F=1)');
    }
    final seq = word0 & 0x7FFFFFFF;

    final word1 = bd.getUint32(4, Endian.big);
    final flags = (word1 >> 26) & 0x3F;
    final pp = (flags >> 4) & 0x03;
    final inOrder = ((flags >> 3) & 0x01) == 1;
    final kk = (flags >> 1) & 0x03;
    final rexmit = (flags & 0x01) == 1;
    final msgNo = word1 & 0x03FFFFFF;

    final timestamp = bd.getUint32(8, Endian.big);
    final destSockId = bd.getUint32(12, Endian.big);

    return SrtDataPacket(
      packetSequenceNumber: seq,
      packetPosition: pp,
      inOrder: inOrder,
      encryptionKeyFlag: kk,
      retransmitted: rexmit,
      messageNumber: msgNo,
      timestampUs: timestamp,
      destinationSocketId: destSockId,
      payload: Uint8List.fromList(bytes.sublist(headerSize)),
    );
  }
}

/// Pure Dart binary structure for an **SRT Control Packet** (`F=1`) per
/// **`draft-sharabayko-srt` Section 3.2 (Figure 4)**.
class SrtControlPacket {
  static const int headerSize = 16;

  final SrtControlType controlType;
  final int subtype;
  final int typeSpecificInfo;
  final int timestampUs;
  final int destinationSocketId;
  final Uint8List controlInfoField;

  const SrtControlPacket({
    required this.controlType,
    this.subtype = 0,
    this.typeSpecificInfo = 0,
    required this.timestampUs,
    required this.destinationSocketId,
    required this.controlInfoField,
  });

  Uint8List toBytes() {
    final buffer = Uint8List(headerSize + controlInfoField.length);
    final bd = ByteData.sublistView(buffer);

    // Word 0: F=1 (1 bit) | Control Type (15 bits) | Subtype (16 bits)
    final word0 = 0x80000000 |
        ((controlType.code & 0x7FFF) << 16) |
        (subtype & 0xFFFF);
    bd.setUint32(0, word0, Endian.big);

    // Word 1: Type-specific Information (32 bits)
    bd.setUint32(4, typeSpecificInfo & 0xFFFFFFFF, Endian.big);

    // Word 2: Timestamp (32 bits)
    bd.setUint32(8, timestampUs & 0xFFFFFFFF, Endian.big);

    // Word 3: Destination Socket ID (32 bits)
    bd.setUint32(12, destinationSocketId & 0xFFFFFFFF, Endian.big);

    buffer.setRange(headerSize, buffer.length, controlInfoField);
    return buffer;
  }

  factory SrtControlPacket.fromBytes(Uint8List bytes) {
    if (bytes.length < headerSize) {
      throw const FormatException('SRT Control Packet requires at least 16 bytes');
    }
    final bd = ByteData.sublistView(bytes);
    final word0 = bd.getUint32(0, Endian.big);
    if ((word0 & 0x80000000) == 0) {
      throw const FormatException('Expected SRT Control Packet (F=1), got Data Packet (F=0)');
    }
    final typeCode = (word0 >> 16) & 0x7FFF;
    final subtype = word0 & 0xFFFF;
    final typeInfo = bd.getUint32(4, Endian.big);
    final timestamp = bd.getUint32(8, Endian.big);
    final destSockId = bd.getUint32(12, Endian.big);

    return SrtControlPacket(
      controlType: SrtControlType.fromCode(typeCode),
      subtype: subtype,
      typeSpecificInfo: typeInfo,
      timestampUs: timestamp,
      destinationSocketId: destSockId,
      controlInfoField: Uint8List.fromList(bytes.sublist(headerSize)),
    );
  }
}

/// Pure Dart implementation of the **SRT (Secure Reliable Transport)** protocol
/// per **IETF Draft `draft-sharabayko-srt`**.
///
/// Provides broadcast-grade UDP packet framing, ARQ NAK loss reporting structures,
/// and direct OBS Studio ingest URI formatting (`srt://IP:port?mode=caller&latency=80000`).
class SrtProtocolTransport extends ProtocolTransport {
  const SrtProtocolTransport();

  @override
  StreamingProtocol get protocol => StreamingProtocol.srt;

  @override
  String get protocolVersion => 'SRT/1.5 (RFC Draft)';

  @override
  String get rfcSpecification => 'draft-sharabayko-srt';

  @override
  double get transportBitrateOverheadFactor => 1.2;

  @override
  String buildStreamUrl(
    String hostIp, {
    required int port,
    required StreamSettings settings,
    String? sessionToken,
  }) {
    if (settings.audioOnly) {
      final tokenSuffix =
          (sessionToken != null && sessionToken.isNotEmpty) ? '?token=$sessionToken' : '';
      return 'koestream://$hostIp:$port/audio/${settings.audioCodec}$tokenSuffix';
    }
    return 'srt://$hostIp:$port?mode=caller&latency=80000';
  }

  /// Builds an SRT Handshake Control Packet (`ControlType = 0x0000`, `draft-sharabayko-srt` Section 3.2.1).
  SrtControlPacket buildHandshakePacket({
    required int timestampUs,
    required int peerSocketId,
    int srtVersion = 5,
    int encryptionField = 4, // 4 = AES-256
    int synCookie = 0x4B4F4553,
  }) {
    final cif = Uint8List(48);
    final bd = ByteData.sublistView(cif);
    bd.setUint32(0, srtVersion, Endian.big);
    bd.setUint16(4, encryptionField, Endian.big);
    bd.setUint16(6, 2, Endian.big); // Extension field
    bd.setUint32(8, 1, Endian.big); // Initial packet sequence number
    bd.setUint32(12, 1500, Endian.big); // MTU size
    bd.setUint32(16, 8192, Endian.big); // Flight flag size
    bd.setUint32(20, 1, Endian.big); // Handshake Type: Induction (1) / Conclusion (-1)
    bd.setUint32(24, peerSocketId, Endian.big);
    bd.setUint32(28, synCookie, Endian.big);

    return SrtControlPacket(
      controlType: SrtControlType.handshake,
      timestampUs: timestampUs,
      destinationSocketId: peerSocketId,
      controlInfoField: cif,
    );
  }

  /// Builds an SRT ARQ NAK (Loss Report) Control Packet per **`draft-sharabayko-srt` Section 3.2.5**.
  SrtControlPacket buildNakLossReport({
    required int timestampUs,
    required int destinationSocketId,
    required List<int> lostSequenceNumbers,
  }) {
    final cif = Uint8List(lostSequenceNumbers.length * 4);
    final bd = ByteData.sublistView(cif);
    for (var i = 0; i < lostSequenceNumbers.length; i++) {
      bd.setUint32(i * 4, lostSequenceNumbers[i] & 0x7FFFFFFF, Endian.big);
    }
    return SrtControlPacket(
      controlType: SrtControlType.nak,
      timestampUs: timestampUs,
      destinationSocketId: destinationSocketId,
      controlInfoField: cif,
    );
  }

  @override
  Future<void> handleSignalingMessage(
    MobileStreamSession session,
    Map<String, dynamic> message, {
    required void Function() onTelemetryUpdated,
  }) async {
    final type = message['type']?.toString();
    if (type == 'welcome' || type == 'settings_update') {
      final hs = buildHandshakePacket(
        timestampUs: DateTime.now().microsecondsSinceEpoch & 0xFFFFFFFF,
        peerSocketId: session.device.port,
      );
      try {
        session.webSocket?.add(
          json.encode({
            'type': 'srt_control',
            'hex': hs.toBytes().map((b) => b.toRadixString(16).padLeft(2, '0')).join(),
          }),
        );
      } catch (_) {}
    }

    // Delegate to parent ProtocolTransport so live hardware video + audio tracks attach seamlessly
    await super.handleSignalingMessage(
      session,
      message,
      onTelemetryUpdated: onTelemetryUpdated,
    );
  }
}

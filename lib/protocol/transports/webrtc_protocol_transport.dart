import '../models.dart';
import 'base_protocol_transport.dart';

/// Object-Oriented **WebRTC (`DTLS-SRTP`)** transport implementation.
///
/// Inherits the hardware-accelerated RTP video/audio track negotiation from
/// [ProtocolTransport] and configures WebRTC 1.0 (`RFC 8825` + `RFC 8866`)
/// session metadata and URI formatting.
class WebRtcProtocolTransport extends ProtocolTransport {
  const WebRtcProtocolTransport();

  @override
  StreamingProtocol get protocol => StreamingProtocol.webrtc;

  @override
  String get protocolVersion => 'WebRTC 1.0 (DTLS-SRTP)';

  @override
  String get rfcSpecification => 'RFC 8825 + RFC 8866 (SDP) + RFC 3550 (RTP)';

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
      return 'koestream://$hostIp:$port/audio/${settings.audioCodec}$tokenSuffix';
    }
    return 'koestream://$hostIp:$port/${protocol.id}/${settings.videoCodec.id}$tokenSuffix';
  }
}

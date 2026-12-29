import '../models.dart';
import 'base_protocol_transport.dart';
import 'rtsp2_protocol_transport.dart';
import 'srt_protocol_transport.dart';
import 'webrtc_protocol_transport.dart';

/// Factory that instantiates or resolves the polymorphic [ProtocolTransport]
/// corresponding to a [StreamingProtocol].
class ProtocolTransportFactory {
  static const WebRtcProtocolTransport _webrtc = WebRtcProtocolTransport();
  static const SrtProtocolTransport _srt = SrtProtocolTransport();

  /// Returns a [ProtocolTransport] implementation for [protocol].
  static ProtocolTransport create(StreamingProtocol protocol) {
    switch (protocol) {
      case StreamingProtocol.webrtc:
        return _webrtc;
      case StreamingProtocol.rtsp:
        return Rtsp2ProtocolTransport();
      case StreamingProtocol.srt:
        return _srt;
    }
  }
}

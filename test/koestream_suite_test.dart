import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:koestream/core/i18n/app_localizations.dart';
import 'package:koestream/desktop/services/virtual_audio_service.dart';
import 'package:koestream/desktop/services/virtual_cam_service.dart';
import 'package:koestream/protocol/crypto_pairing_service.dart';
import 'package:koestream/protocol/discovery_service.dart';
import 'package:koestream/protocol/file_transfer_service.dart';
import 'package:koestream/protocol/models.dart';
import 'package:koestream/protocol/rtp/rtp_packet.dart';
import 'package:koestream/protocol/rtp/rtp_payload_packetizer.dart';
import 'package:koestream/protocol/streaming_engine.dart';
import 'package:koestream/protocol/transports/protocol_transport_factory.dart';
import 'package:koestream/protocol/transports/rtsp2_protocol_transport.dart';
import 'package:koestream/protocol/transports/srt_protocol_transport.dart';
import 'package:koestream/protocol/transports/webrtc_protocol_transport.dart';

void main() {
  group('KoeStream i18n Extensibility Tests', () {
    test('English and Spanish locale dictionaries have identical keys', () {
      final enMap = json.decode(
        File('lib/core/i18n/locales/en.json').readAsStringSync(),
      ) as Map<String, dynamic>;
      final esMap = json.decode(
        File('lib/core/i18n/locales/es.json').readAsStringSync(),
      ) as Map<String, dynamic>;

      expect(enMap.keys.toSet(), equals(esMap.keys.toSet()));
      final enLoc = AppLocalizations.fromMap(const Locale('en'), enMap);
      final esLoc = AppLocalizations.fromMap(const Locale('es'), esMap);
      expect(enLoc.tr('server_start'), equals('Start Server'));
      expect(esLoc.tr('server_start'), equals('Abrir Servidor'));
      expect(esLoc.tr('mode_audio_only'), equals('Solo Audio'));
    });
  });

  group('KoeStream Zero-Trust ECDH & ChaCha20-Poly1305 E2EE Tests', () {
    test('X25519 mutual pairing derives matching SAS and encrypts/decrypts frames',
        () async {
      final androidServer = CryptoPairingService();
      final desktopClient = CryptoPairingService();
      await androidServer.initializeIdentity();
      await desktopClient.initializeIdentity();

      final androidPub = await androidServer.getPublicKeyHex();
      final desktopPub = await desktopClient.getPublicKeyHex();

      final sasAndroid = await androidServer.computeSixDigitSas(desktopPub);
      final sasDesktop = await desktopClient.computeSixDigitSas(androidPub);
      expect(sasAndroid, equals(sasDesktop));

      await androidServer.pairAndTrustPeer(
        peerId: 'pc-studio',
        computerName: 'Workstation',
        remotePublicKeyHex: desktopPub,
      );
      await desktopClient.pairAndTrustPeer(
        peerId: 'android-phone',
        computerName: 'Pixel 9',
        remotePublicKeyHex: androidPub,
      );

      final challenge = androidServer.generateChallengeNonce();
      final validSig = await desktopClient.signChallenge(
        peerId: 'android-phone',
        challengeHex: challenge,
      );
      final isAuthorized = await androidServer.verifyChallengeResponse(
        peerId: 'pc-studio',
        challengeHex: challenge,
        signatureHex: validSig,
      );
      expect(isAuthorized, isTrue);

      final isRogueAuthorized = await androidServer.verifyChallengeResponse(
        peerId: 'rogue-laptop',
        challengeHex: challenge,
        signatureHex: validSig,
      );
      expect(isRogueAuthorized, isFalse);

      final rawNalFrame =
          Uint8List.fromList([0, 0, 0, 1, 0x67, 0x42, 0x00, 0x1F]);
      final encrypted = await androidServer.encryptMediaFrame(
        peerId: 'pc-studio',
        frameType: 1,
        sequenceNumber: 42,
        payload: rawNalFrame,
      );
      final decrypted = await desktopClient.decryptMediaFrame(
        peerId: 'android-phone',
        encryptedPacket: encrypted,
      );
      expect(decrypted, equals(rawNalFrame));
    });
  });

  group('KoeStream Protocol, Audio-Only & Live Server Connection Tests', () {
    test('QR pairing URI round-trip preserves public key and local IPs', () {
      const payload = QrPairingPayload(
        pcPeerId: 'pc-main',
        pcName: 'Racki-PC',
        localIps: ['192.168.1.40', '10.0.0.5'],
        signalingPort: 8767,
        publicKeyHex: '0123456789abcdef',
        otpToken: 'otp123456',
      );
      final uri = payload.toQrUri();
      final parsed = QrPairingPayload.tryParse(uri);
      expect(parsed, isNotNull);
      expect(parsed!.pcPeerId, equals('pc-main'));
      expect(parsed.localIps, contains('192.168.1.40'));
      expect(parsed.publicKeyHex, equals('0123456789abcdef'));
    });

    test('Presets configure expected protocol, resolution, and Audio-Only mode', () {
      final callSettings = StreamSettings.fromPreset(ScenarioPreset.videoCall);
      expect(callSettings.protocol, equals(StreamingProtocol.webrtc));
      expect(callSettings.resolution, equals('1280x720'));
      expect(callSettings.audioOnly, isFalse);

      final obsSettings =
          StreamSettings.fromPreset(ScenarioPreset.obsBroadcast);
      expect(obsSettings.protocol, equals(StreamingProtocol.srt));
      expect(obsSettings.fps, equals(30));
      expect(obsSettings.audioOnly, isFalse);

      final ecoSettings =
          StreamSettings.fromPreset(ScenarioPreset.batterySaver);
      expect(ecoSettings.protocol, equals(StreamingProtocol.rtsp));
      expect(ecoSettings.fps, equals(30));
      expect(ecoSettings.resolution, equals('960x540'));

      final audioOnlySettings =
          StreamSettings.fromPreset(ScenarioPreset.audioOnly);
      expect(audioOnlySettings.audioOnly, isTrue);
      expect(audioOnlySettings.micEnabled, isTrue);
      expect(audioOnlySettings.videoBitrateBps, equals(0));
      expect(
        audioOnlySettings.buildExternalStreamUrl('192.168.1.50'),
        contains('/audio/opus'),
      );
    });

    test(
        'Mobile Server HTTP/WebSocket listener enforces QR pairing code, single active device connection, and syncs live Audio-Only/E2EE',
        () async {
      const testPort = 18765;
      final mobileCrypto = CryptoPairingService();
      final desktopCrypto = CryptoPairingService();
      await mobileCrypto.initializeIdentity();
      await desktopCrypto.initializeIdentity();

      final mobileDiscovery = DiscoveryService();
      final desktopDiscovery = DiscoveryService();
      final engine = StreamingEngine(cryptoService: desktopCrypto);

      final initialSettings = StreamSettings.fromPreset(
        ScenarioPreset.videoCall,
        port: testPort,
      );

      await mobileDiscovery.startServerBeacon(
        deviceId: 'android-test-1',
        displayName: 'Pixel Test 1',
        settings: initialSettings,
        publicKeyHex: await mobileCrypto.getPublicKeyHex(),
        cryptoService: mobileCrypto,
      );

      // Desktop probes localhost:testPort
      final discovered = await desktopDiscovery.probeSingleEndpoint(
        '127.0.0.1',
        testPort,
      );
      expect(discovered, isNotNull);
      expect(discovered!.displayName, equals('Pixel Test 1'));
      expect(discovered.requireMutualPairing, isTrue);

      // Unpaired connection to Mobile should be rejected with pairing_required
      final unpairedConnect = await engine.connectToServer(
        device: discovered,
        settings: discovered.serverSettings,
        localPeerId: 'pc-workstation',
      );
      expect(unpairedConnect, isFalse);
      expect(engine.lastConnectError, equals('pairing_required'));

      // Simulate Phone authorizing with ONLY the 6-digit PIN code (without camera/QR)
      final pinCode = desktopCrypto.generateQrPairingCode();
      mobileDiscovery.authorizePairingCode(pinCode);
      expect(mobileCrypto.isQrPairingCodeValid(pinCode), isTrue);

      // Desktop connects to Mobile using the 6-digit pairing code
      final connected = await engine.connectToServer(
        device: discovered,
        settings: discovered.serverSettings,
        localPeerId: 'pc-workstation',
        pairingCode: pinCode,
      );
      expect(connected, isTrue);
      expect(engine.state, equals(StreamConnectionState.streamingLive));
      expect(engine.sessions.length, equals(1));

      // Mobile switches to Audio-Only preset and disables E2EE; verify Desktop receives update
      final updatedMobileSettings = StreamSettings.fromPreset(
        ScenarioPreset.audioOnly,
        port: testPort,
        encryptStreamE2E: false,
      );
      mobileDiscovery.updateServerSettings(updatedMobileSettings);

      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(engine.settings.audioOnly, isTrue);
      expect(engine.settings.encryptStreamE2E, isFalse);

      engine.dispose();
      mobileDiscovery.dispose();
      desktopDiscovery.dispose();
    });

    test(
        'PC triggers auto-pairing popup on Mobile and Mobile authorizes reverse PIN connection',
        () async {
      const testPort = 18766;
      const signalingPort = 18767;
      final mobileCrypto = CryptoPairingService();
      final desktopCrypto = CryptoPairingService();
      await mobileCrypto.initializeIdentity();
      await desktopCrypto.initializeIdentity();

      final mobileDiscovery = DiscoveryService();
      final desktopDiscovery = DiscoveryService();

      final initialSettings = StreamSettings.fromPreset(
        ScenarioPreset.videoCall,
        port: testPort,
      );

      await mobileDiscovery.startServerBeacon(
        deviceId: 'mobile-auto-pair-1',
        displayName: 'Pixel Auto Pair',
        settings: initialSettings,
        publicKeyHex: await mobileCrypto.getPublicKeyHex(),
        cryptoService: mobileCrypto,
      );

      // Listen for incoming pairing request on mobile
      IncomingPairingRequest? receivedReq;
      final sub = mobileDiscovery.onPairingRequest.listen((req) {
        receivedReq = req;
      });

      // Desktop starts listening for reverse pairing on signaling port
      DiscoveredDevice? reversePairedDevice;
      String? reverseOtp;
      desktopDiscovery.onDesktopQrPaired = (dev, otp) async {
        reversePairedDevice = dev;
        reverseOtp = otp;
      };
      await desktopDiscovery.startDesktopDiscovery(
        targetServerPort: testPort,
        desktopSignalingPort: signalingPort,
      );

      final dev = await desktopDiscovery.probeSingleEndpoint(
        '127.0.0.1',
        testPort,
      );
      expect(dev, isNotNull);

      // Desktop sends pairing request notification to phone
      final sentOk = await desktopDiscovery.sendPairingRequestToDevice(
        dev!,
        localPeerId: 'pc-workstation-99',
        localComputerName: 'Studio-PC',
        localPublicKeyHex: await desktopCrypto.getPublicKeyHex(),
        signalingPort: signalingPort,
      );
      expect(sentOk, isTrue);

      // Mobile automatically receives the incoming pairing request
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(receivedReq, isNotNull);
      expect(receivedReq!.computerName, equals('Studio-PC'));
      expect(receivedReq!.peerId, equals('pc-workstation-99'));

      // Phone user enters the 6-digit PIN and sends reverse authorization to PC
      final testPin = desktopCrypto.generateQrPairingCode();
      final authOk = await mobileDiscovery.sendReversePinAuthorization(
        remoteIp: '127.0.0.1',
        signalingPort: signalingPort,
        pinCode: testPin,
        mobileDeviceId: 'mobile-auto-pair-1',
        mobileDisplayName: 'Pixel Auto Pair',
        mobileHostIp: '127.0.0.1',
        mobilePublicKeyHex: await mobileCrypto.getPublicKeyHex(),
        mobileSettings: initialSettings,
      );
      expect(authOk, isTrue);

      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(reversePairedDevice, isNotNull);
      expect(reverseOtp, equals(testPin));

      // Verify regression fix: Subsequent pairing requests must NOT be blocked
      // on mobile even if the peer was previously trusted or connected.
      receivedReq = null;
      final reSentOk = await desktopDiscovery.sendPairingRequestToDevice(
        dev,
        localPeerId: 'pc-workstation-99',
        localComputerName: 'Studio-PC',
        localPublicKeyHex: await desktopCrypto.getPublicKeyHex(),
        signalingPort: signalingPort,
      );
      expect(reSentOk, isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(receivedReq, isNotNull);
      expect(receivedReq!.peerId, equals('pc-workstation-99'));

      await sub.cancel();
      mobileDiscovery.dispose();
      desktopDiscovery.dispose();
    });
  });

  group('KoeStream OOP Protocol Hierarchy & Native IETF RFC Tests', () {
    test('ProtocolTransportFactory resolves polymorphic WebRTC, RTSP 2.0, and SRT transports', () {
      expect(StreamingProtocol.values.length, equals(3));

      final webrtc = ProtocolTransportFactory.create(StreamingProtocol.webrtc);
      final rtsp2 = ProtocolTransportFactory.create(StreamingProtocol.rtsp);
      final srt = ProtocolTransportFactory.create(StreamingProtocol.srt);

      expect(webrtc, isA<WebRtcProtocolTransport>());
      expect(rtsp2, isA<Rtsp2ProtocolTransport>());
      expect(srt, isA<SrtProtocolTransport>());
      expect(rtsp2.protocolVersion, equals('RTSP/2.0'));

      // Verify bitrate efficiency scaling across H.264, H.265 (HEVC), and AV1
      final bpsH264 = webrtc.calculateRecommendedBitrate(
        width: 1920,
        height: 1080,
        fps: 30,
        videoCodec: VideoCodec.h264,
      );
      final bpsH265 = webrtc.calculateRecommendedBitrate(
        width: 1920,
        height: 1080,
        fps: 30,
        videoCodec: VideoCodec.h265,
      );
      final bpsAv1 = webrtc.calculateRecommendedBitrate(
        width: 1920,
        height: 1080,
        fps: 30,
        videoCodec: VideoCodec.av1,
      );
      expect(bpsH265, lessThan(bpsH264));
      expect(bpsAv1, lessThan(bpsH265));
    });

    test('RTSP 2.0 (RFC 7826) state machine, SDP (RFC 8866), and Interleaved RTP framing', () {
      final rtsp = Rtsp2ProtocolTransport();
      const settings = StreamSettings(
        protocol: StreamingProtocol.rtsp,
        videoCodec: VideoCodec.h265,
        resolution: '1920x1080',
        fps: 60,
      );

      // 1. OPTIONS
      final optReq = Rtsp2Request.parse(
        'OPTIONS rtsp://192.168.1.50:8765/live RTSP/2.0\r\nCSeq: 1\r\n\r\n',
      );
      final optResp = rtsp.processRtsp2Request(
        optReq,
        serverIp: '192.168.1.50',
        settings: settings,
      );
      expect(optResp.statusCode, equals(200));
      expect(optResp.headers['Public'], contains('SETUP'));

      // 2. DESCRIBE (verifies RFC 8866 SDP with H.265 / RFC 7798 + Opus / RFC 7587)
      final descReq = Rtsp2Request.parse(
        'DESCRIBE rtsp://192.168.1.50:8765/live RTSP/2.0\r\nCSeq: 2\r\nAccept: application/sdp\r\n\r\n',
      );
      final descResp = rtsp.processRtsp2Request(
        descReq,
        serverIp: '192.168.1.50',
        settings: settings,
      );
      expect(descResp.statusCode, equals(200));
      expect(descResp.body, contains('a=rtpmap:97 H265/90000'));
      expect(descResp.body, contains('a=rtpmap:111 opus/48000/2'));

      // 3. SETUP -> Ready state
      final setupReq = Rtsp2Request.parse(
        'SETUP rtsp://192.168.1.50:8765/live/trackID=0 RTSP/2.0\r\nCSeq: 3\r\nTransport: RTP/AVP/TCP;unicast;interleaved=0-1\r\n\r\n',
      );
      final setupResp = rtsp.processRtsp2Request(
        setupReq,
        serverIp: '192.168.1.50',
        settings: settings,
      );
      expect(setupResp.statusCode, equals(200));
      expect(rtsp.sessionState, equals(Rtsp2SessionState.ready));
      final sessionId = setupResp.sessionId!;

      // 4. PLAY -> Playing state
      final playReq = Rtsp2Request.parse(
        'PLAY rtsp://192.168.1.50:8765/live RTSP/2.0\r\nCSeq: 4\r\nSession: $sessionId\r\n\r\n',
      );
      final playResp = rtsp.processRtsp2Request(
        playReq,
        serverIp: '192.168.1.50',
        settings: settings,
      );
      expect(playResp.statusCode, equals(200));
      expect(rtsp.sessionState, equals(Rtsp2SessionState.playing));

      // 5. Interleaved RTP Binary Frame ($ + channel + length + RTP packet)
      final sampleRtp = RtpPacket(
        marker: true,
        payloadType: 97,
        sequenceNumber: 42,
        timestamp: 90000,
        ssrc: 0x12345678,
        payload: Uint8List.fromList([0x40, 0x01, 0xAA, 0xBB]),
      );
      final interleaved = rtsp.packInterleavedRtpFrame(
        channel: 0,
        rtpPacket: sampleRtp,
      );
      expect(interleaved[0], equals(0x24)); // '$'
      final (unpackedChannel, unpackedRtp) =
          rtsp.unpackInterleavedRtpFrame(interleaved);
      expect(unpackedChannel, equals(0));
      expect(unpackedRtp.sequenceNumber, equals(42));
      expect(unpackedRtp.ssrc, equals(0x12345678));
      expect(unpackedRtp.payload, equals(sampleRtp.payload));

      // 6. TEARDOWN -> Init state
      final tearReq = Rtsp2Request.parse(
        'TEARDOWN rtsp://192.168.1.50:8765/live RTSP/2.0\r\nCSeq: 5\r\nSession: $sessionId\r\n\r\n',
      );
      final tearResp = rtsp.processRtsp2Request(
        tearReq,
        serverIp: '192.168.1.50',
        settings: settings,
      );
      expect(tearResp.statusCode, equals(200));
      expect(rtsp.sessionState, equals(Rtsp2SessionState.init));
    });

    test('RTP Payload Packetizers: H.264 (RFC 6184), H.265 (RFC 7798), AV1, and Opus (RFC 7587) round-trip', () {
      // 1. H.264 FU-A multi-packet fragmentation & reassembly (RFC 6184)
      final h264 = RtpPacketizerFactory.forVideoCodec(VideoCodec.h264);
      final largeH264Nalu = Uint8List.fromList([
        0x00, 0x00, 0x00, 0x01, // Annex-B start code
        0x65, // IDR Keyframe NAL header (F=0, NRI=3, Type=5)
        ...List<int>.generate(2800, (i) => i & 0xFF),
      ]);
      final h264Packets = h264.packetizeFrame(
        frameBytes: largeH264Nalu,
        rtpTimestamp: 180000,
        ssrc: 1001,
        startSequenceNumber: 10,
        maxPayloadSize: 1000,
      );
      expect(h264Packets.length, equals(3));
      expect(h264Packets.first.marker, isFalse);
      expect(h264Packets.last.marker, isTrue);
      final reassembledH264 = h264.depacketizePackets(h264Packets);
      expect(reassembledH264, equals(largeH264Nalu));

      // 2. H.265 / HEVC FU (Type=49) multi-packet fragmentation & reassembly (RFC 7798)
      final h265 = RtpPacketizerFactory.forVideoCodec(VideoCodec.h265);
      final largeHevcNalu = Uint8List.fromList([
        0, 0, 0, 1, 0x26, 0x01, // 4-byte Annex-B start code + 2-byte HEVC NAL header (IDR_W_RADL Type=19, LayerId=0, TID=1)
        ...List<int>.generate(2500, (i) => (i * 3) & 0xFF),
      ]);
      final h265Packets = h265.packetizeFrame(
        frameBytes: largeHevcNalu,
        rtpTimestamp: 270000,
        ssrc: 1002,
        startSequenceNumber: 50,
        maxPayloadSize: 1000,
      );
      expect(h265Packets.length, equals(3));
      final reassembledH265 = h265.depacketizePackets(h265Packets);
      expect(reassembledH265, equals(largeHevcNalu));

      // 3. AV1 OBU Aggregation & Fragmentation (IETF AVTCORE AV1-RTP)
      final av1 = RtpPacketizerFactory.forVideoCodec(VideoCodec.av1);
      final largeAv1Obu = Uint8List.fromList(
        List<int>.generate(2400, (i) => (i + 7) & 0xFF),
      );
      final av1Packets = av1.packetizeFrame(
        frameBytes: largeAv1Obu,
        rtpTimestamp: 360000,
        ssrc: 1003,
        startSequenceNumber: 90,
        maxPayloadSize: 1000,
        isKeyframe: true,
      );
      expect(av1Packets.length, equals(3));
      // First packet: Z=0, Y=1, N=1 (keyframe)
      expect((av1Packets.first.payload[0] >> 7) & 1, equals(0));
      expect((av1Packets.first.payload[0] >> 6) & 1, equals(1));
      expect((av1Packets.first.payload[0] >> 3) & 1, equals(1));
      // Last packet: Z=1, Y=0
      expect((av1Packets.last.payload[0] >> 7) & 1, equals(1));
      expect((av1Packets.last.payload[0] >> 6) & 1, equals(0));
      final reassembledAv1 = av1.depacketizePackets(av1Packets);
      expect(reassembledAv1, equals(largeAv1Obu));
    });

    test('SRT Protocol (draft-sharabayko-srt) Data (F=0) and Control (F=1) binary framing', () {
      const srt = SrtProtocolTransport();
      final handshake = srt.buildHandshakePacket(
        timestampUs: 5000,
        peerSocketId: 0x0A0B0C0D,
      );
      final hsBytes = handshake.toBytes();
      final parsedHs = SrtControlPacket.fromBytes(hsBytes);
      expect(parsedHs.controlType, equals(SrtControlType.handshake));
      expect(parsedHs.destinationSocketId, equals(0x0A0B0C0D));

      final dataPkt = SrtDataPacket(
        packetSequenceNumber: 12345,
        messageNumber: 77,
        timestampUs: 9500,
        destinationSocketId: 0x0A0B0C0D,
        payload: Uint8List.fromList([0x47, 0x40, 0x00, 0x10]),
      );
      final parsedData = SrtDataPacket.fromBytes(dataPkt.toBytes());
      expect(parsedData.packetSequenceNumber, equals(12345));
      expect(parsedData.messageNumber, equals(77));
      expect(parsedData.payload, equals(dataPkt.payload));
    });

    test('OOP VirtualCamDriver & VirtualAudioRouter polymorphism and binary frame header packing', () async {
      final unityDriver =
          VirtualCamDriverFactory.create(VirtualCamBackend.unityCapture);
      final obsDriver =
          VirtualCamDriverFactory.create(VirtualCamBackend.obsSharedMemory);
      final linuxDriver =
          VirtualCamDriverFactory.create(VirtualCamBackend.linuxV4l2Loopback);
      final noOpDriver =
          VirtualCamDriverFactory.create(VirtualCamBackend.none);

      expect(unityDriver, isA<UnityCaptureVirtualCamDriver>());
      expect(obsDriver, isA<ObsSharedMemoryVirtualCamDriver>());
      expect(obsDriver, isA<WindowsBridgeVirtualCamDriver>());
      expect(linuxDriver, isA<LinuxV4l2LoopbackDriver>());
      expect(noOpDriver, isA<NoOpVirtualCamDriver>());

      // Verify 12-byte big-endian frame header packing [length, width, height]
      final samplePixels = Uint8List.fromList([0xFF, 0x00, 0x80, 0x10, 0x20, 0x30]);
      final packed = obsDriver.packFramePacket(samplePixels, 1920, 1080);
      expect(packed.length, equals(12 + samplePixels.length));
      final bd = ByteData.sublistView(packed);
      expect(bd.getUint32(0, Endian.big), equals(samplePixels.length));
      expect(bd.getUint32(4, Endian.big), equals(1920));
      expect(bd.getUint32(8, Endian.big), equals(1080));

      // Verify cross-platform VirtualAudioRouter polymorphism via dependency injection
      final linuxAudioService = VirtualAudioService(
        router: VirtualAudioRouterFactory.createForPlatform('linux'),
      );
      expect(linuxAudioService.router, isA<LinuxPipeWireAudioRouter>());
      final linuxEndpoints =
          await linuxAudioService.detectVirtualAudioEndpoints();
      expect(linuxEndpoints.first.driverType, equals('PipeWire'));

      final winRouter =
          VirtualAudioRouterFactory.createForPlatform('windows');
      expect(winRouter, isA<WindowsWasapiAudioRouter>());
      final prioritized = winRouter.prioritizeEndpoints(const [
        VirtualAudioEndpoint(
          id: 'steam_1',
          name: 'Steam Streaming Microphone',
          driverType: 'Steam',
        ),
        VirtualAudioEndpoint(
          id: 'vbcable_1',
          name: 'CABLE Input (VB-Audio Virtual Cable)',
          driverType: 'VB-CABLE',
        ),
      ]);
      expect(prioritized.first.id, equals('vbcable_1'));
    });

    test('Polymorphic ProtocolTransport binary RTP/RTSP2/SRT depacketization & telemetry', () async {
      const webrtc = WebRtcProtocolTransport();
      final rtsp2 = Rtsp2ProtocolTransport();
      const srt = SrtProtocolTransport();

      const settings = StreamSettings(
        protocol: StreamingProtocol.webrtc,
        videoCodec: VideoCodec.h264,
        encryptStreamE2E: false,
      );
      const dummyDevice = DiscoveredDevice(
        deviceId: 'android-peer-1',
        displayName: 'Pixel 9 Pro',
        hostIp: '127.0.0.1',
        port: 8765,
        protocol: StreamingProtocol.webrtc,
        e2eeEnabled: false,
        isPairedTrusted: true,
        pingMs: 2,
        discoverySource: 'LAN',
        publicKeyHex: '0123456789abcdef',
      );

      final packetizer = RtpPacketizerFactory.forVideoCodec(VideoCodec.h264);
      final sampleNalu = Uint8List.fromList([0x65, 0x88, 0x84, 0x21, 0xA0]);
      final rtpPackets = packetizer.packetizeFrame(
        frameBytes: sampleNalu,
        rtpTimestamp: 90000,
        ssrc: 0xCAFEBABE,
        startSequenceNumber: 1,
        isKeyframe: true,
      );
      expect(rtpPackets.length, equals(1));

      // 1. WebRTC raw RTP binary frame -> decoded NALU & frame count incremented
      final webrtcSession = MobileStreamSession(
        device: dummyDevice,
        settings: settings,
      );
      webrtc.handleBinaryMediaPacket(
        webrtcSession,
        rtpPackets.first.toBytes(),
        onTelemetryUpdated: () {},
      );
      expect(webrtcSession.hasVideoTrack, isTrue);
      expect(webrtcSession.framesReceivedInWindow, equals(1));

      // 2. RTSP 2.0 RFC 7826 interleaved ($ + channel + length + RTP) -> decoded NALU
      final rtspSession = MobileStreamSession(
        device: dummyDevice,
        settings: settings.copyWith(protocol: StreamingProtocol.rtsp),
      );
      final interleavedBytes = rtsp2.packInterleavedRtpFrame(
        channel: 0,
        rtpPacket: rtpPackets.first,
      );
      rtsp2.handleBinaryMediaPacket(
        rtspSession,
        interleavedBytes,
        onTelemetryUpdated: () {},
      );
      expect(rtspSession.hasVideoTrack, isTrue);
      expect(rtspSession.framesReceivedInWindow, equals(1));

      // 3. SRT Data Packet (F=0) wrapping RTP -> decoded NALU
      final srtSession = MobileStreamSession(
        device: dummyDevice,
        settings: settings.copyWith(protocol: StreamingProtocol.srt),
      );
      final srtDataBytes = SrtDataPacket(
        packetSequenceNumber: 1,
        messageNumber: 1,
        timestampUs: 1000,
        destinationSocketId: 1,
        payload: rtpPackets.first.toBytes(),
      ).toBytes();
      srt.handleBinaryMediaPacket(
        srtSession,
        srtDataBytes,
        onTelemetryUpdated: () {},
      );
      expect(srtSession.hasVideoTrack, isTrue);
      expect(srtSession.framesReceivedInWindow, equals(1));

      await webrtcSession.dispose();
      await rtspSession.dispose();
      await srtSession.dispose();
    });
  });

  group('KoeStream Bidirectional E2EE File, Folder & Clipboard Sharing Tests', () {
    test('Clipboard text is encrypted E2EE with ChaCha20-Poly1305 and decrypted accurately', () async {
      final pcCrypto = CryptoPairingService();
      final mobileCrypto = CryptoPairingService();
      await pcCrypto.initializeIdentity();
      await mobileCrypto.initializeIdentity();

      final pcPub = await pcCrypto.getPublicKeyHex();
      final mobilePub = await mobileCrypto.getPublicKeyHex();

      await pcCrypto.pairAndTrustPeer(
        peerId: 'android-node',
        computerName: 'Pixel 9 Pro',
        remotePublicKeyHex: mobilePub,
      );
      await mobileCrypto.pairAndTrustPeer(
        peerId: 'pc-desktop',
        computerName: 'Workstation PC',
        remotePublicKeyHex: pcPub,
      );

      const secretClipboard = 'Clave secreta 2FA: 984-210 — https://koestream.local/token';
      final cipherHex = await pcCrypto.encryptClipboardText(
        peerId: 'android-node',
        text: secretClipboard,
      );
      // Ciphertext must not contain plaintext
      expect(cipherHex.contains('984-210'), isFalse);

      final decrypted = await mobileCrypto.decryptClipboardText(
        peerId: 'pc-desktop',
        cipherHex: cipherHex,
      );
      expect(decrypted, equals(secretClipboard));
    });

    test('resolveUniqueDestinationFile renames colliding files as archivo (1).ext and preserves folders', () async {
      final tempDir = await Directory.systemTemp.createTemp('koestream_dl_test_');
      try {
        final first = FileTransferService.resolveUniqueDestinationFile(
          tempDir,
          'documento.pdf',
        );
        await first.writeAsString('v1');
        expect(first.path.endsWith('documento.pdf'), isTrue);

        final second = FileTransferService.resolveUniqueDestinationFile(
          tempDir,
          'documento.pdf',
        );
        await second.writeAsString('v2');
        expect(second.path.endsWith('documento (1).pdf'), isTrue);

        final third = FileTransferService.resolveUniqueDestinationFile(
          tempDir,
          'documento.pdf',
        );
        expect(third.path.endsWith('documento (2).pdf'), isTrue);

        final nested = FileTransferService.resolveUniqueDestinationFile(
          tempDir,
          'Proyecto/subcarpeta/notas.txt',
        );
        await nested.writeAsString('nested content');
        expect(nested.existsSync(), isTrue);
        expect(
          nested.path.replaceAll('\\', '/').endsWith('Proyecto/subcarpeta/notas.txt'),
          isTrue,
        );
      } finally {
        await tempDir.delete(recursive: true);
      }
    });

    test('End-to-end bidirectional chunked file, folder and clipboard transfer over HTTP', () async {
      final tempSenderDir =
          await Directory.systemTemp.createTemp('koestream_sender_');
      final tempReceiverDownloads =
          await Directory.systemTemp.createTemp('koestream_receiver_dl_');

      final pcCrypto = CryptoPairingService();
      final mobileCrypto = CryptoPairingService();
      await pcCrypto.initializeIdentity();
      await mobileCrypto.initializeIdentity();

      final pcPub = await pcCrypto.getPublicKeyHex();
      final mobilePub = await mobileCrypto.getPublicKeyHex();

      await pcCrypto.pairAndTrustPeer(
        peerId: 'android-node',
        computerName: 'Pixel 9 Pro',
        remotePublicKeyHex: mobilePub,
      );
      await mobileCrypto.pairAndTrustPeer(
        peerId: 'pc-desktop',
        computerName: 'Workstation PC',
        remotePublicKeyHex: pcPub,
      );

      final pcTransfer = FileTransferService(
        cryptoService: pcCrypto,
        customDownloadsDirectory: tempSenderDir.path,
      );
      final mobileTransfer = FileTransferService(
        cryptoService: mobileCrypto,
        customDownloadsDirectory: tempReceiverDownloads.path,
      );

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final port = server.port;
      server.listen((req) async {
        final handled = await mobileTransfer.handleHttpRequest(req);
        if (!handled) {
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
        }
      });

      try {
        // 1. Test E2EE Clipboard HTTP transfer
        ClipboardReceivedNotice? receivedClip;
        final clipSub = mobileTransfer.onClipboardReceived.listen((notice) {
          receivedClip = notice;
        });

        final clipOk = await pcTransfer.sendClipboardText(
          targetHost: '127.0.0.1',
          targetPort: port,
          targetPeerId: 'android-node',
          targetPeerName: 'Pixel 9 Pro',
          targetPublicKeyHex: mobilePub,
          localPeerId: 'pc-desktop',
          localDisplayName: 'Workstation PC',
          explicitText: 'Texto cifrado desde el PC al móvil',
        );
        expect(clipOk, isTrue);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(receivedClip, isNotNull);
        expect(receivedClip!.text, equals('Texto cifrado desde el PC al móvil'));
        await clipSub.cancel();

        // 2. Test E2EE Multi-Chunk File & Folder HTTP transfer
        final sampleFile = File('${tempSenderDir.path}${Platform.pathSeparator}video_demo.bin');
        // 150 KB payload (spans 3 encrypted 64 KB chunks)
        final payloadBytes = Uint8List.fromList(
          List<int>.generate(150 * 1024, (i) => (i * 31) & 0xFF),
        );
        await sampleFile.writeAsBytes(payloadBytes);

        final subFolder = Directory('${tempSenderDir.path}${Platform.pathSeparator}CarpetaFotos');
        await subFolder.create(recursive: true);
        final nestedFile = File('${subFolder.path}${Platform.pathSeparator}foto1.jpg');
        await nestedFile.writeAsString('JPEG_DATA_SAMPLE');

        TransferCompletionNotice? receiverNotice;
        final doneSub = mobileTransfer.onTransferCompleted.listen((n) {
          receiverNotice = n;
        });

        final fileOk = await pcTransfer.sendFilesAndDirectories(
          targetHost: '127.0.0.1',
          targetPort: port,
          targetPeerId: 'android-node',
          targetPeerName: 'Pixel 9 Pro',
          targetPublicKeyHex: mobilePub,
          localPeerId: 'pc-desktop',
          localDisplayName: 'Workstation PC',
          paths: [sampleFile.path, subFolder.path],
        );
        expect(fileOk, isTrue);

        // Active transfer queue must be cleared immediately after completion (no history kept)
        expect(pcTransfer.activeTransfer.value, isNull);
        expect(mobileTransfer.activeTransfer.value, isNull);

        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(receiverNotice, isNotNull);

        final receivedBin = File(
          '${tempReceiverDownloads.path}${Platform.pathSeparator}video_demo.bin',
        );
        expect(receivedBin.existsSync(), isTrue);
        expect(await receivedBin.readAsBytes(), equals(payloadBytes));

        final receivedNested = File(
          '${tempReceiverDownloads.path}${Platform.pathSeparator}CarpetaFotos${Platform.pathSeparator}foto1.jpg',
        );
        expect(receivedNested.existsSync(), isTrue);
        expect(await receivedNested.readAsString(), equals('JPEG_DATA_SAMPLE'));

        await doneSub.cancel();
      } finally {
        await server.close(force: true);
        pcTransfer.dispose();
        mobileTransfer.dispose();
        await tempSenderDir.delete(recursive: true);
        await tempReceiverDownloads.delete(recursive: true);
      }
    });
  });

  group('Audio Monitor & Mirror State Tests', () {
    test('MobileStreamSession preserves virtual cable ID and mute state across audio monitor toggle', () async {
      const device = DiscoveredDevice(
        deviceId: 'test-dev-1',
        displayName: 'Test Phone',
        hostIp: '127.0.0.1',
        port: 8765,
        protocol: StreamingProtocol.webrtc,
        e2eeEnabled: false,
      );
      final session = MobileStreamSession(
        device: device,
        settings: const StreamSettings(mirrorHorizontal: true),
      );

      expect(session.audioMonitorEnabled, isFalse);
      expect(session.virtualAudioEnabled, isTrue);
      expect(session.settings.mirrorHorizontal, isTrue);

      session.virtualAudioEnabled = false;
      await session.setSpeakerMonitorMode(
        true,
        virtualCableDeviceId: 'cable-input-id',
      );
      expect(session.audioMonitorEnabled, isTrue);
      expect(session.activeAudioOutputDeviceId, equals('cable-input-id'));

      await session.setSpeakerMonitorMode(false);
      expect(session.audioMonitorEnabled, isFalse);
      expect(session.virtualAudioEnabled, isFalse);

      session.mirrorHorizontal = true;
      session.updateSessionSettings(
        session.settings.copyWith(mirrorHorizontal: false),
      );
      expect(session.mirrorHorizontal, isTrue);
      expect(session.settings.mirrorHorizontal, isFalse);

      await session.dispose();
    });
  });

  group('Virtual Audio Multi-Driver Detection & Zero-Echo Tests', () {
    test('WindowsWasapiAudioRouter returns empty list when no virtual driver is installed', () async {
      final router = WindowsWasapiAudioRouter(
        isWindowsOverride: true,
        outputDevicesProvider: () => const [
          {'id': 'spk-1', 'name': 'Speakers (Realtek(R) Audio)'},
          {'id': 'hp-1', 'name': 'Headphones (USB-C Audio)'},
        ],
        cimDeviceNamesProvider: () async => const [
          'Realtek High Definition Audio',
          'NVIDIA High Definition Audio',
        ],
      );
      final service = VirtualAudioService(router: router);
      final detected = await service.detectVirtualAudioEndpoints();

      expect(detected, isEmpty);
      expect(service.hasVirtualMicDriver, isFalse);
      expect(service.selectedEndpoint, isNull);
    });

    test('WindowsWasapiAudioRouter detects and prioritizes alternative virtual audio cables', () async {
      final router = WindowsWasapiAudioRouter(
        isWindowsOverride: true,
        outputDevicesProvider: () => const [
          {'id': 'spk-1', 'name': 'Altavoces (Realtek(R) Audio)'},
          {'id': 'hifi-16', 'name': 'CABLE In 16ch (VB-Audio Virtual Cable)'},
          {'id': 'steam-1', 'name': 'Steam Streaming Microphone'},
          {'id': 'sonar-1', 'name': 'SteelSeries Sonar - Microphone'},
          {'id': 'vm-1', 'name': 'VoiceMeeter Input (VB-Audio VoiceMeeter VAIO)'},
          {'id': 'vc-1', 'name': 'Virtual Cable 01'},
          {'id': 'vbc-1', 'name': 'CABLE Input (VB-Audio Virtual Cable)'},
        ],
      );
      final service = VirtualAudioService(router: router);
      final detected = await service.detectVirtualAudioEndpoints();

      expect(service.hasVirtualMicDriver, isTrue);
      expect(detected.map((e) => e.id).toList(), equals([
        'vbc-1',
        'vc-1',
        'vm-1',
        'sonar-1',
        'steam-1',
      ]));
      expect(detected[0].driverType, equals('VB-CABLE'));
      expect(
        detected[0].recommendedCaptureName,
        equals('CABLE Output (VB-Audio Virtual Cable)'),
      );
      expect(detected[1].driverType, equals('Virtual-Cables'));
      expect(detected[2].driverType, equals('VoiceMeeter'));
      expect(detected[3].driverType, equals('Sonar'));
      expect(detected[4].driverType, equals('Steam'));
    });

    test('VirtualAudioService updates and clears selectedEndpoint on rescan', () async {
      var devices = <Map<String, String>>[
        {'id': 'vm-1', 'name': 'VoiceMeeter Input (VB-Audio VoiceMeeter VAIO)'},
      ];
      final router = WindowsWasapiAudioRouter(
        isWindowsOverride: true,
        outputDevicesProvider: () => devices,
        cimDeviceNamesProvider: () async => const [],
      );
      final service = VirtualAudioService(router: router);

      await service.detectVirtualAudioEndpoints();
      expect(service.hasVirtualMicDriver, isTrue);
      expect(service.selectedEndpoint?.id, equals('vm-1'));

      devices = const [];
      await service.detectVirtualAudioEndpoints();
      expect(service.hasVirtualMicDriver, isFalse);
      expect(service.selectedEndpoint, isNull);
    });
  });
}

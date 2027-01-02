use std::net::SocketAddr;
use std::path::Path;
use std::sync::Arc;
use std::time::Duration;

use koestream_crypto::{CryptoService, SecurityMode};
use koestream_media::{AudioCodec, EncodedAudioFrame, EncodedVideoFrame, VideoCodec};
use koestream_transport::{
    build_active_uri, get_local_lan_ips, parse_adb_devices_output, resolve_collision_safe_path,
    sanitize_relative_path, BeaconPayload, ControlClient, DiscoveryService, FileTransferClient,
    FileTransferReceiver, MediaTransport, NetworkImpairment, PqcControlServer, ReceivedMedia,
    RtspOpenAuth, RtspTransport, RtspTransportMode, RtspVersionPolicy, SessionRegistry,
    SrtTransport, StreamingProtocol, TransportConfig, WebRtcTransport,
};
use tokio::sync::Mutex;

fn loopback_config(protocol: StreamingProtocol, mode: SecurityMode) -> TransportConfig {
    let mut cfg = TransportConfig {
        bind_ip: "127.0.0.1".to_string(),
        advertised_ip: "127.0.0.1".to_string(),
        protocol,
        security_mode: mode,
        control_port: 0,
        ..Default::default()
    };
    cfg.rtsp.port = 0;
    cfg.srt.port = 0;
    cfg.webrtc.whep_http_port = 0;
    cfg
}

fn sample_h264_keyframe() -> EncodedVideoFrame {
    // Annex-B SPS + PPS + IDR slice
    let mut data = Vec::new();
    data.extend_from_slice(&[0x00, 0x00, 0x00, 0x01, 0x67, 0x42, 0xE0, 0x1E, 0xAA, 0xBB]);
    data.extend_from_slice(&[0x00, 0x00, 0x00, 0x01, 0x68, 0xCE, 0x3C, 0x80]);
    data.extend_from_slice(&[0x00, 0x00, 0x00, 0x01, 0x65, 0x88, 0x84, 0x21, 0xA0, 0x42]);
    EncodedVideoFrame {
        codec: VideoCodec::H264,
        is_keyframe: true,
        pts_us: 100_000,
        width: 1280,
        height: 720,
        data,
    }
}

fn sample_opus_audio() -> EncodedAudioFrame {
    EncodedAudioFrame {
        codec: AudioCodec::Opus,
        sample_rate: 48_000,
        channels: 1,
        pts_us: 100_000,
        data: vec![0xFC, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77],
    }
}

#[test]
fn uri_builder_matrix() {
    let mut cfg = loopback_config(StreamingProtocol::WebRtc, SecurityMode::Open);
    cfg.webrtc.whep_http_port = 8768;
    assert_eq!(build_active_uri(&cfg), "http://127.0.0.1:8768/whep");

    cfg.security_mode = SecurityMode::ZeroTrustPqc;
    cfg.control_port = 8765;
    assert_eq!(build_active_uri(&cfg), "koestream+webrtc://127.0.0.1:8765");

    cfg.protocol = StreamingProtocol::Rtsp;
    cfg.rtsp.port = 8554;
    cfg.security_mode = SecurityMode::Open;
    assert_eq!(build_active_uri(&cfg), "rtsp://127.0.0.1:8554/live");

    cfg.audio_only = true;
    assert_eq!(build_active_uri(&cfg), "rtsp://127.0.0.1:8554/audio");
    cfg.audio_only = false;

    cfg.security_mode = SecurityMode::ZeroTrustPqc;
    assert_eq!(build_active_uri(&cfg), "rtsps://127.0.0.1:8554/live");

    cfg.protocol = StreamingProtocol::Srt;
    cfg.srt.port = 9000;
    cfg.srt.latency_ms = 40;
    cfg.security_mode = SecurityMode::Open;
    assert_eq!(
        build_active_uri(&cfg),
        "srt://127.0.0.1:9000?mode=caller&latency=40"
    );

    cfg.srt.open_passphrase = Some("supersecretpassphrase".to_string());
    assert_eq!(
        build_active_uri(&cfg),
        "srt://127.0.0.1:9000?mode=caller&latency=40&pbkeylen=32&passphrase=supersecretpassphrase"
    );

    cfg.security_mode = SecurityMode::ZeroTrustPqc;
    assert_eq!(build_active_uri(&cfg), "koestream+srt://127.0.0.1:9000");

    // USB forces RTSP TCP interleaved regardless of configured protocol
    cfg.is_usb_session = true;
    cfg.require_pqc_over_usb = false;
    assert_eq!(build_active_uri(&cfg), "rtsp://127.0.0.1:8554/live");
    cfg.require_pqc_over_usb = true;
    assert_eq!(build_active_uri(&cfg), "rtsps://127.0.0.1:8554/live");
}

#[tokio::test]
async fn control_pqc_pairing_auth_and_replay_protection() {
    let cfg = loopback_config(StreamingProtocol::Rtsp, SecurityMode::ZeroTrustPqc);
    let mut server_crypto = CryptoService::new("android-srv");
    let qr = server_crypto.create_qr_pairing_payload("Phone", vec!["127.0.0.1".into()], 8765);
    let server_crypto = Arc::new(Mutex::new(server_crypto));
    let sessions = Arc::new(SessionRegistry::new());

    let mut srv = PqcControlServer::with_generated_cert(
        "Pixel Test",
        "android-srv",
        cfg,
        server_crypto.clone(),
        sessions.clone(),
    )
    .expect("control server init");
    let addr = srv.start().await.expect("control server start");

    let client_ctrl = ControlClient::new(addr, Some(srv.certificate().cert_sha256));
    let mut client_crypto = CryptoService::new("desktop-cli");

    // Unpaired connect MUST fail with 403.
    let err = client_ctrl.connect_pqc(&client_crypto).await;
    assert!(err.is_err(), "unpaired peer must be rejected");

    // Bad OTP pairing MUST fail with 403.
    let bad_pair = client_ctrl
        .pair_with_otp(&mut client_crypto, "Desktop", "000000", 8767)
        .await;
    assert!(bad_pair.is_err(), "invalid OTP must be rejected");

    // Valid OTP pairing succeeds and produces matching SAS.
    let pair_resp = client_ctrl
        .pair_with_otp(&mut client_crypto, "Desktop", &qr.otp_token, 8767)
        .await
        .expect("valid OTP pairing");
    let local_sas = client_crypto
        .compute_sas_for_peer("android-srv")
        .expect("sas");
    assert_eq!(pair_resp.sas, local_sas);

    // Valid Zero-Trust PQC connect succeeds and establishes matching SessionKeys.
    let session = client_ctrl
        .connect_pqc(&client_crypto)
        .await
        .expect("PQC connect");
    let srv_session = sessions
        .get_by_token(&session.session_token)
        .await
        .expect("server session stored");
    assert_eq!(
        session.session_keys.unwrap().media_key,
        srv_session.keys.media_key
    );

    srv.shutdown().await;
}

#[tokio::test]
async fn control_usb_loopback_policy() {
    let mut cfg = loopback_config(StreamingProtocol::Rtsp, SecurityMode::ZeroTrustPqc);
    cfg.is_usb_session = true;
    cfg.require_pqc_over_usb = false;

    let srv_crypto = Arc::new(Mutex::new(CryptoService::new("android-usb")));
    let sessions = Arc::new(SessionRegistry::new());
    let mut srv = PqcControlServer::with_generated_cert(
        "USB Phone",
        "android-usb",
        cfg.clone(),
        srv_crypto.clone(),
        sessions.clone(),
    )
    .expect("usb server");
    let addr = srv.start().await.expect("start");
    let cli = ControlClient::new(addr, Some(srv.certificate().cert_sha256));

    // Allowed when require_pqc_over_usb == false
    let ok = cli.connect_usb_open("desktop-usb").await;
    assert!(ok.is_ok(), "USB 1-click should succeed");

    // Rejected when require_pqc_over_usb == true
    cfg.require_pqc_over_usb = true;
    srv.update_config(cfg).await;
    let denied = cli.connect_usb_open("desktop-usb").await;
    assert!(denied.is_err(), "USB open must fail when PQC required");

    srv.shutdown().await;
}

#[tokio::test]
async fn rtsp_open_tcp_interleaved_and_udp_roundtrip() {
    // 1. TCP Interleaved
    let mut srv_cfg = loopback_config(StreamingProtocol::Rtsp, SecurityMode::Open);
    srv_cfg.rtsp.transport_mode = RtspTransportMode::TcpInterleaved;
    let sessions = Arc::new(SessionRegistry::new());
    let mut server = RtspTransport::new(srv_cfg.clone(), sessions.clone());
    let uri = server.start_server().await.expect("rtsp tcp start");

    let mut client = RtspTransport::new(srv_cfg, sessions);
    client
        .connect_client(&uri, None)
        .await
        .expect("rtsp tcp connect");
    let mut rx = client.take_media_receiver().expect("rx");

    tokio::time::sleep(Duration::from_millis(80)).await;
    server
        .send_video_nalu(&sample_h264_keyframe())
        .await
        .expect("send video");
    server
        .send_audio_frame(&sample_opus_audio())
        .await
        .expect("send audio");

    let mut got_video = false;
    let mut got_audio = false;
    let deadline = tokio::time::Instant::now() + Duration::from_secs(3);
    while !(got_video && got_audio) && tokio::time::Instant::now() < deadline {
        if let Ok(Some(item)) = tokio::time::timeout(Duration::from_millis(400), rx.recv()).await {
            match item {
                ReceivedMedia::Video(_) => got_video = true,
                ReceivedMedia::Audio(_) => got_audio = true,
            }
        }
    }
    assert!(got_video, "expected H.264 frame over RTSP TCP interleaved");
    assert!(got_audio, "expected Opus frame over RTSP TCP interleaved");
    client.shutdown().await.unwrap();
    server.shutdown().await.unwrap();

    // 2. UDP Unicast
    let mut srv_cfg = loopback_config(StreamingProtocol::Rtsp, SecurityMode::Open);
    srv_cfg.rtsp.transport_mode = RtspTransportMode::UdpUnicast;
    let sessions = Arc::new(SessionRegistry::new());
    let mut server = RtspTransport::new(srv_cfg.clone(), sessions.clone());
    let uri = server.start_server().await.expect("rtsp udp start");

    let mut client = RtspTransport::new(srv_cfg, sessions);
    client
        .connect_client(&uri, None)
        .await
        .expect("rtsp udp connect");
    let mut rx = client.take_media_receiver().expect("rx");

    tokio::time::sleep(Duration::from_millis(80)).await;
    server
        .send_video_nalu(&sample_h264_keyframe())
        .await
        .expect("send video");
    server
        .send_audio_frame(&sample_opus_audio())
        .await
        .expect("send audio");

    let mut got_video = false;
    let mut got_audio = false;
    let deadline = tokio::time::Instant::now() + Duration::from_secs(3);
    while !(got_video && got_audio) && tokio::time::Instant::now() < deadline {
        if let Ok(Some(item)) = tokio::time::timeout(Duration::from_millis(400), rx.recv()).await {
            match item {
                ReceivedMedia::Video(_) => got_video = true,
                ReceivedMedia::Audio(_) => got_audio = true,
            }
        }
    }
    assert!(got_video, "expected H.264 frame over RTSP UDP");
    assert!(got_audio, "expected Opus frame over RTSP UDP");
    client.shutdown().await.unwrap();
    server.shutdown().await.unwrap();
}

#[tokio::test]
async fn rtsp_auth_and_version_policy() {
    let mut srv_cfg = loopback_config(StreamingProtocol::Rtsp, SecurityMode::Open);
    srv_cfg.rtsp.open_auth = RtspOpenAuth::Basic {
        username: "obs".to_string(),
        password: "secret".to_string(),
    };
    srv_cfg.rtsp.version_policy = RtspVersionPolicy::Rtsp2Only;
    let sessions = Arc::new(SessionRegistry::new());
    let mut server = RtspTransport::new(srv_cfg.clone(), sessions.clone());
    let uri = server.start_server().await.expect("rtsp auth start");

    // Client without auth must fail.
    let mut unauth_cfg = srv_cfg.clone();
    unauth_cfg.rtsp.open_auth = RtspOpenAuth::None;
    let mut unauth_client = RtspTransport::new(unauth_cfg, sessions.clone());
    assert!(unauth_client.connect_client(&uri, None).await.is_err());

    // Client with valid Basic auth succeeds.
    let mut auth_client = RtspTransport::new(srv_cfg, sessions);
    auth_client
        .connect_client(&uri, None)
        .await
        .expect("basic auth rtsp connect");

    auth_client.shutdown().await.unwrap();
    server.shutdown().await.unwrap();
}

#[tokio::test]
async fn rtsps_pqc_tcp_and_udp_roundtrip() {
    for mode in [
        RtspTransportMode::TcpInterleaved,
        RtspTransportMode::UdpUnicast,
    ] {
        let mut cfg = loopback_config(StreamingProtocol::Rtsp, SecurityMode::ZeroTrustPqc);
        cfg.rtsp.transport_mode = mode;

        let mut server_crypto = CryptoService::new("android-rtsps");
        let qr = server_crypto.create_qr_pairing_payload("Phone", vec!["127.0.0.1".into()], 0);
        let server_crypto = Arc::new(Mutex::new(server_crypto));
        let sessions = Arc::new(SessionRegistry::new());

        let mut ctrl = PqcControlServer::with_generated_cert(
            "Phone",
            "android-rtsps",
            cfg.clone(),
            server_crypto,
            sessions.clone(),
        )
        .unwrap();
        let ctrl_addr = ctrl.start().await.unwrap();
        let cert = ctrl.certificate();

        let mut rtsp_srv = RtspTransport::new(cfg.clone(), sessions.clone()).with_certificate(cert);
        let uri = rtsp_srv.start_server().await.unwrap();

        // Missing token must fail with Forbidden.
        let mut bad_cli = RtspTransport::new(cfg.clone(), sessions.clone());
        assert!(bad_cli.connect_client(&uri, None).await.is_err());

        // Pair and connect via PQC control plane.
        let ctrl_cli = ControlClient::new(ctrl_addr, Some(ctrl.certificate().cert_sha256));
        let mut cli_crypto = CryptoService::new("desktop-rtsps");
        ctrl_cli
            .pair_with_otp(&mut cli_crypto, "Desktop", &qr.otp_token, 8767)
            .await
            .unwrap();
        let session = ctrl_cli.connect_pqc(&cli_crypto).await.unwrap();

        let mut cli = RtspTransport::new(cfg, sessions);
        cli.connect_client(&uri, Some(session)).await.unwrap();
        let mut rx = cli.take_media_receiver().unwrap();

        tokio::time::sleep(Duration::from_millis(80)).await;
        rtsp_srv
            .send_video_nalu(&sample_h264_keyframe())
            .await
            .unwrap();
        rtsp_srv
            .send_audio_frame(&sample_opus_audio())
            .await
            .unwrap();

        let mut got_v = false;
        let mut got_a = false;
        let deadline = tokio::time::Instant::now() + Duration::from_secs(3);
        while !(got_v && got_a) && tokio::time::Instant::now() < deadline {
            if let Ok(Some(item)) =
                tokio::time::timeout(Duration::from_millis(400), rx.recv()).await
            {
                match item {
                    ReceivedMedia::Video(_) => got_v = true,
                    ReceivedMedia::Audio(_) => got_a = true,
                }
            }
        }
        assert!(got_v, "expected video over rtsps {mode:?}");
        assert!(got_a, "expected audio over rtsps {mode:?}");

        cli.shutdown().await.unwrap();
        rtsp_srv.shutdown().await.unwrap();
        ctrl.shutdown().await;
    }
}

#[tokio::test]
async fn webrtc_whep_open_and_pqc_roundtrip() {
    // 1. Open WHEP
    let cfg = loopback_config(StreamingProtocol::WebRtc, SecurityMode::Open);
    let mut server = WebRtcTransport::new(cfg.clone());
    let uri = server.start_server().await.expect("whep start");
    assert!(uri.ends_with("/whep"));

    let mut client = WebRtcTransport::new(cfg);
    client
        .connect_client(&uri, None)
        .await
        .expect("whep connect");
    let mut rx = client.take_media_receiver().unwrap();

    // Give ICE + DTLS-SRTP a moment to complete over loopback UDP.
    let mut got_video = false;
    let deadline = tokio::time::Instant::now() + Duration::from_secs(5);
    while !got_video && tokio::time::Instant::now() < deadline {
        let _ = server.send_video_nalu(&sample_h264_keyframe()).await;
        let _ = server.send_audio_frame(&sample_opus_audio()).await;
        if let Ok(Some(ReceivedMedia::Video(_))) =
            tokio::time::timeout(Duration::from_millis(200), rx.recv()).await
        {
            got_video = true;
        }
    }
    assert!(got_video, "expected H.264 frame over WebRTC WHEP");
    client.shutdown().await.unwrap();
    server.shutdown().await.unwrap();

    // 2. Zero-Trust PQC (signaling over TLS 1.3 PQC + SFrame ChaCha20-Poly1305)
    let cfg = loopback_config(StreamingProtocol::WebRtc, SecurityMode::ZeroTrustPqc);
    let mut server_crypto = CryptoService::new("android-wrtc");
    let qr = server_crypto.create_qr_pairing_payload("Phone", vec!["127.0.0.1".into()], 0);
    let server_crypto = Arc::new(Mutex::new(server_crypto));
    let sessions = Arc::new(SessionRegistry::new());

    let mut ctrl = PqcControlServer::with_generated_cert(
        "Phone",
        "android-wrtc",
        cfg.clone(),
        server_crypto,
        sessions,
    )
    .unwrap();
    let mut server = WebRtcTransport::new(cfg.clone());
    server.start_server().await.unwrap();
    ctrl.set_webrtc_offer_handler(server.pqc_offer_handler().unwrap())
        .await;
    let ctrl_addr = ctrl.start().await.unwrap();
    let pqc_uri = format!("koestream+webrtc://{ctrl_addr}");

    let ctrl_cli = ControlClient::new(ctrl_addr, Some(ctrl.certificate().cert_sha256));
    assert!(
        ctrl_cli
            .exchange_webrtc_offer("invalid-token", "v=0\r\n")
            .await
            .is_err(),
        "unauthenticated WebRTC PQC offer must be rejected with 403"
    );
    let mut cli_crypto = CryptoService::new("desktop-wrtc");
    ctrl_cli
        .pair_with_otp(&mut cli_crypto, "Desktop", &qr.otp_token, 8767)
        .await
        .unwrap();
    let session = ctrl_cli.connect_pqc(&cli_crypto).await.unwrap();

    let mut client = WebRtcTransport::new(cfg);
    client
        .connect_client(&pqc_uri, Some(session))
        .await
        .expect("webrtc pqc connect");
    let mut rx = client.take_media_receiver().unwrap();

    let mut got_video = false;
    let deadline = tokio::time::Instant::now() + Duration::from_secs(5);
    while !got_video && tokio::time::Instant::now() < deadline {
        let _ = server.send_video_nalu(&sample_h264_keyframe()).await;
        if let Ok(Some(ReceivedMedia::Video(_))) =
            tokio::time::timeout(Duration::from_millis(200), rx.recv()).await
        {
            got_video = true;
        }
    }
    assert!(got_video, "expected H.264 frame over WebRTC Zero-Trust PQC");

    client.shutdown().await.unwrap();
    server.shutdown().await.unwrap();
    ctrl.shutdown().await;
}

#[tokio::test]
async fn srt_open_aes256_and_pqc_roundtrip() {
    // 1. Open unencrypted SRT + MPEG-TS
    let cfg = loopback_config(StreamingProtocol::Srt, SecurityMode::Open);
    let sessions = Arc::new(SessionRegistry::new());
    let mut server = SrtTransport::new(cfg.clone(), sessions.clone());
    let uri = server.start_server().await.expect("srt open start");

    let mut client = SrtTransport::new(cfg, sessions);
    client.connect_client(&uri, None).await.expect("srt call");
    let mut rx = client.take_media_receiver().unwrap();

    let mut got_v = false;
    let mut got_a = false;
    let deadline = tokio::time::Instant::now() + Duration::from_secs(4);
    while !(got_v && got_a) && tokio::time::Instant::now() < deadline {
        let _ = server.send_video_nalu(&sample_h264_keyframe()).await;
        let _ = server.send_audio_frame(&sample_opus_audio()).await;
        if let Ok(Some(item)) = tokio::time::timeout(Duration::from_millis(200), rx.recv()).await {
            match item {
                ReceivedMedia::Video(_) => got_v = true,
                ReceivedMedia::Audio(_) => got_a = true,
            }
        }
    }
    assert!(got_v && got_a, "expected video+audio over SRT Open MPEG-TS");
    client.shutdown().await.unwrap();
    server.shutdown().await.unwrap();

    // 2. Zero-Trust PQC SRT (gates unknown callers, encrypts with AES-256 + ChaCha20-Poly1305)
    let cfg = loopback_config(StreamingProtocol::Srt, SecurityMode::ZeroTrustPqc);
    let mut server_crypto = CryptoService::new("android-srt");
    let qr = server_crypto.create_qr_pairing_payload("Phone", vec!["127.0.0.1".into()], 0);
    let server_crypto = Arc::new(Mutex::new(server_crypto));
    let sessions = Arc::new(SessionRegistry::new());

    let mut ctrl = PqcControlServer::with_generated_cert(
        "Phone",
        "android-srt",
        cfg.clone(),
        server_crypto,
        sessions.clone(),
    )
    .unwrap();
    let ctrl_addr = ctrl.start().await.unwrap();

    let mut server = SrtTransport::new(cfg.clone(), sessions.clone());
    let uri = server.start_server().await.unwrap();

    // External caller without PQC stream_id MUST be rejected.
    let open_uri = format!("srt://127.0.0.1:{}", server.bound_port());
    let mut rogue_cli = SrtTransport::new(
        loopback_config(StreamingProtocol::Srt, SecurityMode::Open),
        sessions.clone(),
    );
    assert!(
        rogue_cli.connect_client(&open_uri, None).await.is_err(),
        "external SRT caller must be rejected in ZeroTrustPqc mode"
    );

    // Authenticated PQC caller succeeds.
    let ctrl_cli = ControlClient::new(ctrl_addr, Some(ctrl.certificate().cert_sha256));
    let mut cli_crypto = CryptoService::new("desktop-srt");
    ctrl_cli
        .pair_with_otp(&mut cli_crypto, "Desktop", &qr.otp_token, 8767)
        .await
        .unwrap();
    let session = ctrl_cli.connect_pqc(&cli_crypto).await.unwrap();

    let mut client = SrtTransport::new(cfg, sessions);
    client.connect_client(&uri, Some(session)).await.unwrap();
    let mut rx = client.take_media_receiver().unwrap();

    let mut got_v = false;
    let deadline = tokio::time::Instant::now() + Duration::from_secs(4);
    while !got_v && tokio::time::Instant::now() < deadline {
        let _ = server.send_video_nalu(&sample_h264_keyframe()).await;
        if let Ok(Some(ReceivedMedia::Video(_))) =
            tokio::time::timeout(Duration::from_millis(200), rx.recv()).await
        {
            got_v = true;
        }
    }
    assert!(got_v, "expected video over SRT Zero-Trust PQC");

    client.shutdown().await.unwrap();
    server.shutdown().await.unwrap();
    ctrl.shutdown().await;
}

#[tokio::test]
async fn discovery_udp_beacon_and_adb_parser() {
    assert!(!get_local_lan_ips().is_empty());

    let parsed = parse_adb_devices_output(
        "List of devices attached\n\
         ABC123456\tdevice usb:1-2 product:panther model:Pixel_7 device:panther\n\
         UNAUTH999\tunauthorized usb:1-3\n\
         192.168.1.50:5555\tdevice product:panther model:Pixel_7\n",
    );
    assert_eq!(parsed.len(), 2);
    assert!(parsed[0].is_authorized);
    assert_eq!(parsed[0].friendly_name(), "Pixel 7");
    assert!(!parsed[1].is_authorized);

    let mut listener = DiscoveryService::new();
    let bind: SocketAddr = "127.0.0.1:0".parse().unwrap();
    let bound = listener.start_udp_listener(bind).await.unwrap();
    let mut rx = listener.subscribe();

    let mut broadcaster = DiscoveryService::new();
    let beacon = BeaconPayload::new(
        "pixel-test-1",
        "Pixel 7",
        8765,
        StreamingProtocol::Rtsp,
        SecurityMode::ZeroTrustPqc,
        "aa".repeat(32),
        "bb".repeat(32),
    );
    broadcaster
        .start_udp_broadcaster(beacon, bound, Duration::from_millis(100))
        .await
        .unwrap();

    tokio::time::timeout(Duration::from_secs(2), async {
        loop {
            if rx.borrow().iter().any(|d| d.device_id == "pixel-test-1") {
                break;
            }
            if rx.changed().await.is_err() {
                break;
            }
        }
    })
    .await
    .expect("UDP beacon should discover server");

    broadcaster.shutdown().await;
    listener.shutdown().await;
}

#[tokio::test]
async fn e2ee_file_and_clipboard_transfer_always_on() {
    // Even when media SecurityMode is Open, file/clipboard transfer MUST require auth!
    let cfg = loopback_config(StreamingProtocol::Rtsp, SecurityMode::Open);
    let mut server_crypto = CryptoService::new("android-file");
    let qr = server_crypto.create_qr_pairing_payload("Phone", vec!["127.0.0.1".into()], 0);
    let server_crypto = Arc::new(Mutex::new(server_crypto));
    let sessions = Arc::new(SessionRegistry::new());

    let downloads_dir = tempfile::tempdir().unwrap();
    let receiver = FileTransferReceiver::new(downloads_dir.path().to_path_buf(), false, None);
    let mut cb_rx = receiver.subscribe_clipboard();

    let mut ctrl = PqcControlServer::with_generated_cert(
        "Phone",
        "android-file",
        cfg,
        server_crypto,
        sessions,
    )
    .unwrap();
    ctrl.set_file_handler(receiver.control_handler()).await;
    let ctrl_addr = ctrl.start().await.unwrap();

    let ctrl_cli = ControlClient::new(ctrl_addr, Some(ctrl.certificate().cert_sha256));

    // Unauthenticated file transfer MUST fail with 403 even in Open media mode.
    let unauth_resp = ctrl_cli
        .send_request("POST", "/api/file/init", &[], b"{}")
        .await
        .unwrap();
    assert_eq!(unauth_resp.status, 403);

    // Path traversal & collision safety helpers.
    assert!(sanitize_relative_path("../escape.txt").is_err());
    assert!(sanitize_relative_path("/etc/passwd").is_err());
    let first = resolve_collision_safe_path(downloads_dir.path(), Path::new("payload.bin"));
    std::fs::write(&first, b"existing").unwrap();
    let second = resolve_collision_safe_path(downloads_dir.path(), Path::new("payload.bin"));
    assert!(second.to_string_lossy().contains("payload (1).bin"));

    // Pair + connect via PQC control plane.
    let mut cli_crypto = CryptoService::new("desktop-file");
    ctrl_cli
        .pair_with_otp(&mut cli_crypto, "Desktop", &qr.otp_token, 8767)
        .await
        .unwrap();
    let session = ctrl_cli.connect_pqc(&cli_crypto).await.unwrap();
    let control_key = session.session_keys.unwrap().control_key;

    let ft_cli = FileTransferClient::new(
        ctrl_cli,
        session.session_token,
        control_key,
        "desktop-file",
        "Desktop",
    );

    // Stream 256 KB multi-chunk file (4 x 64 KB).
    let src_dir = tempfile::tempdir().unwrap();
    let src_path = src_dir.path().join("payload.bin");
    let data: Vec<u8> = (0..(256 * 1024)).map(|i| (i % 251) as u8).collect();
    std::fs::write(&src_path, &data).unwrap();

    ft_cli
        .send_file(&src_path, "nested/payload.bin", None)
        .await
        .expect("E2EE file transfer");

    let saved = downloads_dir.path().join("nested").join("payload.bin");
    assert_eq!(std::fs::read(&saved).unwrap(), data);

    // E2EE clipboard round-trip.
    ft_cli
        .send_clipboard("hello-quantum-clipboard")
        .await
        .expect("E2EE clipboard");
    let notice = tokio::time::timeout(Duration::from_secs(2), cb_rx.recv())
        .await
        .unwrap()
        .unwrap();
    assert_eq!(notice.text, "hello-quantum-clipboard");

    ctrl.shutdown().await;
}

fn sample_15kb_h264_keyframe() -> EncodedVideoFrame {
    let mut data = Vec::with_capacity(15_400);
    data.extend_from_slice(&[0x00, 0x00, 0x00, 0x01, 0x67, 0x42, 0xE0, 0x1E, 0xAA, 0xBB]);
    data.extend_from_slice(&[0x00, 0x00, 0x00, 0x01, 0x68, 0xCE, 0x3C, 0x80]);
    data.extend_from_slice(&[0x00, 0x00, 0x00, 0x01, 0x65]);
    data.extend((0..15_360).map(|i| (0x20 + (i % 0x70)) as u8));
    EncodedVideoFrame {
        codec: VideoCodec::H264,
        is_keyframe: true,
        pts_us: 200_000,
        width: 1280,
        height: 720,
        data,
    }
}

#[tokio::test]
async fn multi_packet_15kb_h264_roundtrip_all_protocols() {
    let frame = sample_15kb_h264_keyframe();

    // 1. RTSP TCP Interleaved & UDP Unicast
    for mode in [
        RtspTransportMode::TcpInterleaved,
        RtspTransportMode::UdpUnicast,
    ] {
        let mut cfg = loopback_config(StreamingProtocol::Rtsp, SecurityMode::Open);
        cfg.rtsp.transport_mode = mode;
        let sessions = Arc::new(SessionRegistry::new());
        let mut server = RtspTransport::new(cfg.clone(), sessions.clone());
        let uri = server.start_server().await.unwrap();
        let mut client = RtspTransport::new(cfg, sessions);
        client.connect_client(&uri, None).await.unwrap();
        let mut rx = client.take_media_receiver().unwrap();
        tokio::time::sleep(Duration::from_millis(80)).await;
        server.send_video_nalu(&frame).await.unwrap();
        let got = tokio::time::timeout(Duration::from_secs(3), async {
            loop {
                if let Some(ReceivedMedia::Video(v)) = rx.recv().await {
                    return v;
                }
            }
        })
        .await
        .unwrap_or_else(|_| panic!("15 KB H.264 timeout on RTSP {mode:?}"));
        assert_eq!(got.data, frame.data, "RTSP {mode:?} byte-exact 15 KB");
        client.shutdown().await.unwrap();
        server.shutdown().await.unwrap();
    }

    // 2. WebRTC WHEP
    let cfg = loopback_config(StreamingProtocol::WebRtc, SecurityMode::Open);
    let mut server = WebRtcTransport::new(cfg.clone());
    let uri = server.start_server().await.unwrap();
    let mut client = WebRtcTransport::new(cfg);
    client.connect_client(&uri, None).await.unwrap();
    let mut rx = client.take_media_receiver().unwrap();
    let got = tokio::time::timeout(Duration::from_secs(5), async {
        let mut idx = 0i64;
        loop {
            let mut f = frame.clone();
            f.pts_us = 200_000 + idx * 33_333;
            idx += 1;
            let _ = server.send_video_nalu(&f).await;
            if let Ok(Some(ReceivedMedia::Video(v))) =
                tokio::time::timeout(Duration::from_millis(120), rx.recv()).await
            {
                if v.data.len() >= 15_360 {
                    return v;
                }
            }
        }
    })
    .await
    .expect("15 KB H.264 timeout on WebRTC WHEP");
    assert_eq!(got.data, frame.data, "WebRTC WHEP byte-exact 15 KB");
    client.shutdown().await.unwrap();
    server.shutdown().await.unwrap();

    // 3. SRT Open MPEG-TS
    let cfg = loopback_config(StreamingProtocol::Srt, SecurityMode::Open);
    let sessions = Arc::new(SessionRegistry::new());
    let mut server = SrtTransport::new(cfg.clone(), sessions.clone());
    let uri = server.start_server().await.unwrap();
    let mut client = SrtTransport::new(cfg, sessions);
    client.connect_client(&uri, None).await.unwrap();
    let mut rx = client.take_media_receiver().unwrap();
    let got = tokio::time::timeout(Duration::from_secs(4), async {
        let mut idx = 0i64;
        loop {
            let mut f = frame.clone();
            f.pts_us = 200_000 + idx * 33_333;
            idx += 1;
            let _ = server.send_video_nalu(&f).await;
            if let Ok(Some(ReceivedMedia::Video(v))) =
                tokio::time::timeout(Duration::from_millis(120), rx.recv()).await
            {
                if v.data.len() >= 15_360 {
                    return v;
                }
            }
        }
    })
    .await
    .expect("15 KB H.264 timeout on SRT Open");
    assert_eq!(got.data, frame.data, "SRT Open byte-exact 15 KB");
    client.shutdown().await.unwrap();
    server.shutdown().await.unwrap();
}

#[tokio::test]
async fn webrtc_nack_recovers_under_packet_loss() {
    let mut cfg = loopback_config(StreamingProtocol::WebRtc, SecurityMode::Open);
    cfg.impairment = Some(NetworkImpairment::from_pct_ms(5.0, 2.0, 1.0, 42));
    let mut server = WebRtcTransport::new(cfg.clone());
    let uri = server.start_server().await.unwrap();

    let mut client_cfg = cfg.clone();
    client_cfg.impairment = None;
    let mut client = WebRtcTransport::new(client_cfg);
    client.connect_client(&uri, None).await.unwrap();
    let mut rx = client.take_media_receiver().unwrap();

    let frame = sample_15kb_h264_keyframe();
    let warmed = tokio::time::timeout(Duration::from_secs(5), async {
        let mut idx = 0i64;
        loop {
            let mut f = frame.clone();
            f.pts_us = idx * 33_333;
            idx += 1;
            let _ = server.send_video_nalu(&f).await;
            if let Ok(Some(ReceivedMedia::Video(v))) =
                tokio::time::timeout(Duration::from_millis(100), rx.recv()).await
            {
                if v.data.len() >= 15_360 {
                    return true;
                }
            }
        }
    })
    .await
    .unwrap_or(false);
    assert!(warmed, "WebRTC warmup frame must arrive under 5% loss");

    let mut received = 0usize;
    let send_count = 20usize;
    for i in 1..=send_count {
        let mut f = frame.clone();
        f.pts_us = 1_000_000 + (i as i64) * 33_333;
        let _ = server.send_video_nalu(&f).await;
        tokio::time::sleep(Duration::from_millis(33)).await;
    }
    let deadline = tokio::time::Instant::now() + Duration::from_millis(600);
    while tokio::time::Instant::now() < deadline {
        if let Ok(Some(ReceivedMedia::Video(v))) =
            tokio::time::timeout(Duration::from_millis(80), rx.recv()).await
        {
            if v.data.len() >= 15_360 {
                received += 1;
            }
        }
    }
    assert!(
        received >= 10,
        "WebRTC RTX/NACK must recover majority of 15 KB frames under 5% loss (got {received}/{send_count})"
    );
    client.shutdown().await.unwrap();
    server.shutdown().await.unwrap();
}

#[tokio::test]
async fn otp_single_use_and_pair_rate_limit() {
    let cfg = loopback_config(StreamingProtocol::Rtsp, SecurityMode::ZeroTrustPqc);
    let server_crypto = Arc::new(Mutex::new(CryptoService::new("rl-server")));
    let sessions = Arc::new(SessionRegistry::new());
    let mut ctrl = PqcControlServer::with_generated_cert(
        "Phone",
        "rl-server",
        cfg,
        server_crypto.clone(),
        sessions,
    )
    .unwrap();
    let addr = ctrl.start().await.unwrap();
    let cli = ControlClient::new(addr, None);

    // 1. Single-use OTP: first pair succeeds, second with same OTP is rejected.
    let qr = server_crypto.lock().await.create_qr_pairing_payload(
        "Phone",
        vec!["127.0.0.1".into()],
        addr.port(),
    );
    let mut cli_crypto = CryptoService::new("rl-desktop");
    cli.pair_with_otp(&mut cli_crypto, "Desktop", &qr.otp_token, addr.port())
        .await
        .expect("first pair with valid OTP must succeed");

    let mut second_crypto = CryptoService::new("rl-attacker");
    let replay_err = cli
        .pair_with_otp(&mut second_crypto, "Attacker", &qr.otp_token, addr.port())
        .await;
    assert!(
        matches!(
            replay_err,
            Err(koestream_transport::TransportError::Forbidden(_))
        ),
        "reused OTP must be rejected with 403 Forbidden"
    );

    // 2. Rate-limit: 5 failed attempts from same IP trigger HTTP 429 on 6th attempt.
    let bad_body = serde_json::json!({
        "peer_id": "bad",
        "computer_name": "Bad",
        "otp_token": "000000",
        "x25519_pub_hex": hex::encode(second_crypto.public_keys().x25519_pub),
        "mlkem768_commit_hex": hex::encode(second_crypto.public_keys().mlkem768_pub_hash),
        "signaling_port": addr.port(),
    });
    let raw = serde_json::to_vec(&bad_body).unwrap();
    for _ in 0..4 {
        let resp = cli
            .send_request(
                "POST",
                "/api/pair",
                &[("Content-Type", "application/json")],
                &raw,
            )
            .await
            .unwrap();
        assert_eq!(resp.status, 403);
    }
    let blocked = cli
        .send_request(
            "POST",
            "/api/pair",
            &[("Content-Type", "application/json")],
            &raw,
        )
        .await
        .unwrap();
    assert_eq!(blocked.status, 429);

    ctrl.shutdown().await;
}

#[tokio::test]
async fn file_transfer_sanitizes_transfer_id_and_enforces_size_limit() {
    assert!(koestream_transport::sanitize_transfer_id("../escape").is_err());
    assert!(koestream_transport::sanitize_transfer_id("").is_err());
    assert!(koestream_transport::sanitize_transfer_id("a/b").is_err());
    assert!(koestream_transport::sanitize_transfer_id("a\0b").is_err());
    assert_eq!(
        koestream_transport::sanitize_transfer_id("abc_123-XYZ").unwrap(),
        "abc_123-XYZ"
    );

    let downloads_dir = tempfile::tempdir().unwrap();
    let cfg = loopback_config(StreamingProtocol::Rtsp, SecurityMode::ZeroTrustPqc);
    let server_crypto = Arc::new(Mutex::new(CryptoService::new("ft-sec-srv")));
    let sessions = Arc::new(SessionRegistry::new());
    let mut ctrl = PqcControlServer::with_generated_cert(
        "Phone",
        "ft-sec-srv",
        cfg,
        server_crypto.clone(),
        sessions,
    )
    .unwrap();
    let receiver = Arc::new(FileTransferReceiver::new(
        downloads_dir.path().to_path_buf(),
        false,
        None,
    ));
    ctrl.set_file_handler(receiver.control_handler()).await;
    let addr = ctrl.start().await.unwrap();

    let qr = server_crypto.lock().await.create_qr_pairing_payload(
        "Phone",
        vec!["127.0.0.1".into()],
        addr.port(),
    );
    let cli = ControlClient::new(addr, None);
    let mut cli_crypto = CryptoService::new("ft-sec-cli");
    cli.pair_with_otp(&mut cli_crypto, "Desktop", &qr.otp_token, addr.port())
        .await
        .unwrap();
    let session = cli.connect_pqc(&cli_crypto).await.unwrap();
    let token = session.session_token;
    let control_key = session.session_keys.unwrap().control_key;

    // 1. Traversal transfer_id rejected with 400.
    let bad_init = serde_json::to_vec(&serde_json::json!({
        "transfer_id": "../evil",
        "peer_id": "ft-sec-cli",
        "peer_name": "Desktop",
        "file_name": "test.bin",
        "relative_path": "test.bin",
        "total_bytes": 4,
        "expected_sha256": "",
        "file_index": 1,
        "total_files_count": 1,
    }))
    .unwrap();
    let resp = cli
        .send_request(
            "POST",
            "/api/file/init",
            &[
                ("Content-Type", "application/json"),
                (koestream_transport::SESSION_TOKEN_HEADER, &token),
            ],
            &bad_init,
        )
        .await
        .unwrap();
    assert_eq!(resp.status, 400);

    // 2. Oversized chunk exceeding total_bytes fails with 413 and removes .part file.
    let ok_init = serde_json::to_vec(&serde_json::json!({
        "transfer_id": "size_check_01",
        "peer_id": "ft-sec-cli",
        "peer_name": "Desktop",
        "file_name": "small.bin",
        "relative_path": "small.bin",
        "total_bytes": 4,
        "expected_sha256": "",
        "file_index": 1,
        "total_files_count": 1,
    }))
    .unwrap();
    let init_resp = cli
        .send_request(
            "POST",
            "/api/file/init",
            &[
                ("Content-Type", "application/json"),
                (koestream_transport::SESSION_TOKEN_HEADER, &token),
            ],
            &ok_init,
        )
        .await
        .unwrap();
    assert_eq!(init_resp.status, 200);

    let enc = koestream_crypto::encrypt_generic_payload(&control_key, &[0xAAu8; 16]).unwrap();
    let chunk_resp = cli
        .send_request(
            "POST",
            "/api/file/chunk",
            &[
                ("Content-Type", "application/octet-stream"),
                (koestream_transport::SESSION_TOKEN_HEADER, &token),
                ("X-Transfer-Id", "size_check_01"),
            ],
            &enc,
        )
        .await
        .unwrap();
    assert_eq!(chunk_resp.status, 413);
    assert!(!downloads_dir
        .path()
        .join(".koestream-size_check_01.part")
        .exists());

    ctrl.shutdown().await;
}

#[tokio::test]
async fn control_ping_endpoint_returns_200() {
    let cfg = loopback_config(StreamingProtocol::Rtsp, SecurityMode::ZeroTrustPqc);
    let srv_crypto = Arc::new(Mutex::new(CryptoService::new("ping-srv")));
    let sessions = Arc::new(SessionRegistry::new());
    let mut srv =
        PqcControlServer::with_generated_cert("Ping", "ping-srv", cfg, srv_crypto, sessions)
            .unwrap();
    let addr = srv.start().await.unwrap();

    let cli = ControlClient::new(addr, Some(srv.certificate().cert_sha256));
    cli.ping()
        .await
        .expect("GET /api/ping should return 200 OK");
    // Second ping reuses cached ClientConfig.
    cli.ping()
        .await
        .expect("cached TLS ping should return 200 OK");

    srv.shutdown().await;
}

#[tokio::test]
async fn file_transfer_stream_v1_roundtrip_and_throughput() {
    use std::sync::atomic::AtomicBool;
    use std::time::Instant;

    let src_dir = tempfile::tempdir().unwrap();
    let downloads_dir = tempfile::tempdir().unwrap();
    let src_file = src_dir.path().join("big_payload.bin");

    // Generate 16 MB deterministic payload.
    let total_bytes: usize = 16 * 1024 * 1024;
    let mut data = vec![0u8; total_bytes];
    for (i, b) in data.iter_mut().enumerate() {
        *b = ((i.wrapping_mul(31) ^ (i >> 8)) & 0xFF) as u8;
    }
    std::fs::write(&src_file, &data).unwrap();

    let cfg = loopback_config(StreamingProtocol::Rtsp, SecurityMode::ZeroTrustPqc);
    let srv_crypto = Arc::new(Mutex::new(CryptoService::new("stream-srv")));
    let sessions = Arc::new(SessionRegistry::new());
    let mut srv = PqcControlServer::with_generated_cert(
        "Receiver",
        "stream-srv",
        cfg,
        srv_crypto.clone(),
        sessions,
    )
    .unwrap();
    let receiver = Arc::new(FileTransferReceiver::new(
        downloads_dir.path().to_path_buf(),
        false,
        None,
    ));
    srv.set_file_handler(receiver.control_handler()).await;
    srv.set_file_stream_handler(receiver.stream_handler()).await;
    let addr = srv.start().await.unwrap();

    let qr = srv_crypto.lock().await.create_qr_pairing_payload(
        "Receiver",
        vec!["127.0.0.1".into()],
        addr.port(),
    );
    let cli = ControlClient::new(addr, Some(srv.certificate().cert_sha256));
    let mut cli_crypto = CryptoService::new("stream-cli");
    cli.pair_with_otp(&mut cli_crypto, "Sender", &qr.otp_token, addr.port())
        .await
        .unwrap();
    let session = cli.connect_pqc(&cli_crypto).await.unwrap();
    let ft_cli = FileTransferClient::new(
        cli,
        session.session_token,
        session.session_keys.unwrap().control_key,
        "stream-cli",
        "Sender",
    );

    let cancel = AtomicBool::new(false);
    let mut progress_calls = 0usize;
    let mut last_sent = 0u64;
    let t0 = Instant::now();
    let sha = ft_cli
        .send_file_in_batch_with_progress(
            &src_file,
            "big_payload.bin",
            2,
            5,
            Some(&cancel),
            |sent, total, _bps| {
                progress_calls += 1;
                last_sent = sent;
                assert_eq!(total, total_bytes as u64);
            },
        )
        .await
        .expect("stream v1 transfer");
    let elapsed_s = t0.elapsed().as_secs_f64().max(0.001);
    let mb_per_s = (total_bytes as f64 / (1024.0 * 1024.0)) / elapsed_s;
    eprintln!("[stream_v1 16MB loopback] {mb_per_s:.1} MB/s in {elapsed_s:.3}s ({progress_calls} progress callbacks)");

    assert_eq!(last_sent, total_bytes as u64);
    assert!(progress_calls >= 2, "expected initial + final progress");
    assert!(
        progress_calls < 64,
        "progress callbacks should be throttled (got {progress_calls})"
    );
    let saved = downloads_dir.path().join("big_payload.bin");
    let saved_bytes = std::fs::read(&saved).expect("saved file");
    assert_eq!(saved_bytes.len(), total_bytes);
    assert_eq!(saved_bytes, data);
    assert_eq!(sha.len(), 64);

    // Ensure receiver recorded batch index 2/5.
    let final_prog = receiver.subscribe_progress().borrow().clone().unwrap();
    assert_eq!(final_prog.current_file_index, 2);
    assert_eq!(final_prog.total_files_count, 5);

    srv.shutdown().await;
}

#[tokio::test]
async fn file_transfer_stream_v1_cancel_cleans_part_file() {
    use std::sync::atomic::AtomicBool;

    let src_dir = tempfile::tempdir().unwrap();
    let downloads_dir = tempfile::tempdir().unwrap();
    let src_file = src_dir.path().join("cancel_me.bin");
    std::fs::write(&src_file, vec![0x5Au8; 2 * 1024 * 1024]).unwrap();

    let cfg = loopback_config(StreamingProtocol::Rtsp, SecurityMode::ZeroTrustPqc);
    let srv_crypto = Arc::new(Mutex::new(CryptoService::new("cancel-srv")));
    let sessions = Arc::new(SessionRegistry::new());
    let mut srv = PqcControlServer::with_generated_cert(
        "Receiver",
        "cancel-srv",
        cfg,
        srv_crypto.clone(),
        sessions,
    )
    .unwrap();
    let receiver = Arc::new(FileTransferReceiver::new(
        downloads_dir.path().to_path_buf(),
        false,
        None,
    ));
    srv.set_file_handler(receiver.control_handler()).await;
    srv.set_file_stream_handler(receiver.stream_handler()).await;
    let addr = srv.start().await.unwrap();

    let qr = srv_crypto.lock().await.create_qr_pairing_payload(
        "Receiver",
        vec!["127.0.0.1".into()],
        addr.port(),
    );
    let cli = ControlClient::new(addr, Some(srv.certificate().cert_sha256));
    let mut cli_crypto = CryptoService::new("cancel-cli");
    cli.pair_with_otp(&mut cli_crypto, "Sender", &qr.otp_token, addr.port())
        .await
        .unwrap();
    let session = cli.connect_pqc(&cli_crypto).await.unwrap();
    let ft_cli = FileTransferClient::new(
        cli,
        session.session_token,
        session.session_keys.unwrap().control_key,
        "cancel-cli",
        "Sender",
    );

    let cancel = AtomicBool::new(true);
    let res = ft_cli
        .send_file(&src_file, "cancel_me.bin", Some(&cancel))
        .await;
    assert!(res.is_err());

    // Give server a moment to remove the .part file.
    tokio::time::sleep(Duration::from_millis(80)).await;
    let remaining: Vec<_> = std::fs::read_dir(downloads_dir.path())
        .unwrap()
        .flatten()
        .collect();
    assert!(
        remaining.is_empty(),
        "expected no leftover files after cancel, found: {remaining:?}"
    );

    srv.shutdown().await;
}

#[tokio::test]
async fn file_transfer_stream_v1_corrupt_sha256_rejected() {
    use tokio::io::AsyncWriteExt;

    let downloads_dir = tempfile::tempdir().unwrap();
    let cfg = loopback_config(StreamingProtocol::Rtsp, SecurityMode::ZeroTrustPqc);
    let srv_crypto = Arc::new(Mutex::new(CryptoService::new("sha-srv")));
    let sessions = Arc::new(SessionRegistry::new());
    let mut srv = PqcControlServer::with_generated_cert(
        "Receiver",
        "sha-srv",
        cfg,
        srv_crypto.clone(),
        sessions,
    )
    .unwrap();
    let receiver = Arc::new(FileTransferReceiver::new(
        downloads_dir.path().to_path_buf(),
        false,
        None,
    ));
    srv.set_file_handler(receiver.control_handler()).await;
    srv.set_file_stream_handler(receiver.stream_handler()).await;
    let addr = srv.start().await.unwrap();

    let qr = srv_crypto.lock().await.create_qr_pairing_payload(
        "Receiver",
        vec!["127.0.0.1".into()],
        addr.port(),
    );
    let cli = ControlClient::new(addr, Some(srv.certificate().cert_sha256));
    let mut cli_crypto = CryptoService::new("sha-cli");
    cli.pair_with_otp(&mut cli_crypto, "Sender", &qr.otp_token, addr.port())
        .await
        .unwrap();
    let session = cli.connect_pqc(&cli_crypto).await.unwrap();
    let token = session.session_token;
    let control_key = session.session_keys.unwrap().control_key;

    let init_body = serde_json::to_vec(&serde_json::json!({
        "transfer_id": "corrupt_sha_01",
        "peer_id": "sha-cli",
        "peer_name": "Sender",
        "file_name": "bad.bin",
        "relative_path": "bad.bin",
        "total_bytes": 16,
        "expected_sha256": "",
        "file_index": 1,
        "total_files_count": 1,
    }))
    .unwrap();
    let init_resp = cli
        .send_request(
            "POST",
            "/api/file/init",
            &[
                ("Content-Type", "application/json"),
                (koestream_transport::SESSION_TOKEN_HEADER, &token),
            ],
            &init_body,
        )
        .await
        .unwrap();
    assert_eq!(init_resp.status, 200);
    let init_json: serde_json::Value = serde_json::from_slice(&init_resp.body).unwrap();
    assert_eq!(
        init_json.get("stream_v1").and_then(|v| v.as_bool()),
        Some(true)
    );

    let mut tls = cli.open_tls_stream().await.unwrap();
    let head = format!(
        "POST /api/file/stream HTTP/1.1\r\nHost: {addr}\r\nContent-Type: application/octet-stream\r\nX-KoeStream-Token: {token}\r\nX-Transfer-Id: corrupt_sha_01\r\nConnection: close\r\n\r\n"
    );
    tls.write_all(head.as_bytes()).await.unwrap();

    let cipher = koestream_crypto::StreamChunkCipher::new_sender(&control_key);
    let mut enc = Vec::new();
    cipher.encrypt_into(0, &[0x42u8; 16], &mut enc).unwrap();
    let mut hdr = [0u8; 5];
    hdr[0] = 0x01;
    hdr[1..5].copy_from_slice(&(enc.len() as u32).to_be_bytes());
    tls.write_all(&hdr).await.unwrap();
    tls.write_all(&enc).await.unwrap();

    // Send wrong SHA-256 in FINISH frame.
    let mut finish_hdr = [0u8; 5];
    finish_hdr[0] = 0x02;
    finish_hdr[1..5].copy_from_slice(&(32u32).to_be_bytes());
    tls.write_all(&finish_hdr).await.unwrap();
    tls.write_all(&[0xFFu8; 32]).await.unwrap();
    tls.flush().await.unwrap();

    let resp = koestream_transport::control::read_http_response(&mut tls)
        .await
        .unwrap();
    assert_eq!(resp.status, 422);
    assert!(!downloads_dir
        .path()
        .join(".koestream-corrupt_sha_01.part")
        .exists());
    assert!(!downloads_dir.path().join("bad.bin").exists());

    srv.shutdown().await;
}

#[tokio::test]
async fn rtsp_server_live_active_clients_interleaved_rtcp_and_disconnect_cleanup() {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpStream;

    async fn read_rtsp_head(stream: &mut TcpStream) -> String {
        let mut buf = Vec::new();
        let mut tmp = [0u8; 1024];
        loop {
            let n = tokio::time::timeout(Duration::from_secs(2), stream.read(&mut tmp))
                .await
                .expect("rtsp read timeout")
                .expect("rtsp read io");
            assert!(n > 0, "unexpected EOF waiting for RTSP response");
            buf.extend_from_slice(&tmp[..n]);
            if let Some(pos) = buf.windows(4).position(|w| w == b"\r\n\r\n") {
                return String::from_utf8_lossy(&buf[..pos + 4]).to_string();
            }
        }
    }

    let mut srv_cfg = loopback_config(StreamingProtocol::Rtsp, SecurityMode::Open);
    srv_cfg.rtsp.transport_mode = RtspTransportMode::TcpInterleaved;
    let sessions = Arc::new(SessionRegistry::new());
    let mut server = RtspTransport::new(srv_cfg, sessions);
    let uri = server.start_server().await.expect("rtsp start");
    let port = server.bound_port();
    assert_eq!(server.stats().active_clients, 0);

    // 1. Connect raw RTSP TCP interleaved client (like OBS/FFmpeg/VLC).
    let mut tcp = TcpStream::connect(("127.0.0.1", port)).await.unwrap();

    // OPTIONS advertises GET_PARAMETER
    tcp.write_all(format!("OPTIONS {uri} RTSP/1.0\r\nCSeq: 1\r\n\r\n").as_bytes())
        .await
        .unwrap();
    let opt_resp = read_rtsp_head(&mut tcp).await;
    assert!(opt_resp.contains("200 OK"), "OPTIONS resp: {opt_resp}");
    assert!(
        opt_resp.contains("GET_PARAMETER"),
        "OPTIONS Public should advertise GET_PARAMETER: {opt_resp}"
    );

    // SETUP (TCP interleaved)
    tcp.write_all(
        format!(
            "SETUP {uri}/trackID=0 RTSP/1.0\r\nCSeq: 2\r\nTransport: RTP/AVP/TCP;unicast;interleaved=0-1\r\n\r\n"
        )
        .as_bytes(),
    )
    .await
    .unwrap();
    let setup_resp = read_rtsp_head(&mut tcp).await;
    assert!(setup_resp.contains("200 OK"), "SETUP resp: {setup_resp}");
    let session_id = setup_resp
        .lines()
        .find_map(|l| l.strip_prefix("Session:").map(|s| s.trim().to_string()))
        .expect("Session header");

    // PLAY -> active_clients becomes 1 even with zero outbound media frames
    tcp.write_all(
        format!("PLAY {uri} RTSP/1.0\r\nCSeq: 3\r\nSession: {session_id}\r\n\r\n").as_bytes(),
    )
    .await
    .unwrap();
    let play_resp = read_rtsp_head(&mut tcp).await;
    assert!(play_resp.contains("200 OK"), "PLAY resp: {play_resp}");
    assert_eq!(server.stats().active_clients, 1);

    // Send binary interleaved RTCP Receiver Report (non-UTF8 bytes) followed by GET_PARAMETER keepalive.
    let mut rtcp_and_keepalive = Vec::new();
    rtcp_and_keepalive.extend_from_slice(&[
        b'$', 1, 0, 8, 0x80, 0xC9, 0x00, 0x01, 0xDE, 0xAD, 0xBE, 0xEF,
    ]);
    rtcp_and_keepalive.extend_from_slice(
        format!("GET_PARAMETER {uri} RTSP/1.0\r\nCSeq: 4\r\nSession: {session_id}\r\n\r\n")
            .as_bytes(),
    );
    tcp.write_all(&rtcp_and_keepalive).await.unwrap();
    let gp_resp = read_rtsp_head(&mut tcp).await;
    assert!(
        gp_resp.contains("200 OK"),
        "GET_PARAMETER after binary RTCP must succeed: {gp_resp}"
    );
    assert_eq!(server.stats().active_clients, 1);

    // TEARDOWN cleans up active_clients -> 0
    tcp.write_all(
        format!("TEARDOWN {uri} RTSP/1.0\r\nCSeq: 5\r\nSession: {session_id}\r\n\r\n").as_bytes(),
    )
    .await
    .unwrap();
    let td_resp = read_rtsp_head(&mut tcp).await;
    assert!(td_resp.contains("200 OK"), "TEARDOWN resp: {td_resp}");
    drop(tcp);

    let deadline = tokio::time::Instant::now() + Duration::from_secs(2);
    while server.stats().active_clients != 0 && tokio::time::Instant::now() < deadline {
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
    assert_eq!(
        server.stats().active_clients,
        0,
        "RTSP active_clients must drop to 0 after TEARDOWN"
    );

    // 2. Abrupt EOF disconnect without TEARDOWN also cleans up active_clients -> 0
    let mut tcp2 = TcpStream::connect(("127.0.0.1", port)).await.unwrap();
    tcp2.write_all(
        format!(
            "SETUP {uri}/trackID=0 RTSP/1.0\r\nCSeq: 1\r\nTransport: RTP/AVP/TCP;unicast;interleaved=0-1\r\n\r\n"
        )
        .as_bytes(),
    )
    .await
    .unwrap();
    let _ = read_rtsp_head(&mut tcp2).await;
    tcp2.write_all(format!("PLAY {uri} RTSP/1.0\r\nCSeq: 2\r\n\r\n").as_bytes())
        .await
        .unwrap();
    let _ = read_rtsp_head(&mut tcp2).await;
    assert_eq!(server.stats().active_clients, 1);

    drop(tcp2);
    let deadline = tokio::time::Instant::now() + Duration::from_secs(2);
    while server.stats().active_clients != 0 && tokio::time::Instant::now() < deadline {
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
    assert_eq!(
        server.stats().active_clients,
        0,
        "RTSP active_clients must drop to 0 after abrupt EOF"
    );

    server.shutdown().await.unwrap();
}

#[tokio::test]
async fn srt_server_live_active_clients_and_idle_disconnect_cleanup() {
    let srv_cfg = loopback_config(StreamingProtocol::Srt, SecurityMode::Open);
    let sessions = Arc::new(SessionRegistry::new());
    let mut server = SrtTransport::new(srv_cfg.clone(), sessions.clone());
    let uri = server.start_server().await.expect("srt start");
    assert_eq!(server.stats().active_clients, 0);

    let mut client = SrtTransport::new(srv_cfg, sessions);
    client
        .connect_client(&uri, None)
        .await
        .expect("srt client connect");

    // No media frames sent: active_clients must still reflect 1.
    let deadline = tokio::time::Instant::now() + Duration::from_secs(2);
    while server.stats().active_clients != 1 && tokio::time::Instant::now() < deadline {
        tokio::time::sleep(Duration::from_millis(25)).await;
    }
    assert_eq!(
        server.stats().active_clients,
        1,
        "SRT active_clients should be 1 immediately after connect without sending media"
    );

    // Disconnect client while idle (no media frames sent): active_clients must drop to 0.
    client.shutdown().await.unwrap();

    let deadline = tokio::time::Instant::now() + Duration::from_secs(4);
    while server.stats().active_clients != 0 && tokio::time::Instant::now() < deadline {
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    assert_eq!(
        server.stats().active_clients,
        0,
        "SRT active_clients must drop to 0 on idle client disconnect"
    );

    server.shutdown().await.unwrap();
}

#[tokio::test]
async fn webrtc_server_live_active_clients_without_media_frames() {
    let srv_cfg = loopback_config(StreamingProtocol::WebRtc, SecurityMode::Open);
    let mut server = WebRtcTransport::new(srv_cfg.clone());
    let uri = server.start_server().await.expect("whep start");
    assert_eq!(server.stats().active_clients, 0);

    let mut client = WebRtcTransport::new(srv_cfg);
    client
        .connect_client(&uri, None)
        .await
        .expect("whep client connect");

    let deadline = tokio::time::Instant::now() + Duration::from_secs(2);
    while server.stats().active_clients != 1 && tokio::time::Instant::now() < deadline {
        tokio::time::sleep(Duration::from_millis(25)).await;
    }
    assert_eq!(
        server.stats().active_clients,
        1,
        "WebRTC active_clients should be 1 immediately after connect without sending media"
    );

    client.shutdown().await.unwrap();

    let deadline = tokio::time::Instant::now() + Duration::from_secs(2);
    while server.stats().active_clients != 0 && tokio::time::Instant::now() < deadline {
        tokio::time::sleep(Duration::from_millis(25)).await;
    }
    assert_eq!(
        server.stats().active_clients,
        0,
        "WebRTC active_clients must drop to 0 after WHEP DELETE / shutdown"
    );

    server.shutdown().await.unwrap();
}

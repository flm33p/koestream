use koestream_ffi::models::{
    FfiAudioCodec, FfiAudioFrameDuration, FfiRtspTransportMode, FfiRtspVersionPolicy,
    FfiSecurityMode, FfiStreamConfig, FfiStreamingProtocol, FfiVideoCodec,
    FfiWebRtcCongestionControl, FfiWebRtcJitterTarget,
};
use koestream_ffi::runtime::runtime;

static GLOBAL_RT_LOCK: std::sync::Mutex<()> = std::sync::Mutex::new(());

fn sample_config(protocol: FfiStreamingProtocol, mode: FfiSecurityMode) -> FfiStreamConfig {
    FfiStreamConfig {
        protocol,
        security_mode: mode,
        control_port: 0,
        rtsp_port: 0,
        srt_port: 0,
        whep_http_port: 0,
        video_codec: FfiVideoCodec::H264,
        width: 1280,
        height: 720,
        fps: 30,
        video_bitrate_bps: 4_000_000,
        gop_seconds: 1.0,
        camera_lens: "back_main".to_string(),
        torch_enabled: false,
        mirror_horizontal: false,
        audio_only: false,
        mic_enabled: true,
        noise_suppression: true,
        audio_codec: FfiAudioCodec::Opus,
        audio_frame_duration: FfiAudioFrameDuration::Ms20,
        audio_bitrate_bps: 128_000,
        audio_inband_fec: true,
        is_usb_session: false,
        require_pqc_over_usb: false,
        webrtc_cc: FfiWebRtcCongestionControl::AdaptiveGcc,
        webrtc_nack_pli: true,
        webrtc_jitter: FfiWebRtcJitterTarget::Balanced40ms,
        webrtc_sframe_pqc: true,
        webrtc_host_only_ice: true,
        rtsp_transport: FfiRtspTransportMode::UdpUnicast,
        rtsp_version_policy: FfiRtspVersionPolicy::Auto,
        rtsp_stream_path: "/live".to_string(),
        rtsp_open_auth_enabled: false,
        rtsp_open_auth_user: String::new(),
        rtsp_open_auth_pass: String::new(),
        srt_latency_ms: 40,
        srt_arq_overhead_pct: 25,
        srt_tlpktdrop: true,
        srt_open_passphrase: String::new(),
    }
}

#[test]
fn ffi_init_qr_and_uri_matrix() {
    let _guard = GLOBAL_RT_LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let rt = runtime();
    let info = rt
        .init_node("ffi-test-node".to_string(), "FFI Test".to_string())
        .expect("init_node");
    assert_eq!(info.peer_id, "ffi-test-node");
    assert_eq!(info.x25519_pub_hex.len(), 64);
    assert_eq!(info.mlkem768_commit_hex.len(), 64);

    let qr = rt.generate_qr_pairing(0).expect("generate_qr_pairing");
    assert!(
        qr.signaling_port > 0,
        "pairing server must bind a real port"
    );
    let parsed = rt.parse_qr_pairing_uri(&qr.qr_uri).expect("parse_qr");
    assert_eq!(parsed.otp_token, qr.otp_token);
    assert_eq!(parsed.peer_id, "ffi-test-node");
    assert_eq!(parsed.signaling_port, qr.signaling_port);

    // Verify a remote client can complete mutual TLS 1.3 PQC pairing against the bound server.
    let mut remote_crypto = koestream_crypto::CryptoService::new("remote-phone-test");
    let client = koestream_transport::ControlClient::new(
        std::net::SocketAddr::from(([127, 0, 0, 1], qr.signaling_port)),
        None,
    );
    let pair_resp = rt
        .block_on(client.pair_with_otp(
            &mut remote_crypto,
            "Phone Test",
            &qr.otp_token,
            qr.signaling_port,
        ))
        .expect("pair_with_otp against generate_qr_pairing server");
    assert_eq!(pair_resp.peer_id, "ffi-test-node");

    let mut cfg = sample_config(FfiStreamingProtocol::WebRtc, FfiSecurityMode::Open);
    cfg.whep_http_port = 8768;
    assert_eq!(
        rt.compute_active_uri(&cfg, Some("192.168.1.5")),
        "http://192.168.1.5:8768/whep"
    );

    cfg.security_mode = FfiSecurityMode::ZeroTrustPqc;
    cfg.control_port = 8765;
    assert_eq!(
        rt.compute_active_uri(&cfg, Some("192.168.1.5")),
        "koestream+webrtc://192.168.1.5:8765"
    );

    cfg.protocol = FfiStreamingProtocol::Rtsp;
    cfg.rtsp_port = 8554;
    assert_eq!(
        rt.compute_active_uri(&cfg, Some("192.168.1.5")),
        "rtsps://192.168.1.5:8554/live"
    );

    cfg.protocol = FfiStreamingProtocol::Srt;
    cfg.srt_port = 9000;
    assert_eq!(
        rt.compute_active_uri(&cfg, Some("192.168.1.5")),
        "koestream+srt://192.168.1.5:9000"
    );
}

#[test]
fn ffi_server_lifecycle_and_controls() {
    let _guard = GLOBAL_RT_LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let rt = runtime();
    let cfg = sample_config(FfiStreamingProtocol::Rtsp, FfiSecurityMode::Open);
    let uri = rt.start_mobile_server(cfg).expect("start rtsp open");
    assert!(uri.starts_with("rtsp://"));

    rt.set_preview_enabled(true);
    rt.set_video_transforms(1, true, false);
    rt.set_audio_controls(80, false, false);
    rt.set_preview_enabled(false);

    let status = rt.virtual_driver_status();
    assert!(!status.vcam_backend_name.is_empty());

    rt.stop_mobile_server();
}

#[test]
fn ffi_open_mode_allows_media_but_blocks_unpaired_clipboard_and_pqc_allows_clipboard() {
    use koestream_crypto::CryptoService;
    use koestream_transport::{
        ControlClient, FileTransferClient, FileTransferReceiver, PqcControlServer, SessionRegistry,
        TransportConfig,
    };
    use std::sync::Arc;
    use tokio::sync::Mutex;

    let rt = runtime();
    rt.block_on(async {
        let server_crypto = Arc::new(Mutex::new(CryptoService::new("server-open-test")));
        let sessions = Arc::new(SessionRegistry::new());
        let tc = TransportConfig {
            advertised_ip: "127.0.0.1".to_string(),
            control_port: 0,
            security_mode: koestream_crypto::SecurityMode::Open,
            ..Default::default()
        };
        let mut srv = PqcControlServer::with_generated_cert(
            "Server Open",
            "server-open-test",
            tc,
            server_crypto.clone(),
            sessions,
        )
        .expect("server");

        let dl_dir = std::env::temp_dir().join("koestream-test-cb");
        let _ = std::fs::create_dir_all(&dl_dir);
        let receiver = Arc::new(FileTransferReceiver::new(dl_dir, false, None));
        let mut cb_rx = receiver.subscribe_clipboard();
        srv.set_file_handler(receiver.control_handler()).await;
        let addr = srv.start().await.expect("start");

        // 1. Unpaired Open-mode connect succeeds for A/V.
        let connect_addr = std::net::SocketAddr::from(([127, 0, 0, 1], addr.port()));
        let cli = ControlClient::new(connect_addr, None);
        let open_session = cli
            .connect_open("unpaired-client")
            .await
            .expect("open connect without pairing");
        assert!(open_session.session_keys.is_none());

        // 2. Unpaired Open-mode session is rejected on /api/clipboard (403 Forbidden).
        let dummy_key = [7u8; 32];
        let unpaired_ft = FileTransferClient::new(
            cli.clone(),
            open_session.session_token,
            dummy_key,
            "unpaired-client",
            "Unpaired",
        );
        assert!(
            unpaired_ft.send_clipboard("should-fail").await.is_err(),
            "unpaired open session must not be allowed to send clipboard"
        );

        // 3. Pair mutually -> PQC connect -> clipboard succeeds end-to-end.
        let otp = server_crypto
            .lock()
            .await
            .create_qr_pairing_payload("Server Open", vec!["127.0.0.1".to_string()], addr.port())
            .otp_token;
        let mut client_crypto = CryptoService::new("paired-client");
        cli.pair_with_otp(&mut client_crypto, "Paired Phone", &otp, addr.port())
            .await
            .expect("pair_with_otp");
        let pqc_session = cli.connect_pqc(&client_crypto).await.expect("connect_pqc");
        let keys = pqc_session.session_keys.expect("pqc session keys");
        let paired_ft = FileTransferClient::new(
            cli,
            pqc_session.session_token,
            keys.control_key,
            "paired-client",
            "Paired Phone",
        );
        paired_ft
            .send_clipboard("hola desde PQC")
            .await
            .expect("send_clipboard over paired PQC");

        let notice = tokio::time::timeout(std::time::Duration::from_secs(2), cb_rx.recv())
            .await
            .expect("clipboard notice timeout")
            .expect("clipboard notice recv");
        assert_eq!(notice.text, "hola desde PQC");

        srv.shutdown().await;
    });
}

#[test]
fn ffi_file_transfer_confirmation_accept_flow() {
    use koestream_crypto::CryptoService;
    use koestream_transport::{
        ControlClient, FileTransferClient, FileTransferReceiver, PqcControlServer, SessionRegistry,
        TransferState, TransportConfig,
    };
    use std::sync::Arc;
    use tokio::sync::{oneshot, Mutex};

    let rt = runtime();
    rt.block_on(async {
        let server_crypto = Arc::new(Mutex::new(CryptoService::new("server-confirm-test")));
        let sessions = Arc::new(SessionRegistry::new());
        let tc = TransportConfig {
            advertised_ip: "127.0.0.1".to_string(),
            control_port: 0,
            security_mode: koestream_crypto::SecurityMode::ZeroTrustPqc,
            ..Default::default()
        };
        let mut srv = PqcControlServer::with_generated_cert(
            "Server Confirm",
            "server-confirm-test",
            tc,
            server_crypto.clone(),
            sessions,
        )
        .expect("server");

        let dl_dir = std::env::temp_dir().join("koestream-test-confirm");
        let _ = std::fs::remove_dir_all(&dl_dir);
        let _ = std::fs::create_dir_all(&dl_dir);

        let pending_tx: Arc<Mutex<Option<oneshot::Sender<bool>>>> = Arc::new(Mutex::new(None));
        let pending_cb = pending_tx.clone();
        let confirm_cb: koestream_transport::ConfirmTransferCallback = Arc::new(move |_req| {
            let pending_cb = pending_cb.clone();
            Box::pin(async move {
                let (tx, rx) = oneshot::channel();
                *pending_cb.lock().await = Some(tx);
                tokio::time::timeout(std::time::Duration::from_secs(5), rx)
                    .await
                    .ok()
                    .and_then(|r| r.ok())
                    .unwrap_or(false)
            })
        });

        let receiver = Arc::new(FileTransferReceiver::new(
            dl_dir.clone(),
            true,
            Some(confirm_cb),
        ));
        let mut prog_rx = receiver.subscribe_progress();
        srv.set_file_handler(receiver.control_handler()).await;
        let addr = srv.start().await.expect("start");
        let connect_addr = std::net::SocketAddr::from(([127, 0, 0, 1], addr.port()));

        let otp = server_crypto
            .lock()
            .await
            .create_qr_pairing_payload("Server Confirm", vec!["127.0.0.1".to_string()], addr.port())
            .otp_token;
        let mut client_crypto = CryptoService::new("sender-confirm");
        let cli = ControlClient::new(connect_addr, None);
        cli.pair_with_otp(&mut client_crypto, "Sender Phone", &otp, addr.port())
            .await
            .expect("pair");
        let sess = cli.connect_pqc(&client_crypto).await.expect("connect_pqc");
        let keys = sess.session_keys.expect("keys");

        let src_file = dl_dir.join("hello_confirm.txt");
        std::fs::write(&src_file, b"confirm me").expect("write src");

        let ft = FileTransferClient::new(
            cli,
            sess.session_token,
            keys.control_key,
            "sender-confirm",
            "Sender Phone",
        );
        let send_task = tokio::spawn(async move {
            ft.send_file(&src_file, "hello_confirm.txt", None)
                .await
                .expect("send_file");
        });

        // Wait until receiver emits AwaitingConfirmation.
        let mut saw_awaiting = false;
        for _ in 0..20 {
            if prog_rx.changed().await.is_ok() {
                if let Some(p) = prog_rx.borrow().clone() {
                    if p.state == TransferState::AwaitingConfirmation {
                        saw_awaiting = true;
                        break;
                    }
                }
            }
        }
        assert!(saw_awaiting, "receiver must emit AwaitingConfirmation");

        // Approve transfer.
        let tx = pending_tx.lock().await.take().expect("pending tx");
        tx.send(true).expect("approve");
        send_task.await.expect("send task");

        // Confirm completion emitted with saved_file_path.
        let mut saw_completed = false;
        for _ in 0..20 {
            if let Some(p) = prog_rx.borrow().clone() {
                if p.state == TransferState::Completed && p.saved_file_path.is_some() {
                    saw_completed = true;
                    break;
                }
            }
            if prog_rx.changed().await.is_err() {
                break;
            }
        }
        assert!(
            saw_completed,
            "receiver must emit Completed with saved_file_path"
        );

        srv.shutdown().await;
    });
}

#[test]
fn ffi_authorize_pairing_otp_pairs_mutually_over_loopback() {
    use koestream_crypto::CryptoService;
    use koestream_transport::{PqcControlServer, SessionRegistry, TransportConfig};
    use std::sync::Arc;
    use tokio::sync::Mutex;

    let pc_crypto = Arc::new(Mutex::new(CryptoService::new("pc-otp-node")));
    let sessions = Arc::new(SessionRegistry::new());
    let rt_tokio = tokio::runtime::Runtime::new().expect("tokio rt");

    let (bound_port, otp, mut srv) = rt_tokio.block_on(async {
        let tc = TransportConfig {
            advertised_ip: "127.0.0.1".to_string(),
            control_port: 0,
            security_mode: koestream_crypto::SecurityMode::ZeroTrustPqc,
            ..Default::default()
        };
        let mut srv = PqcControlServer::with_generated_cert(
            "PC Studio",
            "pc-otp-node",
            tc,
            pc_crypto.clone(),
            sessions,
        )
        .expect("server");
        let addr = srv.start().await.expect("start server");
        let payload = pc_crypto.lock().await.create_qr_pairing_payload(
            "PC Studio",
            vec!["127.0.0.1".to_string()],
            addr.port(),
        );
        (addr.port(), payload.otp_token, srv)
    });

    let _guard = GLOBAL_RT_LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let phone_rt = runtime();
    let phone_peer_id = phone_rt
        .init_node("ffi-test-node".to_string(), "FFI Test Node".to_string())
        .expect("init phone node")
        .peer_id;

    phone_rt
        .authorize_pairing_otp_on_port(&otp, bound_port)
        .expect("pair via 6-digit OTP");

    let phone_peers = phone_rt.list_trusted_peers();
    assert!(
        phone_peers.iter().any(|p| p.peer_id == "pc-otp-node"),
        "phone must trust PC after 6-digit OTP pairing"
    );

    rt_tokio.block_on(async {
        let pc_trusted = pc_crypto.lock().await.is_peer_trusted(&phone_peer_id);
        assert!(pc_trusted, "PC must trust phone after 6-digit OTP pairing");
        srv.shutdown().await;
    });
}

#[test]
fn ffi_benchmark_configure_requires_pqc_auth() {
    use koestream_crypto::CryptoService;
    use koestream_transport::{
        BenchmarkConfigRequest, ControlClient, PqcControlServer, SessionRegistry, TransportConfig,
    };
    use std::sync::Arc;
    use tokio::sync::Mutex;

    let rt_tokio = tokio::runtime::Runtime::new().expect("tokio rt");
    rt_tokio.block_on(async {
        let server_crypto = Arc::new(Mutex::new(CryptoService::new("bench-srv")));
        let sessions = Arc::new(SessionRegistry::new());
        let tc = TransportConfig {
            advertised_ip: "127.0.0.1".to_string(),
            control_port: 0,
            security_mode: koestream_crypto::SecurityMode::Open,
            ..Default::default()
        };
        let mut srv = PqcControlServer::with_generated_cert(
            "Bench Server",
            "bench-srv",
            tc,
            server_crypto.clone(),
            sessions,
        )
        .expect("server");
        let applied = Arc::new(std::sync::atomic::AtomicBool::new(false));
        let applied_flag = applied.clone();
        srv.set_benchmark_handler(Arc::new(move |_req| {
            let applied_flag = applied_flag.clone();
            Box::pin(async move {
                applied_flag.store(true, std::sync::atomic::Ordering::Relaxed);
                Ok(())
            })
        }))
        .await;
        let addr = srv.start().await.expect("start");
        let connect_addr = std::net::SocketAddr::from(([127, 0, 0, 1], addr.port()));
        let cli = ControlClient::new(connect_addr, None);

        let req = BenchmarkConfigRequest {
            protocol: "rtsp".to_string(),
            security_mode: "pqc".to_string(),
            rtsp_transport: "tcp".to_string(),
            width: 1280,
            height: 720,
            fps: 30,
            restore: false,
        };

        // 1. Open (unpaired) session MUST be rejected with 403.
        let open_sess = cli
            .connect_open("unpaired-cli")
            .await
            .expect("open connect");
        assert!(cli
            .configure_benchmark(&open_sess.session_token, &req)
            .await
            .is_err());
        assert!(!applied.load(std::sync::atomic::Ordering::Relaxed));

        // 2. Paired PQC session MUST succeed.
        let otp = server_crypto
            .lock()
            .await
            .create_qr_pairing_payload("Bench Server", vec!["127.0.0.1".to_string()], addr.port())
            .otp_token;
        let mut client_crypto = CryptoService::new("paired-bench-cli");
        cli.pair_with_otp(&mut client_crypto, "Bench Client", &otp, 8767)
            .await
            .expect("pair");
        let pqc_sess = cli.connect_pqc(&client_crypto).await.expect("pqc connect");
        cli.configure_benchmark(&pqc_sess.session_token, &req)
            .await
            .expect("pqc benchmark configure");
        assert!(applied.load(std::sync::atomic::Ordering::Relaxed));

        srv.shutdown().await;
    });
}

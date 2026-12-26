use koestream_ffi::models::{
    FfiAudioCodec, FfiAudioFrameDuration, FfiRtspTransportMode, FfiRtspVersionPolicy,
    FfiSecurityMode, FfiStreamConfig, FfiStreamingProtocol, FfiVideoCodec,
    FfiWebRtcCongestionControl, FfiWebRtcJitterTarget,
};
use koestream_ffi::runtime::runtime;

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
    let rt = runtime();
    let info = rt
        .init_node("ffi-test-node".to_string(), "FFI Test".to_string())
        .expect("init_node");
    assert_eq!(info.peer_id, "ffi-test-node");
    assert_eq!(info.x25519_pub_hex.len(), 64);
    assert_eq!(info.mlkem768_commit_hex.len(), 64);

    let qr = rt.generate_qr_pairing(8767).expect("generate_qr_pairing");
    let parsed = rt.parse_qr_pairing_uri(&qr.qr_uri).expect("parse_qr");
    assert_eq!(parsed.otp_token, qr.otp_token);
    assert_eq!(parsed.peer_id, "ffi-test-node");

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

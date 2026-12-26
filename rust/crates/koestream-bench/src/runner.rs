use std::collections::HashSet;
use std::net::SocketAddr;
use std::sync::Arc;
use std::time::{Duration, Instant};

use koestream_crypto::{CryptoService, SecurityMode};
use koestream_transport::{
    ControlClient, MediaTransport, NetworkImpairment, PqcControlServer, ReceivedMedia,
    RtspTransport, RtspTransportMode, SessionRegistry, SrtTransport, StreamingProtocol,
    TransportConfig, UdpImpairmentProxy, WebRtcTransport,
};
use tokio::sync::Mutex;

use crate::cli::{BenchArgs, LossProfile, ProtocolFilter, SecurityFilter};
use crate::frames::{build_stamped_frame, parse_stamped_frame};
use crate::metrics::{FrameSample, ScenarioResult};

/// Full specification for a single end-to-end benchmark scenario.
#[derive(Debug, Clone)]
pub struct ScenarioSpec {
    pub protocol_label: String,
    pub protocol: StreamingProtocol,
    pub rtsp_mode: RtspTransportMode,
    pub security_mode: SecurityMode,
    pub loss_profile: LossProfile,
    pub frames: usize,
    pub warmup_frames: usize,
    pub fps: u32,
    pub frame_bytes: usize,
    pub srt_latency_ms: u32,
    pub seed: u64,
}

/// Expands CLI filters into the concrete matrix of E2E scenarios to execute.
pub fn expand_scenarios(args: &BenchArgs) -> Vec<ScenarioSpec> {
    let protocols: Vec<(&str, StreamingProtocol, RtspTransportMode)> = match args.protocol {
        ProtocolFilter::All => vec![
            (
                "WebRTC",
                StreamingProtocol::WebRtc,
                RtspTransportMode::UdpUnicast,
            ),
            (
                "RTSP-UDP",
                StreamingProtocol::Rtsp,
                RtspTransportMode::UdpUnicast,
            ),
            (
                "RTSP-TCP",
                StreamingProtocol::Rtsp,
                RtspTransportMode::TcpInterleaved,
            ),
            ("SRT", StreamingProtocol::Srt, RtspTransportMode::UdpUnicast),
        ],
        ProtocolFilter::WebRtc => vec![(
            "WebRTC",
            StreamingProtocol::WebRtc,
            RtspTransportMode::UdpUnicast,
        )],
        ProtocolFilter::RtspUdp => vec![(
            "RTSP-UDP",
            StreamingProtocol::Rtsp,
            RtspTransportMode::UdpUnicast,
        )],
        ProtocolFilter::RtspTcp => vec![(
            "RTSP-TCP",
            StreamingProtocol::Rtsp,
            RtspTransportMode::TcpInterleaved,
        )],
        ProtocolFilter::Srt => vec![("SRT", StreamingProtocol::Srt, RtspTransportMode::UdpUnicast)],
    };

    let modes: Vec<SecurityMode> = match args.security {
        SecurityFilter::All => vec![SecurityMode::Open, SecurityMode::ZeroTrustPqc],
        SecurityFilter::Open => vec![SecurityMode::Open],
        SecurityFilter::Pqc => vec![SecurityMode::ZeroTrustPqc],
    };

    let mut specs = Vec::new();
    let mut scenario_idx = 0u64;
    for (label, protocol, rtsp_mode) in protocols {
        for &security_mode in &modes {
            for &loss_profile in &args.loss_profiles {
                scenario_idx += 1;
                specs.push(ScenarioSpec {
                    protocol_label: label.to_string(),
                    protocol,
                    rtsp_mode,
                    security_mode,
                    loss_profile,
                    frames: args.frames,
                    warmup_frames: args.warmup_frames,
                    fps: args.fps,
                    frame_bytes: args.frame_bytes,
                    srt_latency_ms: args.srt_latency_ms,
                    seed: args
                        .seed
                        .wrapping_add(scenario_idx.wrapping_mul(0x9E37_79B9)),
                });
            }
        }
    }
    specs
}

fn rewrite_srt_uri_addr(uri: &str, proxy_addr: SocketAddr) -> String {
    let (scheme, rest) = if let Some(r) = uri.strip_prefix("koestream+srt://") {
        ("koestream+srt://", r)
    } else if let Some(r) = uri.strip_prefix("srt://") {
        ("srt://", r)
    } else {
        return uri.to_string();
    };
    let suffix = match rest.find(['?', '/']) {
        Some(pos) => &rest[pos..],
        None => "",
    };
    format!("{scheme}{proxy_addr}{suffix}")
}

/// Runs a single end-to-end transport benchmark scenario over loopback.
pub async fn run_e2e_scenario(spec: &ScenarioSpec) -> Result<ScenarioResult, String> {
    let impairment = NetworkImpairment::from_pct_ms(
        spec.loss_profile.loss_pct,
        spec.loss_profile.base_delay_ms,
        spec.loss_profile.jitter_ms,
        spec.seed,
    );
    let has_impairment = !impairment.is_noop();
    let is_srt = spec.protocol == StreamingProtocol::Srt;
    let is_rtsp_tcp = spec.protocol == StreamingProtocol::Rtsp
        && spec.rtsp_mode == RtspTransportMode::TcpInterleaved;

    let impairment_note = if !has_impairment {
        "No artificial impairment (clean loopback)".to_string()
    } else if is_srt {
        "UdpImpairmentProxy (SRT data packets dropped/delayed; control packets base delay only)"
            .to_string()
    } else if is_rtsp_tcp {
        "Inline TCP HoL retransmission stall emulation (max(2*base_delay, 8ms))".to_string()
    } else {
        "Real wire UDP/SRTP packet drop + jitter injection".to_string()
    };

    let mut srv_cfg = TransportConfig {
        bind_ip: "127.0.0.1".to_string(),
        advertised_ip: "127.0.0.1".to_string(),
        protocol: spec.protocol,
        security_mode: spec.security_mode,
        control_port: 0,
        fps: spec.fps,
        impairment: if has_impairment && !is_srt {
            Some(impairment)
        } else {
            None
        },
        ..Default::default()
    };
    srv_cfg.rtsp.port = 0;
    srv_cfg.rtsp.transport_mode = spec.rtsp_mode;
    srv_cfg.srt.port = 0;
    srv_cfg.srt.latency_ms = spec.srt_latency_ms;
    srv_cfg.webrtc.whep_http_port = 0;
    srv_cfg.webrtc.enable_nack_pli = true;

    let mut cli_cfg = srv_cfg.clone();
    cli_cfg.impairment = None;

    let sessions = Arc::new(SessionRegistry::new());

    // Start PQC control plane first when ZeroTrustPqc is requested.
    if spec.security_mode == SecurityMode::ZeroTrustPqc {
        let mut srv_crypto = CryptoService::new("bench-sender");
        let qr = srv_crypto.create_qr_pairing_payload("BenchPhone", vec!["127.0.0.1".into()], 0);
        let srv_crypto = Arc::new(Mutex::new(srv_crypto));
        let mut ctrl_srv = PqcControlServer::with_generated_cert(
            "BenchPhone",
            "bench-sender",
            srv_cfg.clone(),
            srv_crypto,
            sessions.clone(),
        )
        .map_err(|e| format!("control server init failed: {e}"))?;
        let cert = ctrl_srv.certificate();
        let otp = qr.otp_token;

        // Start transport server.
        let (mut server, raw_uri) = match spec.protocol {
            StreamingProtocol::WebRtc => {
                let mut t = WebRtcTransport::new(srv_cfg.clone());
                let uri = t.start_server().await.map_err(|e| e.to_string())?;
                if let Some(h) = t.pqc_offer_handler() {
                    ctrl_srv.set_webrtc_offer_handler(h).await;
                }
                (Box::new(t) as Box<dyn MediaTransport>, uri)
            }
            StreamingProtocol::Rtsp => {
                let mut t = RtspTransport::new(srv_cfg.clone(), sessions.clone())
                    .with_certificate(cert.clone());
                let uri = t.start_server().await.map_err(|e| e.to_string())?;
                (Box::new(t) as Box<dyn MediaTransport>, uri)
            }
            StreamingProtocol::Srt => {
                let mut t = SrtTransport::new(srv_cfg.clone(), sessions.clone());
                let uri = t.start_server().await.map_err(|e| e.to_string())?;
                (Box::new(t) as Box<dyn MediaTransport>, uri)
            }
        };

        let ctrl_addr = ctrl_srv
            .start()
            .await
            .map_err(|e| format!("control server start failed: {e}"))?;

        let ctrl_cli = ControlClient::new(ctrl_addr, Some(cert.cert_sha256));
        let mut cli_crypto = CryptoService::new("bench-receiver");
        ctrl_cli
            .pair_with_otp(&mut cli_crypto, "BenchDesktop", &otp, 8767)
            .await
            .map_err(|e| format!("OTP pairing failed: {e}"))?;
        let session_info = ctrl_cli
            .connect_pqc(&cli_crypto)
            .await
            .map_err(|e| format!("PQC connect failed: {e}"))?;

        let effective_uri = if spec.protocol == StreamingProtocol::WebRtc {
            format!("koestream+webrtc://{ctrl_addr}")
        } else {
            raw_uri
        };

        let mut proxy: Option<UdpImpairmentProxy> = None;
        let connect_uri = if is_srt && has_impairment {
            let target_addr = parse_srt_target_addr(&effective_uri)?;
            let p = UdpImpairmentProxy::start(target_addr, impairment, true)
                .await
                .map_err(|e| format!("SRT proxy start failed: {e}"))?;
            let rewritten = rewrite_srt_uri_addr(&effective_uri, p.local_addr());
            proxy = Some(p);
            rewritten
        } else {
            effective_uri
        };

        let mut client: Box<dyn MediaTransport> = match spec.protocol {
            StreamingProtocol::WebRtc => Box::new(WebRtcTransport::new(cli_cfg)),
            StreamingProtocol::Rtsp => Box::new(RtspTransport::new(cli_cfg, sessions.clone())),
            StreamingProtocol::Srt => Box::new(SrtTransport::new(cli_cfg, sessions.clone())),
        };
        client
            .connect_client(&connect_uri, Some(session_info))
            .await
            .map_err(|e| format!("client connect failed ({connect_uri}): {e}"))?;

        let result = run_pacing_loop(spec, &mut *server, &mut *client, impairment_note).await;

        let _ = client.shutdown().await;
        let _ = server.shutdown().await;
        let proxy_dropped = if let Some(p) = proxy {
            let d = p.stats().dropped_packets;
            p.shutdown().await;
            d
        } else {
            0
        };
        ctrl_srv.shutdown().await;

        return result.map(|mut r| {
            r.proxy_dropped_packets = proxy_dropped;
            r
        });
    }

    // Open Mode path
    let (mut server, raw_uri) = match spec.protocol {
        StreamingProtocol::WebRtc => {
            let mut t = WebRtcTransport::new(srv_cfg.clone());
            let uri = t.start_server().await.map_err(|e| e.to_string())?;
            (Box::new(t) as Box<dyn MediaTransport>, uri)
        }
        StreamingProtocol::Rtsp => {
            let mut t = RtspTransport::new(srv_cfg.clone(), sessions.clone());
            let uri = t.start_server().await.map_err(|e| e.to_string())?;
            (Box::new(t) as Box<dyn MediaTransport>, uri)
        }
        StreamingProtocol::Srt => {
            let mut t = SrtTransport::new(srv_cfg.clone(), sessions.clone());
            let uri = t.start_server().await.map_err(|e| e.to_string())?;
            (Box::new(t) as Box<dyn MediaTransport>, uri)
        }
    };

    let mut proxy: Option<UdpImpairmentProxy> = None;
    let connect_uri = if is_srt && has_impairment {
        let target_addr = parse_srt_target_addr(&raw_uri)?;
        let p = UdpImpairmentProxy::start(target_addr, impairment, true)
            .await
            .map_err(|e| format!("SRT proxy start failed: {e}"))?;
        let rewritten = rewrite_srt_uri_addr(&raw_uri, p.local_addr());
        proxy = Some(p);
        rewritten
    } else {
        raw_uri
    };

    let mut client: Box<dyn MediaTransport> = match spec.protocol {
        StreamingProtocol::WebRtc => Box::new(WebRtcTransport::new(cli_cfg)),
        StreamingProtocol::Rtsp => Box::new(RtspTransport::new(cli_cfg, sessions.clone())),
        StreamingProtocol::Srt => Box::new(SrtTransport::new(cli_cfg, sessions.clone())),
    };
    client
        .connect_client(&connect_uri, None)
        .await
        .map_err(|e| format!("client connect failed ({connect_uri}): {e}"))?;

    let result = run_pacing_loop(spec, &mut *server, &mut *client, impairment_note).await;

    let _ = client.shutdown().await;
    let _ = server.shutdown().await;
    let proxy_dropped = if let Some(p) = proxy {
        let d = p.stats().dropped_packets;
        p.shutdown().await;
        d
    } else {
        0
    };

    result.map(|mut r| {
        r.proxy_dropped_packets = proxy_dropped;
        r
    })
}

fn parse_srt_target_addr(uri: &str) -> Result<SocketAddr, String> {
    let rest = uri
        .strip_prefix("koestream+srt://")
        .or_else(|| uri.strip_prefix("srt://"))
        .ok_or_else(|| format!("unexpected SRT URI: {uri}"))?;
    let host_port = rest
        .split(['?', '/'])
        .next()
        .ok_or_else(|| format!("missing host:port in SRT URI: {uri}"))?;
    host_port
        .parse::<SocketAddr>()
        .map_err(|e| format!("invalid SRT socket addr '{host_port}': {e}"))
}

async fn run_pacing_loop(
    spec: &ScenarioSpec,
    server: &mut dyn MediaTransport,
    client: &mut dyn MediaTransport,
    impairment_note: String,
) -> Result<ScenarioResult, String> {
    let mut rx = client
        .take_media_receiver()
        .ok_or_else(|| "client missing media receiver".to_string())?;

    let frame_interval_us = 1_000_000u64 / u64::from(spec.fps.max(1));
    let mut pts_us: i64 = 0;

    // 1. Warmup phase: wait until >= 2 warmup frames arrive so ICE/DTLS/RTSP/SRT are fully live.
    let warmup_goal = 2usize.min(spec.warmup_frames.max(1));
    let mut warmup_received = 0usize;
    let warmup_deadline = Instant::now() + Duration::from_secs(6);
    let mut warmup_idx = 0u32;
    while warmup_received < warmup_goal && Instant::now() < warmup_deadline {
        let frame = build_stamped_frame(
            0x8000_0000 + warmup_idx,
            0,
            warmup_idx % 2 == 0,
            spec.frame_bytes,
            pts_us,
        );
        warmup_idx += 1;
        pts_us += frame_interval_us as i64;
        let _ = server.send_video_nalu(&frame).await;

        let wait_until = Instant::now() + Duration::from_millis(50);
        while Instant::now() < wait_until && warmup_received < warmup_goal {
            let rem = wait_until.saturating_duration_since(Instant::now());
            match tokio::time::timeout(rem, rx.recv()).await {
                Ok(Some(ReceivedMedia::Video(v))) => {
                    if let Some(stamp) = parse_stamped_frame(&v.data) {
                        if stamp.frame_id >= 0x8000_0000 {
                            warmup_received += 1;
                        }
                    }
                }
                Ok(Some(ReceivedMedia::Audio(_))) => {}
                Ok(None) => return Err("media receiver closed during warmup".to_string()),
                Err(_) => break,
            }
        }
    }
    if warmup_received == 0 {
        return Err(format!(
            "warmup timed out for {} ({:?}) at {:.0}% loss",
            spec.protocol_label, spec.security_mode, spec.loss_profile.loss_pct
        ));
    }

    // Drain any stray warmup frames still in the channel.
    while tokio::time::timeout(Duration::from_millis(5), rx.recv())
        .await
        .is_ok()
    {}

    // Capture baseline stats before measurement phase.
    let base_srv_stats = server.stats();
    let base_cli_stats = client.stats();
    let cipher_suite = base_srv_stats.cipher_suite.clone();

    // 2. Measurement phase.
    let bench_start = Instant::now();
    let expected_frames = spec.frames as u32;
    let drain_window =
        Duration::from_millis(400).max(Duration::from_millis(u64::from(spec.srt_latency_ms) * 5));

    let recv_task = tokio::spawn(async move {
        let mut seen = HashSet::with_capacity(expected_frames as usize);
        let mut samples = Vec::with_capacity(expected_frames as usize);
        while let Some(item) = rx.recv().await {
            if let ReceivedMedia::Video(v) = item {
                if let Some(stamp) = parse_stamped_frame(&v.data) {
                    if stamp.frame_id < expected_frames && seen.insert(stamp.frame_id) {
                        let recv_ns = bench_start.elapsed().as_nanos() as u64;
                        samples.push(FrameSample {
                            frame_id: stamp.frame_id,
                            send_ns: stamp.send_ns,
                            recv_ns,
                            bytes: v.data.len(),
                        });
                    }
                }
            }
        }
        samples
    });

    let mut ticker = tokio::time::interval(Duration::from_micros(frame_interval_us));
    ticker.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
    for idx in 0..expected_frames {
        ticker.tick().await;
        let send_ns = bench_start.elapsed().as_nanos() as u64;
        let is_keyframe = (idx % spec.fps.max(1)) == 0;
        let frame = build_stamped_frame(idx, send_ns, is_keyframe, spec.frame_bytes, pts_us);
        pts_us += frame_interval_us as i64;
        let _ = server.send_video_nalu(&frame).await;
    }

    tokio::time::sleep(drain_window).await;
    let _ = server.shutdown().await;
    let _ = client.shutdown().await;

    let samples = tokio::time::timeout(Duration::from_secs(2), recv_task)
        .await
        .map_err(|_| "receiver task timed out waiting for shutdown".to_string())?
        .map_err(|e| format!("receiver task join error: {e}"))?;

    let end_srv_stats = server.stats();
    let end_cli_stats = client.stats();

    let packets_sent = end_srv_stats
        .packets_sent
        .saturating_sub(base_srv_stats.packets_sent);
    let packets_received = end_cli_stats
        .packets_received
        .saturating_sub(base_cli_stats.packets_received);

    let security_label = match spec.security_mode {
        SecurityMode::Open => "Open".to_string(),
        SecurityMode::ZeroTrustPqc => "ZeroTrustPqc".to_string(),
    };

    Ok(ScenarioResult::from_samples(
        spec.protocol_label.clone(),
        security_label,
        cipher_suite,
        spec.loss_profile.loss_pct,
        spec.loss_profile.base_delay_ms,
        spec.loss_profile.jitter_ms,
        spec.frames,
        samples,
        packets_sent,
        packets_received,
        0,
        impairment_note,
    ))
}

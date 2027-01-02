use std::collections::HashMap;
use std::net::SocketAddr;
use std::sync::Arc;
use std::time::{Duration, Instant};

use async_trait::async_trait;
use koestream_crypto::{FrameType, MediaCipher, SecurityMode, SessionKeys};
use koestream_media::{
    video_packetizer, AudioCodec, EncodedAudioFrame, EncodedVideoFrame, OpusPacketizer,
    PcmRtpPacketizer, RtpPacket, RtpPacketizer, RtpVideoAssembler, VideoCodec,
};
use str0m::bwe::Bitrate;
use str0m::change::SdpAnswer;
use str0m::change::SdpOffer;
use str0m::media::{Direction, MediaKind, Mid, Pt};
use str0m::net::{Protocol, Receive};
use str0m::rtp::{RtpWrite, SeqNo, Ssrc};
use str0m::{Candidate, Event, Input, Output, Rtc, RtcConfig};
use tokio::net::{TcpListener, TcpStream, UdpSocket};
use tokio::sync::{mpsc, oneshot, Mutex, RwLock};
use tokio::task::JoinHandle;
use tracing::{debug, warn};

use crate::control::{
    read_http_request, send_http_over_stream, write_http_response, ControlClient, HttpRequest,
    HttpResponse, WebRtcOfferHandler,
};
use crate::error::TransportError;
use crate::impairment::{DelayedUdpSender, ImpairmentEngine};
use crate::traits::MediaTransport;
use crate::types::{
    build_active_uri, ReceivedMedia, StreamSessionInfo, TransportConfig, TransportStats,
    WebRtcCongestionControl,
};

const VIDEO_SSRC: u32 = 0x5745_4256;
const AUDIO_SSRC: u32 = 0x5745_4241;

fn is_rtp_packet(data: &[u8]) -> bool {
    // RFC 7983 & RFC 5761: RTP/RTCP first byte is 128..=191; RTCP payload types are 192..=223.
    data.len() >= 2 && (128..=191).contains(&data[0]) && !(192..=223).contains(&data[1])
}

struct PeerWriteMsg {
    is_video: bool,
    is_keyframe: bool,
    rtp_ts: u32,
    marker: bool,
    payload: Vec<u8>,
}

struct ServerPeerHandle {
    tx: mpsc::Sender<PeerWriteMsg>,
    shutdown_tx: Option<oneshot::Sender<()>>,
}

struct WebRtcServerState {
    config: TransportConfig,
    peers: RwLock<HashMap<String, ServerPeerHandle>>,
    stats: Mutex<TransportStats>,
    next_id: Mutex<u64>,
}

/// Real WebRTC transport powered by `str0m` (sans-I/O ICE + DTLS-SRTP + optional SFrame PQC).
pub struct WebRtcTransport {
    config: TransportConfig,
    active_uri: String,
    stats: Arc<Mutex<TransportStats>>,
    server_state: Option<Arc<WebRtcServerState>>,
    server_shutdown_tx: Option<oneshot::Sender<()>>,
    server_task: Option<JoinHandle<()>>,
    client_shutdown_tx: Option<oneshot::Sender<()>>,
    client_task: Option<JoinHandle<()>>,
    media_rx: Option<mpsc::Receiver<ReceivedMedia>>,
    whep_resource_path: Option<String>,
    whep_server_addr: Option<SocketAddr>,
}

impl WebRtcTransport {
    pub fn new(config: TransportConfig) -> Self {
        let active_uri = build_active_uri(&config);
        Self {
            config,
            active_uri,
            stats: Arc::new(Mutex::new(TransportStats::default())),
            server_state: None,
            server_shutdown_tx: None,
            server_task: None,
            client_shutdown_tx: None,
            client_task: None,
            media_rx: None,
            whep_resource_path: None,
            whep_server_addr: None,
        }
    }

    /// Returns a [`WebRtcOfferHandler`] to attach to [`crate::PqcControlServer`]
    /// so `POST /api/webrtc/offer` on `:8765` routes directly into this server.
    pub fn pqc_offer_handler(&self) -> Option<WebRtcOfferHandler> {
        let state = self.server_state.clone()?;
        Some(Arc::new(move |offer_sdp: String, keys: SessionKeys| {
            let state = state.clone();
            Box::pin(async move { accept_webrtc_offer(state, offer_sdp, Some(keys)).await })
        }))
    }

    /// Returns the actual bound WHEP HTTP port (Open mode) after `start_server`.
    pub fn bound_whep_port(&self) -> u16 {
        self.config.webrtc.whep_http_port
    }
}

fn build_rtc_config(config: &TransportConfig, is_sender: bool) -> RtcConfig {
    let mut builder = Rtc::builder().set_rtp_mode(true).clear_codecs();
    match config.video_codec {
        VideoCodec::H264 => {
            builder = builder.enable_h264(true);
        }
        VideoCodec::H265 => {
            builder = builder.enable_h265(true);
        }
        VideoCodec::Av1 => {
            builder = builder.enable_av1(true);
        }
    }
    builder = builder.enable_opus(true, false);

    builder = if is_sender {
        match config.webrtc.congestion_control {
            WebRtcCongestionControl::AdaptiveGcc => builder.enable_bwe(Some(Bitrate::mbps(8))),
            WebRtcCongestionControl::FixedLanBitrate { .. } => builder.enable_bwe(None),
        }
    } else {
        builder.enable_bwe(None)
    };

    let jt = config.webrtc.jitter_target;
    builder = builder
        .set_reordering_size_video(jt.video_reorder_size())
        .set_reordering_size_audio(jt.audio_reorder_size())
        .set_reordering_timeout_audio(Some(jt.duration()))
        .set_stats_interval(Some(Duration::from_millis(500)));

    builder
}

fn resolve_local_candidate_ip(advertised_ip: &str, bound_addr: SocketAddr) -> SocketAddr {
    if !bound_addr.ip().is_unspecified() {
        return bound_addr;
    }
    if let Ok(ip) = advertised_ip.trim().parse() {
        SocketAddr::new(ip, bound_addr.port())
    } else {
        SocketAddr::new("127.0.0.1".parse().expect("valid ip"), bound_addr.port())
    }
}

async fn resolve_outbound_local_ip(remote: SocketAddr) -> std::net::IpAddr {
    if remote.ip().is_loopback() {
        return remote.ip();
    }
    if let Ok(sock) = UdpSocket::bind("0.0.0.0:0").await {
        if sock.connect(remote).await.is_ok() {
            if let Ok(local) = sock.local_addr() {
                if !local.ip().is_unspecified() {
                    return local.ip();
                }
            }
        }
    }
    "127.0.0.1".parse().expect("valid ip")
}

fn find_video_pt(rtc: &Rtc, _mid: Mid) -> Option<Pt> {
    rtc.codec_config()
        .find(|p| p.spec().codec.is_video())
        .map(|p| p.pt())
}

fn find_audio_pt(rtc: &Rtc, _mid: Mid) -> Option<Pt> {
    rtc.codec_config()
        .find(|p| p.spec().codec.is_audio())
        .map(|p| p.pt())
}

async fn accept_webrtc_offer(
    state: Arc<WebRtcServerState>,
    offer_sdp: String,
    session_keys: Option<SessionKeys>,
) -> Result<(String, String), TransportError> {
    let offer = SdpOffer::from_sdp_string(&offer_sdp)
        .map_err(|e| TransportError::WebRtc(format!("invalid SDP offer: {e}")))?;

    let udp_bind = if state.config.bind_ip == "127.0.0.1" {
        "127.0.0.1:0"
    } else {
        "0.0.0.0:0"
    };
    let udp = Arc::new(UdpSocket::bind(udp_bind).await?);
    let cand_addr = resolve_local_candidate_ip(&state.config.advertised_ip, udp.local_addr()?);

    let mut rtc = build_rtc_config(&state.config, true).build(Instant::now());
    if matches!(
        state.config.webrtc.congestion_control,
        WebRtcCongestionControl::AdaptiveGcc
    ) {
        rtc.bwe().set_bitrate(Bitrate::kbps(500), Bitrate::mbps(16));
    }
    let candidate = Candidate::host(cand_addr, "udp")
        .map_err(|e| TransportError::WebRtc(format!("invalid local ICE candidate: {e}")))?;
    rtc.add_local_candidate(candidate);

    let answer = rtc
        .sdp_api()
        .accept_offer(offer)
        .map_err(|e| TransportError::WebRtc(format!("SDP accept_offer failed: {e}")))?;
    let answer_sdp = answer.to_sdp_string();

    let resource_id = {
        let mut next = state.next_id.lock().await;
        *next += 1;
        format!("peer-{}", *next)
    };

    let (write_tx, mut write_rx) = mpsc::channel::<PeerWriteMsg>(512);
    let (peer_shutdown_tx, mut peer_shutdown_rx) = oneshot::channel();
    let sframe_cipher = if state.config.webrtc.sframe_pqc_enabled {
        session_keys.map(|k| MediaCipher::new(k.media_key))
    } else {
        None
    };
    let enable_nack = state.config.webrtc.enable_nack_pli;
    let impairment_cfg = state.config.impairment;
    let res_id_task = resource_id.clone();
    let state_task = state.clone();

    state.peers.write().await.insert(
        resource_id.clone(),
        ServerPeerHandle {
            tx: write_tx,
            shutdown_tx: Some(peer_shutdown_tx),
        },
    );
    {
        let count = state.peers.read().await.len();
        state.stats.lock().await.active_clients = count;
    }

    tokio::spawn(async move {
        let mut video_mid: Option<Mid> = None;
        let mut audio_mid: Option<Mid> = None;
        let mut video_pt: Option<Pt> = None;
        let mut audio_pt: Option<Pt> = None;
        let mut video_seq: u64 = 1;
        let mut audio_seq: u64 = 1;
        let mut cipher = sframe_cipher;
        let mut impairment = impairment_cfg
            .filter(|c| !c.is_noop())
            .map(ImpairmentEngine::new);
        let delayed_tx = impairment
            .as_ref()
            .map(|_| DelayedUdpSender::new(udp.clone()));
        let mut buf = vec![0u8; 65536];
        let mut next_timeout = Instant::now() + Duration::from_millis(10);

        loop {
            // Drain all pending sans-I/O outputs (including immediate pacer ticks) before waiting.
            let mut immediate_ticks = 0u8;
            loop {
                match rtc.poll_output() {
                    Ok(Output::Timeout(t)) => {
                        let now = Instant::now();
                        if t <= now && immediate_ticks < 64 {
                            immediate_ticks += 1;
                            if let Err(e) = rtc.handle_input(Input::Timeout(now)) {
                                warn!("WebRTC server {res_id_task} timeout input error: {e}");
                                break;
                            }
                            continue;
                        }
                        next_timeout = t;
                        break;
                    }
                    Ok(Output::Transmit(tx)) => {
                        immediate_ticks = 0;
                        if let Some(eng) = impairment.as_mut() {
                            if is_rtp_packet(&tx.contents) {
                                if eng.should_drop() {
                                    state_task.stats.lock().await.packets_lost += 1;
                                    continue;
                                }
                                let delay = eng.next_delay();
                                if delay.is_zero() {
                                    let _ = udp.send_to(&tx.contents, tx.destination).await;
                                } else if let Some(sched) = delayed_tx.as_ref() {
                                    sched.send_after(delay, tx.destination, tx.contents.to_vec());
                                }
                            } else {
                                let delay = eng.base_delay();
                                if delay.is_zero() {
                                    let _ = udp.send_to(&tx.contents, tx.destination).await;
                                } else if let Some(sched) = delayed_tx.as_ref() {
                                    sched.send_after(delay, tx.destination, tx.contents.to_vec());
                                }
                            }
                        } else {
                            let _ = udp.send_to(&tx.contents, tx.destination).await;
                        }
                    }
                    Ok(Output::Event(ev)) => match ev {
                        Event::MediaAdded(ma) => match ma.kind {
                            MediaKind::Video => {
                                video_mid = Some(ma.mid);
                                video_pt = find_video_pt(&rtc, ma.mid);
                            }
                            MediaKind::Audio => {
                                audio_mid = Some(ma.mid);
                                audio_pt = find_audio_pt(&rtc, ma.mid);
                            }
                        },
                        Event::KeyframeRequest(_) => {
                            state_task.stats.lock().await.keyframe_requests += 1;
                        }
                        Event::IceConnectionStateChange(s) => {
                            debug!("WebRTC server {res_id_task} ICE state: {s:?}");
                        }
                        _ => {}
                    },
                    Err(e) => {
                        warn!("WebRTC server {res_id_task} poll_output error: {e}");
                        break;
                    }
                }
            }

            if !rtc.is_alive() {
                break;
            }

            let sleep_dur = next_timeout
                .saturating_duration_since(Instant::now())
                .min(Duration::from_millis(10));
            tokio::select! {
                _ = &mut peer_shutdown_rx => {
                    rtc.disconnect();
                    break;
                }
                _ = tokio::time::sleep(sleep_dur) => {
                    let _ = rtc.handle_input(Input::Timeout(Instant::now()));
                }
                recv = udp.recv_from(&mut buf) => {
                    if let Ok((n, source)) = recv {
                        let destination = cand_addr;
                        if let Ok(contents) = buf[..n].try_into() {
                            let recv = Receive {
                                proto: Protocol::Udp,
                                source,
                                destination,
                                contents,
                            };
                            let _ = rtc.handle_input(Input::Receive(Instant::now(), recv));
                        }
                    }
                }
                msg = write_rx.recv() => {
                    let Some(first_msg) = msg else { break; };
                    let mut batch = Vec::with_capacity(16);
                    batch.push(first_msg);
                    while batch.len() < 16 {
                        match write_rx.try_recv() {
                            Ok(m) => batch.push(m),
                            Err(_) => break,
                        }
                    }
                    if !rtc.is_connected() {
                        continue;
                    }
                    let mut wrote_any = false;
                    for msg in batch {
                        let (target_mid, target_pt, seq_ref, frame_type) = if msg.is_video {
                            let ft = if msg.is_keyframe {
                                FrameType::VideoKeyframe
                            } else {
                                FrameType::VideoDelta
                            };
                            (video_mid, video_pt, &mut video_seq, ft)
                        } else {
                            (audio_mid, audio_pt, &mut audio_seq, FrameType::Audio)
                        };
                        if let (Some(mid), Some(pt)) = (target_mid, target_pt) {
                            let payload = if let Some(c) = cipher.as_mut() {
                                match c.encrypt_media_frame(frame_type, 0, &msg.payload) {
                                    Ok(enc) => enc,
                                    Err(_) => continue,
                                }
                            } else {
                                msg.payload
                            };
                            let seq = SeqNo::from(*seq_ref);
                            *seq_ref += 1;
                            let mut direct = rtc.direct_api();
                            if let Some(stream_tx) = direct.stream_tx_by_mid(mid, None) {
                                let write = RtpWrite::new(pt, seq, msg.rtp_ts, Instant::now(), payload)
                                    .marker(msg.marker)
                                    .nackable(enable_nack && msg.is_video);
                                stream_tx.write_rtp(write);
                                wrote_any = true;
                            }
                        }
                    }
                    if wrote_any {
                        if let Err(e) = rtc.handle_input(Input::Timeout(Instant::now())) {
                            warn!("WebRTC server {res_id_task} post-write timeout error: {e}");
                        }
                    }
                }
            }
        }

        state_task.peers.write().await.remove(&res_id_task);
        let count = state_task.peers.read().await.len();
        state_task.stats.lock().await.active_clients = count;
    });

    Ok((answer_sdp, resource_id))
}

async fn handle_whep_conn(tcp: TcpStream, state: Arc<WebRtcServerState>) {
    let mut tcp = tcp;
    let Ok(Some(req)) = read_http_request(&mut tcp).await else {
        return;
    };
    let resp = dispatch_whep_request(req, state).await;
    let _ = write_http_response(&mut tcp, &resp).await;
}

async fn dispatch_whep_request(req: HttpRequest, state: Arc<WebRtcServerState>) -> HttpResponse {
    let path = req.path.split('?').next().unwrap_or(req.path.as_str());
    match (req.method.as_str(), path) {
        ("OPTIONS", "/whep") => HttpResponse::new(204, "No Content", Vec::new())
            .with_header("Access-Control-Allow-Origin", "*")
            .with_header("Access-Control-Allow-Methods", "POST, DELETE, OPTIONS")
            .with_header(
                "Access-Control-Allow-Headers",
                "Content-Type, Authorization",
            ),
        ("POST", "/whep") => {
            let Ok(offer_sdp) = String::from_utf8(req.body) else {
                return HttpResponse::error(400, "Bad Request", "invalid UTF-8 SDP offer");
            };
            match accept_webrtc_offer(state, offer_sdp, None).await {
                Ok((answer_sdp, res_id)) => {
                    HttpResponse::new(201, "Created", answer_sdp.into_bytes())
                        .with_header("Content-Type", "application/sdp")
                        .with_header("Location", format!("/whep/resource/{res_id}"))
                        .with_header("Access-Control-Allow-Origin", "*")
                }
                Err(e) => HttpResponse::error(400, "Bad Request", &e.to_string()),
            }
        }
        ("DELETE", p) if p.starts_with("/whep/resource/") => {
            let res_id = p.trim_start_matches("/whep/resource/");
            let removed = state.peers.write().await.remove(res_id);
            if let Some(mut handle) = removed {
                if let Some(tx) = handle.shutdown_tx.take() {
                    let _ = tx.send(());
                }
                let count = state.peers.read().await.len();
                state.stats.lock().await.active_clients = count;
                HttpResponse::text(200, "OK", "deleted")
                    .with_header("Access-Control-Allow-Origin", "*")
            } else {
                HttpResponse::error(404, "Not Found", "resource not found")
            }
        }
        _ => HttpResponse::error(404, "Not Found", "unknown WHEP endpoint"),
    }
}

#[async_trait]
impl MediaTransport for WebRtcTransport {
    async fn start_server(&mut self) -> Result<String, TransportError> {
        let mode = self.config.effective_media_security_mode();
        let cipher_suite = match mode {
            SecurityMode::Open => "DTLS-SRTP (RFC 8827)".to_string(),
            SecurityMode::ZeroTrustPqc => {
                if self.config.webrtc.sframe_pqc_enabled {
                    "TLS1.3-X25519MLKEM768 + DTLS-SRTP + SFrame ChaCha20-Poly1305".to_string()
                } else {
                    "TLS1.3-X25519MLKEM768 + DTLS-SRTP".to_string()
                }
            }
        };

        let state = Arc::new(WebRtcServerState {
            config: self.config.clone(),
            peers: RwLock::new(HashMap::new()),
            stats: Mutex::new(TransportStats {
                cipher_suite: cipher_suite.clone(),
                ..Default::default()
            }),
            next_id: Mutex::new(0),
        });
        self.server_state = Some(state.clone());

        if mode == SecurityMode::Open {
            let bind_addr: SocketAddr = format!(
                "{}:{}",
                self.config.bind_ip, self.config.webrtc.whep_http_port
            )
            .parse()
            .map_err(|e| TransportError::InvalidConfig(format!("invalid WHEP bind addr: {e}")))?;
            let listener = TcpListener::bind(bind_addr).await?;
            let actual_port = listener.local_addr()?.port();
            self.config.webrtc.whep_http_port = actual_port;
            self.active_uri = build_active_uri(&self.config);
            state.stats.lock().await.active_uri = self.active_uri.clone();

            let (shutdown_tx, mut shutdown_rx) = oneshot::channel();
            let task = tokio::spawn(async move {
                loop {
                    tokio::select! {
                        _ = &mut shutdown_rx => {
                            debug!("WHEP server shutting down");
                            break;
                        }
                        accepted = listener.accept() => {
                            match accepted {
                                Ok((tcp, _)) => {
                                    let state = state.clone();
                                    tokio::spawn(handle_whep_conn(tcp, state));
                                }
                                Err(e) => warn!("WHEP accept error: {e}"),
                            }
                        }
                    }
                }
            });
            self.server_shutdown_tx = Some(shutdown_tx);
            self.server_task = Some(task);
        } else {
            // ZeroTrustPqc mode: signaling runs exclusively over PqcControlServer (:8765).
            self.active_uri = build_active_uri(&self.config);
            state.stats.lock().await.active_uri = self.active_uri.clone();
        }

        let mut st = self.stats.lock().await;
        st.active_uri = self.active_uri.clone();
        st.cipher_suite = cipher_suite;
        Ok(self.active_uri.clone())
    }

    async fn connect_client(
        &mut self,
        target_uri: &str,
        session: Option<StreamSessionInfo>,
    ) -> Result<(), TransportError> {
        let is_pqc = target_uri.starts_with("koestream+webrtc://");
        let (target_addr, whep_host_port, whep_path) = if is_pqc {
            let host_port = target_uri
                .trim_start_matches("koestream+webrtc://")
                .split('/')
                .next()
                .unwrap_or("");
            let addr: SocketAddr = host_port.parse().map_err(|e| {
                TransportError::InvalidConfig(format!("invalid koestream+webrtc addr: {e}"))
            })?;
            (addr, host_port.to_string(), String::new())
        } else {
            let stripped = target_uri.strip_prefix("http://").ok_or_else(|| {
                TransportError::InvalidConfig(format!("unsupported WHEP URI: {target_uri}"))
            })?;
            let (host_port, path) = match stripped.split_once('/') {
                Some((hp, p)) => (hp, format!("/{p}")),
                None => (stripped, "/whep".to_string()),
            };
            let addr: SocketAddr = host_port
                .parse()
                .map_err(|e| TransportError::InvalidConfig(format!("invalid WHEP host: {e}")))?;
            (addr, host_port.to_string(), path)
        };

        let local_ip = resolve_outbound_local_ip(target_addr).await;
        let udp = match UdpSocket::bind(SocketAddr::new(local_ip, 0)).await {
            Ok(s) => Arc::new(s),
            Err(_) => Arc::new(UdpSocket::bind("0.0.0.0:0").await?),
        };
        let cand_addr = SocketAddr::new(local_ip, udp.local_addr()?.port());

        let mut rtc = build_rtc_config(&self.config, false).build(Instant::now());
        let cand = Candidate::host(cand_addr, "udp")
            .map_err(|e| TransportError::WebRtc(format!("invalid client ICE candidate: {e}")))?;
        rtc.add_local_candidate(cand);

        let mut change = rtc.sdp_api();
        let initial_video_mid = if !self.config.audio_only {
            Some(change.add_media(MediaKind::Video, Direction::RecvOnly, None, None, None))
        } else {
            None
        };
        let initial_audio_mid =
            Some(change.add_media(MediaKind::Audio, Direction::RecvOnly, None, None, None));
        let (offer, pending) = change
            .apply()
            .ok_or_else(|| TransportError::WebRtc("failed to generate SDP offer".into()))?;
        let offer_sdp = offer.to_sdp_string();

        let answer_sdp = if is_pqc {
            let sess = session.as_ref().ok_or_else(|| {
                TransportError::Forbidden("ZeroTrustPqc WebRTC requires StreamSessionInfo".into())
            })?;
            let client = ControlClient::new(target_addr, sess.cert_sha256);
            let (ans, _loc) = client
                .exchange_webrtc_offer(&sess.session_token, &offer_sdp)
                .await?;
            ans
        } else {
            // Standard Open WHEP HTTP POST
            let mut tcp = TcpStream::connect(target_addr).await?;
            let resp = send_http_over_stream(
                &mut tcp,
                "POST",
                &whep_path,
                &whep_host_port,
                &[("Content-Type", "application/sdp")],
                offer_sdp.as_bytes(),
            )
            .await?;
            if resp.status != 200 && resp.status != 201 {
                return Err(TransportError::WebRtc(format!(
                    "WHEP POST failed with HTTP {}",
                    resp.status
                )));
            }
            self.whep_resource_path = resp.header("location").map(|s| s.to_string());
            self.whep_server_addr = Some(target_addr);
            String::from_utf8(resp.body)
                .map_err(|_| TransportError::WebRtc("invalid UTF-8 WHEP answer".into()))?
        };

        let answer = SdpAnswer::from_sdp_string(&answer_sdp)
            .map_err(|e| TransportError::WebRtc(format!("invalid SDP answer: {e}")))?;
        rtc.sdp_api()
            .accept_answer(pending, answer)
            .map_err(|e| TransportError::WebRtc(format!("accept_answer failed: {e}")))?;

        let (media_tx, media_rx) = mpsc::channel(256);
        self.media_rx = Some(media_rx);
        self.active_uri = target_uri.to_string();

        let video_codec = self.config.video_codec;
        let audio_codec = self.config.audio_config.codec;
        let audio_channels = self.config.audio_config.channels;
        let sframe_cipher = if is_pqc && self.config.webrtc.sframe_pqc_enabled {
            session
                .as_ref()
                .and_then(|s| s.session_keys.as_ref())
                .map(|k| MediaCipher::new(k.media_key))
        } else {
            None
        };

        let stats = self.stats.clone();
        stats.lock().await.active_uri = target_uri.to_string();

        let (shutdown_tx, mut shutdown_rx) = oneshot::channel();
        let task = tokio::spawn(async move {
            let v_depack = video_packetizer(video_codec);
            let mut v_assembler = RtpVideoAssembler::new();
            let a_opus = OpusPacketizer;
            let a_pcm = PcmRtpPacketizer {
                channels: audio_channels,
            };
            let mut cipher = sframe_cipher;
            let mut video_mid: Option<Mid> = initial_video_mid;
            let mut audio_mid: Option<Mid> = initial_audio_mid;
            let mut ssrc_is_video: HashMap<Ssrc, bool> = HashMap::new();
            let mut got_video_keyframe = false;
            let mut last_pli_at: Option<Instant> = None;
            let mut pli_attempts = 0u8;
            let mut buf = vec![0u8; 65536];
            let mut next_timeout = Instant::now() + Duration::from_millis(10);

            loop {
                let mut immediate_ticks = 0u8;
                loop {
                    match rtc.poll_output() {
                        Ok(Output::Timeout(t)) => {
                            let now = Instant::now();
                            if t <= now && immediate_ticks < 64 {
                                immediate_ticks += 1;
                                if let Err(e) = rtc.handle_input(Input::Timeout(now)) {
                                    warn!("WebRTC client timeout input error: {e}");
                                    break;
                                }
                                continue;
                            }
                            next_timeout = t;
                            break;
                        }
                        Ok(Output::Transmit(tx)) => {
                            immediate_ticks = 0;
                            let _ = udp.send_to(&tx.contents, tx.destination).await;
                        }
                        Ok(Output::Event(ev)) => match ev {
                            Event::MediaAdded(ma) => match ma.kind {
                                MediaKind::Video => video_mid = Some(ma.mid),
                                MediaKind::Audio => audio_mid = Some(ma.mid),
                            },
                            Event::RtpPacket(pkt) => {
                                let mid = pkt.header.ext_vals.mid;
                                let is_video = match mid {
                                    Some(m) => {
                                        let is_v = video_mid == Some(m);
                                        ssrc_is_video.insert(pkt.header.ssrc, is_v);
                                        is_v
                                    }
                                    None => ssrc_is_video
                                        .get(&pkt.header.ssrc)
                                        .copied()
                                        .unwrap_or_else(|| {
                                            pkt.header.payload_type != 111.into()
                                                && pkt.header.payload_type != 99.into()
                                        }),
                                };
                                let is_audio = !is_video && (audio_mid.is_some() || mid.is_none());

                                let raw_payload = if let Some(c) = cipher.as_mut() {
                                    match c.decrypt_media_frame(&pkt.payload, true) {
                                        Ok((_, plain)) => plain,
                                        Err(e) => {
                                            debug!("WebRTC SFrame decrypt failed: {e}");
                                            continue;
                                        }
                                    }
                                } else {
                                    pkt.payload.to_vec()
                                };

                                let mut rtp_pkt = RtpPacket::new(
                                    *pkt.header.payload_type,
                                    pkt.header.marker,
                                    pkt.header.sequence_number,
                                    pkt.header.timestamp,
                                    *pkt.header.ssrc,
                                    raw_payload,
                                );
                                rtp_pkt.extension = false;

                                {
                                    let mut st = stats.lock().await;
                                    st.packets_received += 1;
                                    st.bytes_received += rtp_pkt.payload.len() as u64;
                                }

                                if is_video && !is_audio {
                                    let prev_dropped = v_assembler.dropped_incomplete_frames();
                                    let assembled =
                                        v_assembler.push(rtp_pkt, video_codec, &*v_depack);
                                    let new_dropped = v_assembler.dropped_incomplete_frames();
                                    if new_dropped > prev_dropped {
                                        stats.lock().await.packets_lost +=
                                            new_dropped - prev_dropped;
                                    }
                                    if let Some(frame) = assembled {
                                        if frame.is_keyframe {
                                            got_video_keyframe = true;
                                        } else if !got_video_keyframe
                                            && pli_attempts < 6
                                            && last_pli_at.is_none_or(|t| {
                                                t.elapsed() >= Duration::from_millis(450)
                                            })
                                        {
                                            if let Some(mid) = video_mid {
                                                let mut direct = rtc.direct_api();
                                                if let Some(rx) = direct.stream_rx_by_mid(mid, None)
                                                {
                                                    rx.request_keyframe(
                                                        str0m::media::KeyframeRequestKind::Pli,
                                                    );
                                                    last_pli_at = Some(Instant::now());
                                                    pli_attempts = pli_attempts.saturating_add(1);
                                                }
                                            }
                                        }
                                        let pts_us =
                                            (u64::from(frame.timestamp).saturating_mul(100)) / 9;
                                        let _ = media_tx.try_send(ReceivedMedia::Video(
                                            EncodedVideoFrame {
                                                codec: video_codec,
                                                is_keyframe: frame.is_keyframe,
                                                pts_us: pts_us as i64,
                                                width: 0,
                                                height: 0,
                                                data: frame.data,
                                            },
                                        ));
                                    }
                                } else {
                                    let d = match audio_codec {
                                        AudioCodec::Opus => {
                                            a_opus.depacketize(std::slice::from_ref(&rtp_pkt))
                                        }
                                        AudioCodec::Pcm48k => {
                                            a_pcm.depacketize(std::slice::from_ref(&rtp_pkt))
                                        }
                                    };
                                    if !d.is_empty() {
                                        let pts_us = (u64::from(rtp_pkt.timestamp)
                                            .saturating_mul(1000))
                                            / 48;
                                        let _ = media_tx.try_send(ReceivedMedia::Audio(
                                            EncodedAudioFrame {
                                                codec: audio_codec,
                                                sample_rate: 48_000,
                                                channels: audio_channels,
                                                pts_us: pts_us as i64,
                                                data: d,
                                            },
                                        ));
                                    }
                                }
                            }
                            Event::PeerStats(ps) => {
                                let mut st = stats.lock().await;
                                if let Some(rtt) = ps.rtt {
                                    st.rtt_ms = rtt.as_secs_f64() * 1000.0;
                                }
                            }
                            _ => {}
                        },
                        Err(e) => {
                            warn!("WebRTC client poll_output error: {e}");
                            break;
                        }
                    }
                }

                if !rtc.is_alive() {
                    break;
                }

                let sleep_dur = next_timeout
                    .saturating_duration_since(Instant::now())
                    .min(Duration::from_millis(10));
                tokio::select! {
                    _ = &mut shutdown_rx => {
                        rtc.disconnect();
                        break;
                    }
                    _ = tokio::time::sleep(sleep_dur) => {
                        let _ = rtc.handle_input(Input::Timeout(Instant::now()));
                    }
                    recv = udp.recv_from(&mut buf) => {
                        if let Ok((n, source)) = recv {
                            if let Ok(contents) = buf[..n].try_into() {
                                let recv = Receive {
                                    proto: Protocol::Udp,
                                    source,
                                    destination: cand_addr,
                                    contents,
                                };
                                let _ = rtc.handle_input(Input::Receive(Instant::now(), recv));
                            }
                        }
                    }
                }
            }
        });

        self.client_shutdown_tx = Some(shutdown_tx);
        self.client_task = Some(task);
        Ok(())
    }

    async fn send_video_nalu(&mut self, frame: &EncodedVideoFrame) -> Result<(), TransportError> {
        let Some(state) = self.server_state.clone() else {
            return Err(TransportError::Closed);
        };
        let packetizer = video_packetizer(frame.codec);
        let rtp_ts = ((frame.pts_us as u64).wrapping_mul(9) / 100) as u32;
        let packets =
            packetizer.packetize(&frame.data, rtp_ts, VIDEO_SSRC, 1, 1100, frame.is_keyframe);
        let peers = state.peers.read().await;
        let mut sent = 0u64;
        let mut bytes = 0u64;
        for pkt in packets {
            for handle in peers.values() {
                let msg = PeerWriteMsg {
                    is_video: true,
                    is_keyframe: frame.is_keyframe,
                    rtp_ts,
                    marker: pkt.marker,
                    payload: pkt.payload.clone(),
                };
                if handle.tx.try_send(msg).is_ok() {
                    sent += 1;
                    bytes += pkt.payload.len() as u64;
                }
            }
        }
        let active = peers.len();
        drop(peers);

        let mut st = state.stats.lock().await;
        st.packets_sent += sent;
        st.bytes_sent += bytes;
        st.active_clients = active;
        *self.stats.lock().await = st.clone();
        Ok(())
    }

    async fn send_audio_frame(&mut self, frame: &EncodedAudioFrame) -> Result<(), TransportError> {
        let Some(state) = self.server_state.clone() else {
            return Err(TransportError::Closed);
        };
        let rtp_ts = ((frame.pts_us as u64).wrapping_mul(48) / 1000) as u32;
        let packets = match frame.codec {
            AudioCodec::Opus => {
                OpusPacketizer.packetize(&frame.data, rtp_ts, AUDIO_SSRC, 1, 1100, false)
            }
            AudioCodec::Pcm48k => PcmRtpPacketizer {
                channels: frame.channels,
            }
            .packetize(&frame.data, rtp_ts, AUDIO_SSRC, 1, 1100, false),
        };
        let peers = state.peers.read().await;
        let mut sent = 0u64;
        let mut bytes = 0u64;
        for pkt in packets {
            for handle in peers.values() {
                let msg = PeerWriteMsg {
                    is_video: false,
                    is_keyframe: false,
                    rtp_ts,
                    marker: pkt.marker,
                    payload: pkt.payload.clone(),
                };
                if handle.tx.try_send(msg).is_ok() {
                    sent += 1;
                    bytes += pkt.payload.len() as u64;
                }
            }
        }
        let active = peers.len();
        drop(peers);

        let mut st = state.stats.lock().await;
        st.packets_sent += sent;
        st.bytes_sent += bytes;
        st.active_clients = active;
        *self.stats.lock().await = st.clone();
        Ok(())
    }

    fn active_uri(&self) -> String {
        self.active_uri.clone()
    }

    fn stats(&self) -> TransportStats {
        if let Some(state) = &self.server_state {
            let mut st = state
                .stats
                .try_lock()
                .map(|s| s.clone())
                .unwrap_or_else(|_| self.stats.try_lock().map(|s| s.clone()).unwrap_or_default());
            if let Ok(peers) = state.peers.try_read() {
                st.active_clients = peers.len();
            }
            return st;
        }
        self.stats.try_lock().map(|s| s.clone()).unwrap_or_default()
    }

    fn take_media_receiver(&mut self) -> Option<mpsc::Receiver<ReceivedMedia>> {
        self.media_rx.take()
    }

    async fn shutdown(&mut self) -> Result<(), TransportError> {
        if let (Some(addr), Some(res_path)) =
            (self.whep_server_addr.take(), self.whep_resource_path.take())
        {
            if let Ok(mut tcp) = TcpStream::connect(addr).await {
                let _ = send_http_over_stream(
                    &mut tcp,
                    "DELETE",
                    &res_path,
                    &addr.to_string(),
                    &[],
                    &[],
                )
                .await;
            }
        }
        if let Some(tx) = self.client_shutdown_tx.take() {
            let _ = tx.send(());
        }
        if let Some(task) = self.client_task.take() {
            let _ = task.await;
        }
        if let Some(state) = self.server_state.take() {
            let mut peers = state.peers.write().await;
            for (_, mut h) in peers.drain() {
                if let Some(tx) = h.shutdown_tx.take() {
                    let _ = tx.send(());
                }
            }
        }
        if let Some(tx) = self.server_shutdown_tx.take() {
            let _ = tx.send(());
        }
        if let Some(task) = self.server_task.take() {
            let _ = task.await;
        }
        Ok(())
    }
}

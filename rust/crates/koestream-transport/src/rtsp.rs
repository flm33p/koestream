use std::collections::{HashMap, VecDeque};
use std::net::SocketAddr;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

use async_trait::async_trait;
use base64::engine::general_purpose::STANDARD as BASE64_STANDARD;
use base64::Engine;
use koestream_crypto::{
    build_pqc_client_config, build_pqc_server_config, generate_self_signed_peer_cert, FrameType,
    MediaCipher, PeerCertificate, SecurityMode,
};
use koestream_media::{
    video_packetizer, AudioCodec, EncodedAudioFrame, EncodedVideoFrame, OpusPacketizer,
    PcmRtpPacketizer, RtpPacket, RtpPacketizer, RtpVideoAssembler, VideoCodec,
};
use rand::rngs::OsRng;
use rand::RngCore;
use rustls::pki_types::ServerName;
use sha2::{Digest, Sha256};
use tokio::io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt};
use tokio::net::{TcpListener, TcpStream, UdpSocket};
use tokio::sync::{mpsc, oneshot, Mutex, Notify, RwLock};
use tokio::task::JoinHandle;
use tokio_rustls::{TlsAcceptor, TlsConnector};
use tracing::{debug, warn};

use crate::control::{SessionRegistry, SESSION_TOKEN_HEADER};
use crate::error::TransportError;
use crate::impairment::{precise_sleep, DelayedUdpSender, ImpairmentEngine};
use crate::traits::MediaTransport;
use crate::types::{
    build_active_uri, ReceivedMedia, RtspOpenAuth, RtspTransportMode, RtspVersionPolicy,
    StreamSessionInfo, TransportConfig, TransportStats,
};

const MAX_RTSP_HEADERS: usize = 32 * 1024;
const MAX_RTSP_BODY: usize = 1024 * 1024;
const PT_VIDEO: u8 = 96;
const PT_AUDIO: u8 = 97;
const SSRC_VIDEO: u32 = 0x4B4F_4556;
const SSRC_AUDIO: u32 = 0x4B4F_4541;
const CH_VIDEO_RTP: u8 = 0;
const CH_AUDIO_RTP: u8 = 2;

/// Parsed RTSP request.
#[derive(Debug, Clone)]
pub struct RtspRequest {
    pub method: String,
    pub uri: String,
    pub version: String,
    pub headers: HashMap<String, String>,
    pub body: Vec<u8>,
}

impl RtspRequest {
    pub fn header(&self, name: &str) -> Option<&str> {
        self.headers
            .get(&name.to_ascii_lowercase())
            .map(|s| s.as_str())
    }
}

/// Parsed RTSP response.
#[derive(Debug, Clone)]
pub struct RtspResponse {
    pub version: String,
    pub status: u16,
    pub reason: String,
    pub headers: HashMap<String, String>,
    pub body: Vec<u8>,
}

impl RtspResponse {
    pub fn header(&self, name: &str) -> Option<&str> {
        self.headers
            .get(&name.to_ascii_lowercase())
            .map(|s| s.as_str())
    }
}

/// Interleaved binary frame or parsed RTSP response on a TCP/TLS connection.
#[derive(Debug, Clone)]
enum RtspStreamItem {
    Response(RtspResponse),
    Interleaved { channel: u8, payload: Vec<u8> },
}

/// Generates an RFC 8866 SDP description for the active stream configuration.
pub fn build_sdp(config: &TransportConfig) -> String {
    let mut sdp = String::new();
    sdp.push_str("v=0\r\n");
    sdp.push_str(&format!(
        "o=- 1 1 IN IP4 {}\r\n",
        config.advertised_ip.trim()
    ));
    sdp.push_str("s=KoeStream Live\r\n");
    sdp.push_str(&format!("c=IN IP4 {}\r\n", config.advertised_ip.trim()));
    sdp.push_str("t=0 0\r\n");

    if !config.audio_only {
        sdp.push_str(&format!("m=video 0 RTP/AVP {PT_VIDEO}\r\n"));
        sdp.push_str(&format!(
            "a=rtpmap:{PT_VIDEO} {}/90000\r\n",
            config.video_codec.sdp_mime()
        ));
        if config.video_codec == VideoCodec::H264 {
            sdp.push_str(&format!("a=fmtp:{PT_VIDEO} packetization-mode=1\r\n"));
        }
        sdp.push_str("a=control:trackID=0\r\n");
    }

    sdp.push_str(&format!("m=audio 0 RTP/AVP {PT_AUDIO}\r\n"));
    match config.audio_config.codec {
        AudioCodec::Opus => {
            sdp.push_str(&format!("a=rtpmap:{PT_AUDIO} opus/48000/2\r\n"));
            let fec = if config.audio_config.inband_fec { 1 } else { 0 };
            sdp.push_str(&format!(
                "a=fmtp:{PT_AUDIO} minptime={};useinbandfec={fec}\r\n",
                config.audio_config.frame_duration.duration_ms()
            ));
        }
        AudioCodec::Pcm48k => {
            sdp.push_str(&format!(
                "a=rtpmap:{PT_AUDIO} L16/48000/{}\r\n",
                config.audio_config.channels.max(1)
            ));
        }
    }
    sdp.push_str("a=control:trackID=1\r\n");
    sdp
}

/// Parsed SDP track summary.
#[derive(Debug, Clone, Default)]
pub struct ParsedSdp {
    pub has_video: bool,
    pub has_audio: bool,
    pub video_codec: Option<VideoCodec>,
    pub audio_codec: Option<AudioCodec>,
    pub video_pt: u8,
    pub audio_pt: u8,
    pub video_control: String,
    pub audio_control: String,
}

/// Parses key fields from an RFC 8866 SDP answer.
pub fn parse_sdp(sdp: &str) -> ParsedSdp {
    let mut parsed = ParsedSdp {
        video_pt: PT_VIDEO,
        audio_pt: PT_AUDIO,
        video_control: "trackID=0".to_string(),
        audio_control: "trackID=1".to_string(),
        ..Default::default()
    };
    let mut section = "";
    for raw in sdp.lines() {
        let line = raw.trim();
        if line.starts_with("m=video ") {
            section = "video";
            parsed.has_video = true;
            if let Some(pt) = line
                .split_whitespace()
                .nth(3)
                .and_then(|s| s.parse::<u8>().ok())
            {
                parsed.video_pt = pt;
            }
        } else if line.starts_with("m=audio ") {
            section = "audio";
            parsed.has_audio = true;
            if let Some(pt) = line
                .split_whitespace()
                .nth(3)
                .and_then(|s| s.parse::<u8>().ok())
            {
                parsed.audio_pt = pt;
            }
        } else if let Some(rtpmap) = line.strip_prefix("a=rtpmap:") {
            let lower = rtpmap.to_ascii_lowercase();
            if section == "video" {
                if lower.contains("h264") {
                    parsed.video_codec = Some(VideoCodec::H264);
                } else if lower.contains("h265") || lower.contains("hevc") {
                    parsed.video_codec = Some(VideoCodec::H265);
                } else if lower.contains("av1") {
                    parsed.video_codec = Some(VideoCodec::Av1);
                }
            } else if section == "audio" {
                if lower.contains("opus") {
                    parsed.audio_codec = Some(AudioCodec::Opus);
                } else if lower.contains("l16") || lower.contains("pcm") {
                    parsed.audio_codec = Some(AudioCodec::Pcm48k);
                }
            }
        } else if let Some(ctrl) = line.strip_prefix("a=control:") {
            if section == "video" {
                parsed.video_control = ctrl.trim().to_string();
            } else if section == "audio" {
                parsed.audio_control = ctrl.trim().to_string();
            }
        }
    }
    parsed
}

trait AsyncRtspStream: AsyncRead + AsyncWrite + Unpin + Send {}
impl<T: AsyncRead + AsyncWrite + Unpin + Send> AsyncRtspStream for T {}

async fn write_rtsp_response(
    stream: &mut (dyn AsyncWrite + Unpin + Send),
    version: &str,
    status: u16,
    reason: &str,
    cseq: &str,
    headers: &[(&str, &str)],
    body: &[u8],
) -> Result<(), TransportError> {
    let mut head = format!("{version} {status} {reason}\r\nCSeq: {cseq}\r\n");
    for (k, v) in headers {
        head.push_str(&format!("{k}: {v}\r\n"));
    }
    if !body.is_empty() {
        head.push_str(&format!("Content-Length: {}\r\n", body.len()));
    }
    head.push_str("\r\n");
    stream.write_all(head.as_bytes()).await?;
    if !body.is_empty() {
        stream.write_all(body).await?;
    }
    stream.flush().await?;
    Ok(())
}

async fn read_rtsp_request(
    stream: &mut (dyn AsyncRead + Unpin + Send),
) -> Result<Option<RtspRequest>, TransportError> {
    let mut buf = Vec::with_capacity(2048);
    let header_end = loop {
        if let Some(pos) = buf.windows(4).position(|w| w == b"\r\n\r\n") {
            break pos;
        }
        if buf.len() >= MAX_RTSP_HEADERS {
            return Err(TransportError::Protocol("RTSP headers too large".into()));
        }
        let mut tmp = [0u8; 1024];
        let n = stream.read(&mut tmp).await?;
        if n == 0 {
            if buf.is_empty() {
                return Ok(None);
            }
            return Err(TransportError::Protocol(
                "unexpected EOF reading RTSP request".into(),
            ));
        }
        buf.extend_from_slice(&tmp[..n]);
    };

    let text = std::str::from_utf8(&buf[..header_end])
        .map_err(|_| TransportError::Protocol("invalid UTF-8 in RTSP request".into()))?;
    let mut lines = text.split("\r\n");
    let req_line = lines
        .next()
        .ok_or_else(|| TransportError::Protocol("empty RTSP request line".into()))?;
    let mut parts = req_line.split_whitespace();
    let method = parts
        .next()
        .ok_or_else(|| TransportError::Protocol("missing RTSP method".into()))?
        .to_string();
    let uri = parts
        .next()
        .ok_or_else(|| TransportError::Protocol("missing RTSP URI".into()))?
        .to_string();
    let version = parts
        .next()
        .ok_or_else(|| TransportError::Protocol("missing RTSP version".into()))?
        .to_string();

    let mut headers = HashMap::new();
    for line in lines {
        if let Some((k, v)) = line.split_once(':') {
            headers.insert(k.trim().to_ascii_lowercase(), v.trim().to_string());
        }
    }

    let content_length = headers
        .get("content-length")
        .and_then(|v| v.parse::<usize>().ok())
        .unwrap_or(0);
    if content_length > MAX_RTSP_BODY {
        return Err(TransportError::Protocol("RTSP body too large".into()));
    }

    let mut body = buf[header_end + 4..].to_vec();
    while body.len() < content_length {
        let mut tmp = vec![0u8; (content_length - body.len()).min(4096)];
        let n = stream.read(&mut tmp).await?;
        if n == 0 {
            break;
        }
        body.extend_from_slice(&tmp[..n]);
    }
    body.truncate(content_length);

    Ok(Some(RtspRequest {
        method,
        uri,
        version,
        headers,
        body,
    }))
}

async fn write_rtsp_request(
    stream: &mut (dyn AsyncWrite + Unpin + Send),
    method: &str,
    uri: &str,
    version: &str,
    cseq: u32,
    headers: &[(&str, &str)],
) -> Result<(), TransportError> {
    let mut req = format!("{method} {uri} {version}\r\nCSeq: {cseq}\r\n");
    for (k, v) in headers {
        req.push_str(&format!("{k}: {v}\r\n"));
    }
    req.push_str("\r\n");
    stream.write_all(req.as_bytes()).await?;
    stream.flush().await?;
    Ok(())
}

async fn read_rtsp_item(
    stream: &mut (dyn AsyncRead + Unpin + Send),
    carry: &mut Vec<u8>,
) -> Result<Option<RtspStreamItem>, TransportError> {
    if carry.is_empty() {
        let mut tmp = [0u8; 4096];
        let n = stream.read(&mut tmp).await?;
        if n == 0 {
            return Ok(None);
        }
        carry.extend_from_slice(&tmp[..n]);
    }

    // Interleaved binary frame: '$' (0x24) | channel (1B) | length (2B BE) | payload
    if carry[0] == b'$' {
        while carry.len() < 4 {
            let mut tmp = [0u8; 256];
            let n = stream.read(&mut tmp).await?;
            if n == 0 {
                return Ok(None);
            }
            carry.extend_from_slice(&tmp[..n]);
        }
        let channel = carry[1];
        let len = u16::from_be_bytes([carry[2], carry[3]]) as usize;
        let total = 4 + len;
        while carry.len() < total {
            let mut tmp = vec![0u8; (total - carry.len()).min(8192)];
            let n = stream.read(&mut tmp).await?;
            if n == 0 {
                return Ok(None);
            }
            carry.extend_from_slice(&tmp[..n]);
        }
        let payload = carry[4..total].to_vec();
        carry.drain(..total);
        return Ok(Some(RtspStreamItem::Interleaved { channel, payload }));
    }

    // Text RTSP response
    let header_end = loop {
        if let Some(pos) = carry.windows(4).position(|w| w == b"\r\n\r\n") {
            break pos;
        }
        if carry.len() >= MAX_RTSP_HEADERS {
            return Err(TransportError::Protocol(
                "RTSP response headers too large".into(),
            ));
        }
        let mut tmp = [0u8; 2048];
        let n = stream.read(&mut tmp).await?;
        if n == 0 {
            return Ok(None);
        }
        carry.extend_from_slice(&tmp[..n]);
    };

    let text = std::str::from_utf8(&carry[..header_end])
        .map_err(|_| TransportError::Protocol("invalid UTF-8 in RTSP response".into()))?
        .to_string();
    let mut lines = text.split("\r\n");
    let status_line = lines
        .next()
        .ok_or_else(|| TransportError::Protocol("empty RTSP status line".into()))?;
    let mut parts = status_line.splitn(3, ' ');
    let version = parts.next().unwrap_or("RTSP/1.0").to_string();
    let status = parts
        .next()
        .and_then(|s| s.parse::<u16>().ok())
        .ok_or_else(|| TransportError::Protocol("invalid RTSP status code".into()))?;
    let reason = parts.next().unwrap_or("").to_string();

    let mut headers = HashMap::new();
    for line in lines {
        if let Some((k, v)) = line.split_once(':') {
            headers.insert(k.trim().to_ascii_lowercase(), v.trim().to_string());
        }
    }
    let content_length = headers
        .get("content-length")
        .and_then(|v| v.parse::<usize>().ok())
        .unwrap_or(0);
    let body_start = header_end + 4;
    let total = body_start + content_length;
    while carry.len() < total {
        let mut tmp = vec![0u8; (total - carry.len()).min(4096)];
        let n = stream.read(&mut tmp).await?;
        if n == 0 {
            return Ok(None);
        }
        carry.extend_from_slice(&tmp[..n]);
    }
    let body = carry[body_start..total].to_vec();
    carry.drain(..total);
    Ok(Some(RtspStreamItem::Response(RtspResponse {
        version,
        status,
        reason,
        headers,
        body,
    })))
}

fn pack_interleaved(channel: u8, payload: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(4 + payload.len());
    out.push(b'$');
    out.push(channel);
    out.extend_from_slice(&(payload.len() as u16).to_be_bytes());
    out.extend_from_slice(payload);
    out
}

fn parse_client_ports(transport_hdr: &str) -> Option<(u16, u16)> {
    for part in transport_hdr.split(';') {
        if let Some(range) = part.trim().strip_prefix("client_port=") {
            if let Some((rtp_s, rtcp_s)) = range.split_once('-') {
                if let (Ok(rtp), Ok(rtcp)) = (rtp_s.parse::<u16>(), rtcp_s.parse::<u16>()) {
                    return Some((rtp, rtcp));
                }
            } else if let Ok(rtp) = range.parse::<u16>() {
                return Some((rtp, rtp.saturating_add(1)));
            }
        }
    }
    None
}

fn parse_server_ports(transport_hdr: &str) -> Option<(u16, u16)> {
    for part in transport_hdr.split(';') {
        if let Some(range) = part.trim().strip_prefix("server_port=") {
            if let Some((rtp_s, rtcp_s)) = range.split_once('-') {
                if let (Ok(rtp), Ok(rtcp)) = (rtp_s.parse::<u16>(), rtcp_s.parse::<u16>()) {
                    return Some((rtp, rtcp));
                }
            }
        }
    }
    None
}

fn parse_host_port(uri: &str, default_port: u16) -> Result<(String, u16, bool), TransportError> {
    let (is_tls, rest) = if let Some(r) = uri.strip_prefix("rtsps://") {
        (true, r)
    } else if let Some(r) = uri.strip_prefix("rtsp://") {
        (false, r)
    } else {
        return Err(TransportError::InvalidConfig(format!(
            "unsupported RTSP URI scheme: {uri}"
        )));
    };
    let authority = rest.split('/').next().unwrap_or(rest);
    let (host, port) = if let Some(stripped) = authority.strip_prefix('[') {
        let (h, p_rest) = stripped
            .split_once(']')
            .ok_or_else(|| TransportError::InvalidConfig("invalid IPv6 RTSP host".into()))?;
        let port = p_rest
            .strip_prefix(':')
            .and_then(|s| s.parse::<u16>().ok())
            .unwrap_or(default_port);
        (h.to_string(), port)
    } else if let Some((h, p)) = authority.rsplit_once(':') {
        let port = p
            .parse::<u16>()
            .map_err(|_| TransportError::InvalidConfig(format!("invalid RTSP port: {p}")))?;
        (h.to_string(), port)
    } else {
        (authority.to_string(), default_port)
    };
    Ok((host, port, is_tls))
}

fn sha256_hex(input: &str) -> String {
    let mut h = Sha256::new();
    h.update(input.as_bytes());
    hex::encode(h.finalize())
}

fn verify_open_auth(
    auth: &RtspOpenAuth,
    req: &RtspRequest,
    server_nonce: &str,
) -> Result<(), (u16, String)> {
    match auth {
        RtspOpenAuth::None => Ok(()),
        RtspOpenAuth::Basic { username, password } => {
            let expected = BASE64_STANDARD.encode(format!("{username}:{password}"));
            let expected_hdr = format!("Basic {expected}");
            if req.header("authorization") == Some(expected_hdr.as_str()) {
                Ok(())
            } else {
                Err((401, "Basic realm=\"KoeStream\"".to_string()))
            }
        }
        RtspOpenAuth::Digest { username, password } => {
            let Some(hdr) = req.header("authorization") else {
                return Err((
                    401,
                    format!(
                        "Digest realm=\"KoeStream\", algorithm=SHA-256, nonce=\"{server_nonce}\""
                    ),
                ));
            };
            let Some(params) = hdr.strip_prefix("Digest ") else {
                return Err((
                    401,
                    format!(
                        "Digest realm=\"KoeStream\", algorithm=SHA-256, nonce=\"{server_nonce}\""
                    ),
                ));
            };
            let mut kv = HashMap::new();
            for item in params.split(',') {
                if let Some((k, v)) = item.trim().split_once('=') {
                    kv.insert(k.trim().to_ascii_lowercase(), v.trim().trim_matches('"'));
                }
            }
            let ha1 = sha256_hex(&format!("{username}:KoeStream:{password}"));
            let ha2 = sha256_hex(&format!("{}:{}", req.method, req.uri));
            let expected = sha256_hex(&format!("{ha1}:{server_nonce}:{ha2}"));
            if kv.get("username") == Some(&username.as_str())
                && kv.get("response") == Some(&expected.as_str())
            {
                Ok(())
            } else {
                Err((
                    401,
                    format!(
                        "Digest realm=\"KoeStream\", algorithm=SHA-256, nonce=\"{server_nonce}\""
                    ),
                ))
            }
        }
    }
}

enum OutboundMediaPacket {
    Interleaved { frame: Vec<u8> },
    UdpVideo { data: Vec<u8> },
    UdpAudio { data: Vec<u8> },
}

struct ServerClientEntry {
    id: u64,
    tx: mpsc::Sender<OutboundMediaPacket>,
    udp_cipher: Option<Arc<Mutex<MediaCipher>>>,
    is_udp: bool,
}

struct RtspServerState {
    config: TransportConfig,
    sessions: Arc<SessionRegistry>,
    clients: RwLock<Vec<ServerClientEntry>>,
    next_client_id: AtomicU64,
    shutdown_notify: Notify,
    stats: Mutex<TransportStats>,
    nonce: String,
    video_seq: Mutex<u16>,
    audio_seq: Mutex<u16>,
}

/// Real RTSP 1.0 + 2.0 + `rtsps://` (TLS 1.3 PQC) transport implementing [`MediaTransport`].
pub struct RtspTransport {
    config: TransportConfig,
    sessions: Arc<SessionRegistry>,
    cert: Option<Arc<PeerCertificate>>,
    active_uri: String,
    stats: Arc<Mutex<TransportStats>>,
    server_state: Option<Arc<RtspServerState>>,
    server_shutdown_tx: Option<oneshot::Sender<()>>,
    server_task: Option<JoinHandle<()>>,
    client_shutdown_tx: Option<oneshot::Sender<()>>,
    client_task: Option<JoinHandle<()>>,
    media_rx: Option<mpsc::Receiver<ReceivedMedia>>,
}

impl RtspTransport {
    pub fn new(config: TransportConfig, sessions: Arc<SessionRegistry>) -> Self {
        let active_uri = build_active_uri(&config);
        Self {
            config,
            sessions,
            cert: None,
            active_uri,
            stats: Arc::new(Mutex::new(TransportStats::default())),
            server_state: None,
            server_shutdown_tx: None,
            server_task: None,
            client_shutdown_tx: None,
            client_task: None,
            media_rx: None,
        }
    }

    /// Reuses a TLS certificate (shared with `PqcControlServer`) for `rtsps://`.
    pub fn with_certificate(mut self, cert: Arc<PeerCertificate>) -> Self {
        self.cert = Some(cert);
        self
    }

    /// Returns the actual bound TCP port after `start_server`.
    pub fn bound_port(&self) -> u16 {
        self.config.rtsp.port
    }
}

#[async_trait]
impl MediaTransport for RtspTransport {
    async fn start_server(&mut self) -> Result<String, TransportError> {
        let bind_addr: SocketAddr = format!("{}:{}", self.config.bind_ip, self.config.rtsp.port)
            .parse()
            .map_err(|e| TransportError::InvalidConfig(format!("invalid RTSP bind addr: {e}")))?;
        let listener = TcpListener::bind(bind_addr).await?;
        let actual_port = listener.local_addr()?.port();
        self.config.rtsp.port = actual_port;
        self.active_uri = build_active_uri(&self.config);

        let security_mode = self.config.effective_media_security_mode();
        let tls_acceptor = if security_mode == SecurityMode::ZeroTrustPqc {
            let cert = match &self.cert {
                Some(c) => c.clone(),
                None => {
                    let c = Arc::new(generate_self_signed_peer_cert(
                        "koestream-rtsp",
                        std::slice::from_ref(&self.config.advertised_ip),
                    )?);
                    self.cert = Some(c.clone());
                    c
                }
            };
            let cfg = build_pqc_server_config(cert.cert_der.clone(), cert.key_der.to_vec())?;
            Some(TlsAcceptor::from(cfg))
        } else {
            None
        };

        let mut nonce_bytes = [0u8; 16];
        OsRng.fill_bytes(&mut nonce_bytes);

        let cipher_suite = match security_mode {
            SecurityMode::Open => "Open (No Media Encryption)".to_string(),
            SecurityMode::ZeroTrustPqc => match self.config.effective_rtsp_transport() {
                RtspTransportMode::TcpInterleaved => {
                    "TLS1.3-X25519MLKEM768 (Interleaved)".to_string()
                }
                RtspTransportMode::UdpUnicast => {
                    "TLS1.3-X25519MLKEM768 + ChaCha20-Poly1305 (UDP)".to_string()
                }
            },
        };

        let mut init_stats = self.stats.lock().await;
        init_stats.active_uri = self.active_uri.clone();
        init_stats.cipher_suite = cipher_suite.clone();
        drop(init_stats);

        let state = Arc::new(RtspServerState {
            config: self.config.clone(),
            sessions: self.sessions.clone(),
            clients: RwLock::new(Vec::new()),
            next_client_id: AtomicU64::new(1),
            shutdown_notify: Notify::new(),
            stats: Mutex::new(TransportStats {
                active_uri: self.active_uri.clone(),
                cipher_suite,
                ..Default::default()
            }),
            nonce: hex::encode(nonce_bytes),
            video_seq: Mutex::new(1),
            audio_seq: Mutex::new(1),
        });
        self.server_state = Some(state.clone());

        let (shutdown_tx, mut shutdown_rx) = oneshot::channel();
        let task = tokio::spawn(async move {
            loop {
                tokio::select! {
                    _ = &mut shutdown_rx => {
                        debug!("RTSP server shutting down");
                        break;
                    }
                    accepted = listener.accept() => {
                        match accepted {
                            Ok((tcp, peer_addr)) => {
                                let state = state.clone();
                                let acceptor = tls_acceptor.clone();
                                tokio::spawn(async move {
                                    if let Err(err) = handle_rtsp_server_conn(tcp, peer_addr, acceptor, state).await {
                                        debug!("RTSP client {peer_addr} ended: {err}");
                                    }
                                });
                            }
                            Err(e) => warn!("RTSP accept error: {e}"),
                        }
                    }
                }
            }
        });

        self.server_shutdown_tx = Some(shutdown_tx);
        self.server_task = Some(task);
        Ok(self.active_uri.clone())
    }

    async fn connect_client(
        &mut self,
        target_uri: &str,
        session: Option<StreamSessionInfo>,
    ) -> Result<(), TransportError> {
        let (host, port, is_tls) = parse_host_port(target_uri, self.config.rtsp.port)?;
        let addr: SocketAddr = format!("{host}:{port}").parse().or_else(|_| {
            tokio::task::block_in_place(|| {
                use std::net::ToSocketAddrs;
                (host.as_str(), port)
                    .to_socket_addrs()
                    .ok()
                    .and_then(|mut it| it.next())
                    .ok_or_else(|| {
                        TransportError::InvalidConfig(format!("cannot resolve {host}:{port}"))
                    })
            })
        })?;

        let tcp = TcpStream::connect(addr).await?;
        let mut stream: Box<dyn AsyncRtspStream> = if is_tls {
            let expected_pin = session.as_ref().and_then(|s| s.cert_sha256);
            let client_cfg = build_pqc_client_config(expected_pin)?;
            let connector = TlsConnector::from(client_cfg);
            let server_name = ServerName::try_from("localhost")
                .map_err(|e| TransportError::Tls(format!("invalid server name: {e}")))?;
            let tls = connector
                .connect(server_name, tcp)
                .await
                .map_err(|e| TransportError::Tls(format!("rtsps TLS connect failed: {e}")))?;
            Box::new(tls)
        } else {
            Box::new(tcp)
        };

        let rtsp_ver = match self.config.rtsp.version_policy {
            RtspVersionPolicy::Rtsp2Only => "RTSP/2.0",
            RtspVersionPolicy::Auto => "RTSP/2.0",
        };
        let mut auth_headers: Vec<(String, String)> = Vec::new();
        if let Some(sess) = &session {
            if !sess.session_token.is_empty() {
                auth_headers.push((SESSION_TOKEN_HEADER.to_string(), sess.session_token.clone()));
            }
        }
        if let RtspOpenAuth::Basic { username, password } = &self.config.rtsp.open_auth {
            let enc = BASE64_STANDARD.encode(format!("{username}:{password}"));
            auth_headers.push(("Authorization".to_string(), format!("Basic {enc}")));
        }

        let hdr_refs = |extra: &[(&str, &str)]| -> Vec<(String, String)> {
            let mut v = auth_headers.clone();
            for (k, val) in extra {
                v.push(((*k).to_string(), (*val).to_string()));
            }
            v
        };

        let mut carry = Vec::new();
        let mut cseq = 1u32;

        // 1. OPTIONS
        let h = hdr_refs(&[]);
        let h_slice: Vec<(&str, &str)> = h.iter().map(|(k, v)| (k.as_str(), v.as_str())).collect();
        write_rtsp_request(
            &mut *stream,
            "OPTIONS",
            target_uri,
            rtsp_ver,
            cseq,
            &h_slice,
        )
        .await?;
        cseq += 1;
        let opts_resp = read_rtsp_response_only(&mut *stream, &mut carry).await?;
        ensure_rtsp_ok(&opts_resp)?;

        // 2. DESCRIBE
        let h = hdr_refs(&[("Accept", "application/sdp")]);
        let h_slice: Vec<(&str, &str)> = h.iter().map(|(k, v)| (k.as_str(), v.as_str())).collect();
        write_rtsp_request(
            &mut *stream,
            "DESCRIBE",
            target_uri,
            rtsp_ver,
            cseq,
            &h_slice,
        )
        .await?;
        cseq += 1;
        let desc_resp = read_rtsp_response_only(&mut *stream, &mut carry).await?;
        ensure_rtsp_ok(&desc_resp)?;
        let sdp_text = String::from_utf8(desc_resp.body)
            .map_err(|_| TransportError::Protocol("invalid UTF-8 SDP".into()))?;
        let sdp = parse_sdp(&sdp_text);

        let transport_mode = self.config.effective_rtsp_transport();
        let mut session_id = String::new();
        let mut video_udp: Option<UdpSocket> = None;
        let mut audio_udp: Option<UdpSocket> = None;

        // 3. SETUP video track (if present)
        if sdp.has_video {
            let track_uri = format!("{target_uri}/{}", sdp.video_control);
            let transport_hdr = match transport_mode {
                RtspTransportMode::TcpInterleaved => {
                    format!(
                        "RTP/AVP/TCP;unicast;interleaved={CH_VIDEO_RTP}-{}",
                        CH_VIDEO_RTP + 1
                    )
                }
                RtspTransportMode::UdpUnicast => {
                    let sock = UdpSocket::bind("0.0.0.0:0").await?;
                    let port = sock.local_addr()?.port();
                    video_udp = Some(sock);
                    format!("RTP/AVP/UDP;unicast;client_port={port}-{}", port + 1)
                }
            };
            let h = hdr_refs(&[("Transport", &transport_hdr)]);
            let h_slice: Vec<(&str, &str)> =
                h.iter().map(|(k, v)| (k.as_str(), v.as_str())).collect();
            write_rtsp_request(&mut *stream, "SETUP", &track_uri, rtsp_ver, cseq, &h_slice).await?;
            cseq += 1;
            let resp = read_rtsp_response_only(&mut *stream, &mut carry).await?;
            ensure_rtsp_ok(&resp)?;
            if let Some(s) = resp.header("session") {
                session_id = s.split(';').next().unwrap_or(s).trim().to_string();
            }
            let _ = resp.header("transport").and_then(parse_server_ports);
        }

        // 4. SETUP audio track (if present)
        if sdp.has_audio {
            let track_uri = format!("{target_uri}/{}", sdp.audio_control);
            let transport_hdr = match transport_mode {
                RtspTransportMode::TcpInterleaved => {
                    format!(
                        "RTP/AVP/TCP;unicast;interleaved={CH_AUDIO_RTP}-{}",
                        CH_AUDIO_RTP + 1
                    )
                }
                RtspTransportMode::UdpUnicast => {
                    let sock = UdpSocket::bind("0.0.0.0:0").await?;
                    let port = sock.local_addr()?.port();
                    audio_udp = Some(sock);
                    format!("RTP/AVP/UDP;unicast;client_port={port}-{}", port + 1)
                }
            };
            let mut extra = vec![("Transport", transport_hdr.as_str())];
            if !session_id.is_empty() {
                extra.push(("Session", session_id.as_str()));
            }
            let h = hdr_refs(&extra);
            let h_slice: Vec<(&str, &str)> =
                h.iter().map(|(k, v)| (k.as_str(), v.as_str())).collect();
            write_rtsp_request(&mut *stream, "SETUP", &track_uri, rtsp_ver, cseq, &h_slice).await?;
            cseq += 1;
            let resp = read_rtsp_response_only(&mut *stream, &mut carry).await?;
            ensure_rtsp_ok(&resp)?;
            if session_id.is_empty() {
                if let Some(s) = resp.header("session") {
                    session_id = s.split(';').next().unwrap_or(s).trim().to_string();
                }
            }
        }

        // 5. PLAY
        let mut play_extra = Vec::new();
        if !session_id.is_empty() {
            play_extra.push(("Session", session_id.as_str()));
        }
        let h = hdr_refs(&play_extra);
        let h_slice: Vec<(&str, &str)> = h.iter().map(|(k, v)| (k.as_str(), v.as_str())).collect();
        write_rtsp_request(&mut *stream, "PLAY", target_uri, rtsp_ver, cseq, &h_slice).await?;
        let play_resp = read_rtsp_response_only(&mut *stream, &mut carry).await?;
        ensure_rtsp_ok(&play_resp)?;

        let (media_tx, media_rx) = mpsc::channel(256);
        self.media_rx = Some(media_rx);
        self.active_uri = target_uri.to_string();

        let video_codec = sdp.video_codec.unwrap_or(self.config.video_codec);
        let audio_codec = sdp.audio_codec.unwrap_or(self.config.audio_config.codec);
        let audio_channels = self.config.audio_config.channels;
        let udp_cipher = if is_tls {
            session
                .as_ref()
                .and_then(|s| s.session_keys.as_ref())
                .map(|k| MediaCipher::new(k.media_key))
        } else {
            None
        };

        let stats = self.stats.clone();
        {
            let mut st = stats.lock().await;
            st.active_uri = target_uri.to_string();
        }
        let (shutdown_tx, mut shutdown_rx) = oneshot::channel();
        let target_uri_owned = target_uri.to_string();
        let rtsp_ver_owned = rtsp_ver.to_string();
        let session_id_owned = session_id.clone();

        let task = tokio::spawn(async move {
            let v_depack = video_packetizer(video_codec);
            let mut v_assembler = RtpVideoAssembler::new();
            let mut a_opus = OpusPacketizer;
            let mut a_pcm = PcmRtpPacketizer {
                channels: audio_channels,
            };
            let mut v_cipher = udp_cipher;
            let mut a_cipher = v_cipher_clone_from_session(&session);

            if transport_mode == RtspTransportMode::TcpInterleaved {
                loop {
                    tokio::select! {
                        _ = &mut shutdown_rx => {
                            let _ = write_rtsp_request(
                                &mut *stream,
                                "TEARDOWN",
                                &target_uri_owned,
                                &rtsp_ver_owned,
                                cseq + 1,
                                &[("Session", &session_id_owned)],
                            ).await;
                            break;
                        }
                        item = read_rtsp_item(&mut *stream, &mut carry) => {
                            match item {
                                Ok(Some(RtspStreamItem::Interleaved { channel, payload })) => {
                                    handle_incoming_rtp(
                                        channel == CH_VIDEO_RTP,
                                        &payload,
                                        video_codec,
                                        audio_codec,
                                        audio_channels,
                                        &*v_depack,
                                        &mut v_assembler,
                                        &mut a_opus,
                                        &mut a_pcm,
                                        &media_tx,
                                        &stats,
                                    ).await;
                                }
                                Ok(Some(RtspStreamItem::Response(_))) => {}
                                Ok(None) | Err(_) => break,
                            }
                        }
                    }
                }
            } else {
                let mut v_buf = vec![0u8; 65536];
                let mut a_buf = vec![0u8; 65536];
                loop {
                    tokio::select! {
                        _ = &mut shutdown_rx => {
                            let _ = write_rtsp_request(
                                &mut *stream,
                                "TEARDOWN",
                                &target_uri_owned,
                                &rtsp_ver_owned,
                                cseq + 1,
                                &[("Session", &session_id_owned)],
                            ).await;
                            break;
                        }
                        item = read_rtsp_item(&mut *stream, &mut carry) => {
                            match item {
                                Ok(Some(RtspStreamItem::Response(_))) | Ok(Some(RtspStreamItem::Interleaved { .. })) => {}
                                Ok(None) | Err(_) => break,
                            }
                        }
                        res = recv_opt_udp(&video_udp, &mut v_buf) => {
                            if let Ok(n) = res {
                                let raw = if let Some(cipher) = v_cipher.as_mut() {
                                    match cipher.decrypt_media_frame(&v_buf[..n], true) {
                                        Ok((_, plain)) => plain,
                                        Err(e) => {
                                            debug!("RTSP UDP video decrypt failed: {e}");
                                            continue;
                                        }
                                    }
                                } else {
                                    v_buf[..n].to_vec()
                                };
                                handle_incoming_rtp(
                                    true,
                                    &raw,
                                    video_codec,
                                    audio_codec,
                                    audio_channels,
                                    &*v_depack,
                                    &mut v_assembler,
                                    &mut a_opus,
                                    &mut a_pcm,
                                    &media_tx,
                                    &stats,
                                ).await;
                            }
                        }
                        res = recv_opt_udp(&audio_udp, &mut a_buf) => {
                            if let Ok(n) = res {
                                let raw = if let Some(cipher) = a_cipher.as_mut() {
                                    match cipher.decrypt_media_frame(&a_buf[..n], true) {
                                        Ok((_, plain)) => plain,
                                        Err(e) => {
                                            debug!("RTSP UDP audio decrypt failed: {e}");
                                            continue;
                                        }
                                    }
                                } else {
                                    a_buf[..n].to_vec()
                                };
                                handle_incoming_rtp(
                                    false,
                                    &raw,
                                    video_codec,
                                    audio_codec,
                                    audio_channels,
                                    &*v_depack,
                                    &mut v_assembler,
                                    &mut a_opus,
                                    &mut a_pcm,
                                    &media_tx,
                                    &stats,
                                ).await;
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
        let start_seq = *state.video_seq.lock().await;
        let packets = packetizer.packetize(
            &frame.data,
            rtp_ts,
            SSRC_VIDEO,
            start_seq,
            1200,
            frame.is_keyframe,
        );
        *state.video_seq.lock().await = start_seq.wrapping_add(packets.len() as u16);

        let clients = state.clients.read().await;
        let mut sent_packets = 0u64;
        let mut sent_bytes = 0u64;
        let frame_type = if frame.is_keyframe {
            FrameType::VideoKeyframe
        } else {
            FrameType::VideoDelta
        };
        for pkt in packets {
            let wire = pkt.encode();
            for client in clients.iter() {
                let msg = if client.is_udp {
                    let data = if let Some(cipher) = &client.udp_cipher {
                        cipher
                            .lock()
                            .await
                            .encrypt_media_frame(frame_type, 0, &wire)?
                    } else {
                        wire.clone()
                    };
                    OutboundMediaPacket::UdpVideo { data }
                } else {
                    OutboundMediaPacket::Interleaved {
                        frame: pack_interleaved(CH_VIDEO_RTP, &wire),
                    }
                };
                if client.tx.try_send(msg).is_ok() {
                    sent_packets += 1;
                    sent_bytes += wire.len() as u64;
                }
            }
        }
        let active = clients.len();
        drop(clients);

        let mut st = state.stats.lock().await;
        st.packets_sent += sent_packets;
        st.bytes_sent += sent_bytes;
        st.active_clients = active;
        *self.stats.lock().await = st.clone();
        Ok(())
    }

    async fn send_audio_frame(&mut self, frame: &EncodedAudioFrame) -> Result<(), TransportError> {
        let Some(state) = self.server_state.clone() else {
            return Err(TransportError::Closed);
        };
        let rtp_ts = ((frame.pts_us as u64).wrapping_mul(48) / 1000) as u32;
        let start_seq = *state.audio_seq.lock().await;
        let packets = match frame.codec {
            AudioCodec::Opus => {
                OpusPacketizer.packetize(&frame.data, rtp_ts, SSRC_AUDIO, start_seq, 1200, false)
            }
            AudioCodec::Pcm48k => PcmRtpPacketizer {
                channels: frame.channels,
            }
            .packetize(&frame.data, rtp_ts, SSRC_AUDIO, start_seq, 1200, false),
        };
        *state.audio_seq.lock().await = start_seq.wrapping_add(packets.len() as u16);

        let clients = state.clients.read().await;
        let mut sent_packets = 0u64;
        let mut sent_bytes = 0u64;
        for pkt in packets {
            let wire = pkt.encode();
            for client in clients.iter() {
                let msg = if client.is_udp {
                    let data = if let Some(cipher) = &client.udp_cipher {
                        cipher
                            .lock()
                            .await
                            .encrypt_media_frame(FrameType::Audio, 0, &wire)?
                    } else {
                        wire.clone()
                    };
                    OutboundMediaPacket::UdpAudio { data }
                } else {
                    OutboundMediaPacket::Interleaved {
                        frame: pack_interleaved(CH_AUDIO_RTP, &wire),
                    }
                };
                if client.tx.try_send(msg).is_ok() {
                    sent_packets += 1;
                    sent_bytes += wire.len() as u64;
                }
            }
        }
        let active = clients.len();
        drop(clients);

        let mut st = state.stats.lock().await;
        st.packets_sent += sent_packets;
        st.bytes_sent += sent_bytes;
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
            if let Ok(clients) = state.clients.try_read() {
                st.active_clients = clients.len();
            }
            return st;
        }
        self.stats.try_lock().map(|s| s.clone()).unwrap_or_default()
    }

    fn take_media_receiver(&mut self) -> Option<mpsc::Receiver<ReceivedMedia>> {
        self.media_rx.take()
    }

    async fn shutdown(&mut self) -> Result<(), TransportError> {
        if let Some(state) = self.server_state.take() {
            state.shutdown_notify.notify_waiters();
            state.clients.write().await.clear();
            state.stats.lock().await.active_clients = 0;
        }
        if let Some(tx) = self.server_shutdown_tx.take() {
            let _ = tx.send(());
        }
        if let Some(task) = self.server_task.take() {
            let _ = task.await;
        }
        if let Some(tx) = self.client_shutdown_tx.take() {
            let _ = tx.send(());
        }
        if let Some(task) = self.client_task.take() {
            let _ = task.await;
        }
        Ok(())
    }
}

fn v_cipher_clone_from_session(session: &Option<StreamSessionInfo>) -> Option<MediaCipher> {
    session
        .as_ref()
        .filter(|s| s.security_mode == SecurityMode::ZeroTrustPqc)
        .and_then(|s| s.session_keys.as_ref())
        .map(|k| MediaCipher::new(k.media_key))
}

async fn recv_opt_udp(sock: &Option<UdpSocket>, buf: &mut [u8]) -> std::io::Result<usize> {
    match sock {
        Some(s) => s.recv(buf).await,
        None => std::future::pending().await,
    }
}

fn ensure_rtsp_ok(resp: &RtspResponse) -> Result<(), TransportError> {
    if resp.status == 200 {
        Ok(())
    } else if resp.status == 401 {
        Err(TransportError::AuthRequired(resp.reason.clone()))
    } else if resp.status == 403 {
        Err(TransportError::Forbidden(resp.reason.clone()))
    } else {
        Err(TransportError::Rtsp {
            status: resp.status,
            reason: resp.reason.clone(),
        })
    }
}

async fn read_rtsp_response_only(
    stream: &mut (dyn AsyncRead + Unpin + Send),
    carry: &mut Vec<u8>,
) -> Result<RtspResponse, TransportError> {
    loop {
        match read_rtsp_item(stream, carry).await? {
            Some(RtspStreamItem::Response(r)) => return Ok(r),
            Some(RtspStreamItem::Interleaved { .. }) => continue,
            None => {
                return Err(TransportError::Protocol(
                    "RTSP connection closed before response".into(),
                ))
            }
        }
    }
}

#[allow(clippy::too_many_arguments)]
async fn handle_incoming_rtp(
    is_video: bool,
    raw_rtp: &[u8],
    video_codec: VideoCodec,
    audio_codec: AudioCodec,
    audio_channels: u8,
    v_depack: &dyn RtpPacketizer,
    v_assembler: &mut RtpVideoAssembler,
    a_opus: &mut OpusPacketizer,
    a_pcm: &mut PcmRtpPacketizer,
    media_tx: &mpsc::Sender<ReceivedMedia>,
    stats: &Arc<Mutex<TransportStats>>,
) {
    let Ok(pkt) = RtpPacket::decode(raw_rtp) else {
        return;
    };
    {
        let mut st = stats.lock().await;
        st.packets_received += 1;
        st.bytes_received += raw_rtp.len() as u64;
    }

    if is_video {
        let prev_dropped = v_assembler.dropped_incomplete_frames();
        let assembled = v_assembler.push(pkt, video_codec, v_depack);
        let new_dropped = v_assembler.dropped_incomplete_frames();
        if new_dropped > prev_dropped {
            stats.lock().await.packets_lost += new_dropped - prev_dropped;
        }
        if let Some(done) = assembled {
            let pts_us = (u64::from(done.timestamp).saturating_mul(100)) / 9;
            let frame = EncodedVideoFrame {
                codec: video_codec,
                is_keyframe: done.is_keyframe,
                pts_us: pts_us as i64,
                width: 0,
                height: 0,
                data: done.data,
            };
            let _ = media_tx.try_send(ReceivedMedia::Video(frame));
        }
    } else {
        let data = match audio_codec {
            AudioCodec::Opus => a_opus.depacketize(std::slice::from_ref(&pkt)),
            AudioCodec::Pcm48k => a_pcm.depacketize(std::slice::from_ref(&pkt)),
        };
        if !data.is_empty() {
            let pts_us = (u64::from(pkt.timestamp).saturating_mul(1000)) / 48;
            let frame = EncodedAudioFrame {
                codec: audio_codec,
                sample_rate: 48_000,
                channels: audio_channels,
                pts_us: pts_us as i64,
                data,
            };
            let _ = media_tx.try_send(ReceivedMedia::Audio(frame));
        }
    }
}

fn drain_rtsp_inbound_playing(buf: &mut Vec<u8>) -> Result<Vec<RtspRequest>, TransportError> {
    let mut requests = Vec::new();
    while !buf.is_empty() {
        // Interleaved binary frame (e.g. RTCP Receiver Report on TCP interleaved):
        // '$' (0x24) | channel (1B) | length (2B BE) | payload
        if buf[0] == b'$' {
            if buf.len() < 4 {
                break;
            }
            let len = u16::from_be_bytes([buf[2], buf[3]]) as usize;
            let total = 4 + len;
            if buf.len() < total {
                break;
            }
            buf.drain(..total);
            continue;
        }

        let Some(header_end) = buf.windows(4).position(|w| w == b"\r\n\r\n") else {
            if buf.len() >= MAX_RTSP_HEADERS {
                return Err(TransportError::Protocol("RTSP headers too large".into()));
            }
            break;
        };

        let text = std::str::from_utf8(&buf[..header_end])
            .map_err(|_| TransportError::Protocol("invalid UTF-8 in RTSP request".into()))?;
        let mut lines = text.split("\r\n");
        let req_line = lines
            .next()
            .ok_or_else(|| TransportError::Protocol("empty RTSP request line".into()))?;
        let mut parts = req_line.split_whitespace();
        let method = parts
            .next()
            .ok_or_else(|| TransportError::Protocol("missing RTSP method".into()))?
            .to_string();
        let uri = parts
            .next()
            .ok_or_else(|| TransportError::Protocol("missing RTSP URI".into()))?
            .to_string();
        let version = parts
            .next()
            .ok_or_else(|| TransportError::Protocol("missing RTSP version".into()))?
            .to_string();

        let mut headers = HashMap::new();
        for line in lines {
            if let Some((k, v)) = line.split_once(':') {
                headers.insert(k.trim().to_ascii_lowercase(), v.trim().to_string());
            }
        }

        let content_length = headers
            .get("content-length")
            .and_then(|v| v.parse::<usize>().ok())
            .unwrap_or(0);
        if content_length > MAX_RTSP_BODY {
            return Err(TransportError::Protocol("RTSP body too large".into()));
        }

        let body_start = header_end + 4;
        let total = body_start + content_length;
        if buf.len() < total {
            break;
        }
        let body = buf[body_start..total].to_vec();
        buf.drain(..total);

        requests.push(RtspRequest {
            method,
            uri,
            version,
            headers,
            body,
        });
    }
    Ok(requests)
}

async fn handle_rtsp_server_conn(
    tcp: TcpStream,
    peer_addr: SocketAddr,
    tls_acceptor: Option<TlsAcceptor>,
    state: Arc<RtspServerState>,
) -> Result<(), TransportError> {
    let is_pqc = tls_acceptor.is_some();
    let mut stream: Box<dyn AsyncRtspStream> = if let Some(acc) = tls_acceptor {
        let tls = acc
            .accept(tcp)
            .await
            .map_err(|e| TransportError::Tls(format!("rtsps accept failed: {e}")))?;
        Box::new(tls)
    } else {
        Box::new(tcp)
    };

    let session_id = format!("{:08X}", rand::random::<u32>());
    let mut is_udp = false;
    let mut video_dest: Option<SocketAddr> = None;
    let mut audio_dest: Option<SocketAddr> = None;
    let mut video_udp_sock: Option<Arc<UdpSocket>> = None;
    let mut audio_udp_sock: Option<Arc<UdpSocket>> = None;
    let mut session_media_key: Option<[u8; 32]> = None;

    let (media_tx, mut media_rx) = mpsc::channel::<OutboundMediaPacket>(2048);
    let mut impairment = state
        .config
        .impairment
        .filter(|c| !c.is_noop())
        .map(ImpairmentEngine::new);
    let mut video_udp_sched: Option<DelayedUdpSender> = None;
    let mut audio_udp_sched: Option<DelayedUdpSender> = None;
    let mut tcp_fifo: VecDeque<(Instant, Vec<u8>)> = VecDeque::new();
    let mut hol_blocked_until = Instant::now();
    let mut playing = false;
    let mut registered_client_id: Option<u64> = None;
    let mut inbound_buf: Vec<u8> = Vec::with_capacity(2048);
    let mut read_tmp = [0u8; 2048];

    loop {
        if playing {
            // Flush any FIFO TCP frames whose propagation/HoL stall deadline has elapsed.
            let mut flush_failed = false;
            while let Some((deliver_at, _)) = tcp_fifo.front() {
                if *deliver_at <= Instant::now() {
                    if let Some((_, frame)) = tcp_fifo.pop_front() {
                        if stream.write_all(&frame).await.is_err() {
                            flush_failed = true;
                            break;
                        }
                        let _ = stream.flush().await;
                    }
                } else {
                    break;
                }
            }
            if flush_failed {
                break;
            }

            let next_tcp_wait = tcp_fifo
                .front()
                .map(|(deliver_at, _)| deliver_at.saturating_duration_since(Instant::now()));

            tokio::select! {
                _ = state.shutdown_notify.notified() => {
                    break;
                }
                _ = async {
                    match next_tcp_wait {
                        Some(wait) => precise_sleep(wait).await,
                        None => std::future::pending::<()>().await,
                    }
                } => {}
                pkt = media_rx.recv() => {
                    let Some(pkt) = pkt else { break; };
                    match pkt {
                        OutboundMediaPacket::Interleaved { frame, .. } => {
                            if let Some(eng) = impairment.as_mut() {
                                let now = Instant::now();
                                let mut deliver_at = (now + eng.next_delay()).max(hol_blocked_until);
                                if eng.should_drop() {
                                    // Emulate TCP reliable retransmission RTT / Head-of-Line blocking stall.
                                    let rtt_stall = (eng.base_delay() * 2).max(Duration::from_millis(8));
                                    deliver_at += rtt_stall;
                                    hol_blocked_until = deliver_at;
                                }
                                if deliver_at <= now && tcp_fifo.is_empty() {
                                    if stream.write_all(&frame).await.is_err() {
                                        break;
                                    }
                                    let _ = stream.flush().await;
                                } else {
                                    tcp_fifo.push_back((deliver_at, frame));
                                }
                            } else {
                                if stream.write_all(&frame).await.is_err() {
                                    break;
                                }
                                let _ = stream.flush().await;
                            }
                        }
                        OutboundMediaPacket::UdpVideo { data } => {
                            if let (Some(sock), Some(dest)) = (&video_udp_sock, video_dest) {
                                if let Some(eng) = impairment.as_mut() {
                                    if eng.should_drop() {
                                        continue;
                                    }
                                    let delay = eng.next_delay();
                                    if delay.is_zero() {
                                        let _ = sock.send_to(&data, dest).await;
                                    } else {
                                        let sched = video_udp_sched
                                            .get_or_insert_with(|| DelayedUdpSender::new(sock.clone()));
                                        sched.send_after(delay, dest, data);
                                    }
                                } else {
                                    let _ = sock.send_to(&data, dest).await;
                                }
                            }
                        }
                        OutboundMediaPacket::UdpAudio { data } => {
                            if let (Some(sock), Some(dest)) = (&audio_udp_sock, audio_dest) {
                                if let Some(eng) = impairment.as_mut() {
                                    if eng.should_drop() {
                                        continue;
                                    }
                                    let delay = eng.next_delay();
                                    if delay.is_zero() {
                                        let _ = sock.send_to(&data, dest).await;
                                    } else {
                                        let sched = audio_udp_sched
                                            .get_or_insert_with(|| DelayedUdpSender::new(sock.clone()));
                                        sched.send_after(delay, dest, data);
                                    }
                                } else {
                                    let _ = sock.send_to(&data, dest).await;
                                }
                            }
                        }
                    }
                }
                read_res = stream.read(&mut read_tmp) => {
                    match read_res {
                        Ok(0) | Err(_) => break,
                        Ok(n) => {
                            inbound_buf.extend_from_slice(&read_tmp[..n]);
                            match drain_rtsp_inbound_playing(&mut inbound_buf) {
                                Ok(reqs) => {
                                    let mut teardown = false;
                                    for req in reqs {
                                        let cseq = req.header("cseq").unwrap_or("0");
                                        let resp_ver = if req.version == "RTSP/2.0" {
                                            "RTSP/2.0"
                                        } else {
                                            "RTSP/1.0"
                                        };
                                        match req.method.as_str() {
                                            "TEARDOWN" => {
                                                let _ = write_rtsp_response(
                                                    &mut *stream,
                                                    resp_ver,
                                                    200,
                                                    "OK",
                                                    cseq,
                                                    &[("Session", &session_id)],
                                                    &[],
                                                )
                                                .await;
                                                teardown = true;
                                                break;
                                            }
                                            "GET_PARAMETER" => {
                                                let _ = write_rtsp_response(
                                                    &mut *stream,
                                                    resp_ver,
                                                    200,
                                                    "OK",
                                                    cseq,
                                                    &[("Session", &session_id)],
                                                    &[],
                                                )
                                                .await;
                                            }
                                            "OPTIONS" => {
                                                let _ = write_rtsp_response(
                                                    &mut *stream,
                                                    resp_ver,
                                                    200,
                                                    "OK",
                                                    cseq,
                                                    &[
                                                        (
                                                            "Public",
                                                            "OPTIONS, DESCRIBE, SETUP, PLAY, GET_PARAMETER, TEARDOWN",
                                                        ),
                                                        ("Session", &session_id),
                                                    ],
                                                    &[],
                                                )
                                                .await;
                                            }
                                            _ => {}
                                        }
                                    }
                                    if teardown {
                                        break;
                                    }
                                }
                                Err(_) => break,
                            }
                        }
                    }
                }
            }
            continue;
        }

        let req_opt = tokio::select! {
            _ = state.shutdown_notify.notified() => break,
            res = read_rtsp_request(&mut *stream) => res?,
        };
        let Some(req) = req_opt else {
            break;
        };
        let cseq = req.header("cseq").unwrap_or("0").to_string();

        // Enforce RTSP version policy (RFC 7826).
        if state.config.rtsp.version_policy == RtspVersionPolicy::Rtsp2Only
            && req.version == "RTSP/1.0"
        {
            write_rtsp_response(
                &mut *stream,
                "RTSP/2.0",
                505,
                "RTSP Version Not Supported",
                &cseq,
                &[],
                &[],
            )
            .await?;
            continue;
        }

        let resp_ver = if req.version == "RTSP/2.0" {
            "RTSP/2.0"
        } else {
            "RTSP/1.0"
        };

        // Zero-Trust PQC token gate on DESCRIBE / SETUP / PLAY.
        if is_pqc && matches!(req.method.as_str(), "DESCRIBE" | "SETUP" | "PLAY") {
            let Some(token) = req.header(SESSION_TOKEN_HEADER) else {
                write_rtsp_response(&mut *stream, resp_ver, 403, "Forbidden", &cseq, &[], &[])
                    .await?;
                continue;
            };
            let Some(active) = state.sessions.get_by_token(token).await else {
                write_rtsp_response(&mut *stream, resp_ver, 403, "Forbidden", &cseq, &[], &[])
                    .await?;
                continue;
            };
            session_media_key = Some(active.keys.media_key);
        }

        // Open-mode optional Basic/Digest auth.
        if !is_pqc && req.method != "OPTIONS" {
            if let Err((code, challenge)) =
                verify_open_auth(&state.config.rtsp.open_auth, &req, &state.nonce)
            {
                write_rtsp_response(
                    &mut *stream,
                    resp_ver,
                    code,
                    "Unauthorized",
                    &cseq,
                    &[("WWW-Authenticate", &challenge)],
                    &[],
                )
                .await?;
                continue;
            }
        }

        match req.method.as_str() {
            "OPTIONS" => {
                write_rtsp_response(
                    &mut *stream,
                    resp_ver,
                    200,
                    "OK",
                    &cseq,
                    &[(
                        "Public",
                        "OPTIONS, DESCRIBE, SETUP, PLAY, GET_PARAMETER, TEARDOWN",
                    )],
                    &[],
                )
                .await?;
            }
            "GET_PARAMETER" => {
                write_rtsp_response(
                    &mut *stream,
                    resp_ver,
                    200,
                    "OK",
                    &cseq,
                    &[("Session", &session_id)],
                    &[],
                )
                .await?;
            }
            "DESCRIBE" => {
                let sdp = build_sdp(&state.config);
                write_rtsp_response(
                    &mut *stream,
                    resp_ver,
                    200,
                    "OK",
                    &cseq,
                    &[("Content-Type", "application/sdp")],
                    sdp.as_bytes(),
                )
                .await?;
            }
            "SETUP" => {
                let transport_req = req.header("transport").unwrap_or("");
                let is_audio = req.uri.contains("trackID=1");
                if transport_req.to_ascii_uppercase().contains("TCP")
                    || transport_req.contains("interleaved")
                {
                    is_udp = false;
                    let ch = if is_audio { CH_AUDIO_RTP } else { CH_VIDEO_RTP };
                    let reply_transport =
                        format!("RTP/AVP/TCP;unicast;interleaved={ch}-{}", ch + 1);
                    write_rtsp_response(
                        &mut *stream,
                        resp_ver,
                        200,
                        "OK",
                        &cseq,
                        &[("Transport", &reply_transport), ("Session", &session_id)],
                        &[],
                    )
                    .await?;
                } else {
                    is_udp = true;
                    let Some((client_rtp, client_rtcp)) = parse_client_ports(transport_req) else {
                        write_rtsp_response(
                            &mut *stream,
                            resp_ver,
                            461,
                            "Unsupported Transport",
                            &cseq,
                            &[],
                            &[],
                        )
                        .await?;
                        continue;
                    };
                    let sock = Arc::new(UdpSocket::bind("0.0.0.0:0").await?);
                    let srv_port = sock.local_addr()?.port();
                    let dest = SocketAddr::new(peer_addr.ip(), client_rtp);
                    if is_audio {
                        audio_dest = Some(dest);
                        audio_udp_sock = Some(sock);
                    } else {
                        video_dest = Some(dest);
                        video_udp_sock = Some(sock);
                    }
                    let reply_transport = format!(
                        "RTP/AVP/UDP;unicast;client_port={client_rtp}-{client_rtcp};server_port={srv_port}-{}",
                        srv_port + 1
                    );
                    write_rtsp_response(
                        &mut *stream,
                        resp_ver,
                        200,
                        "OK",
                        &cseq,
                        &[("Transport", &reply_transport), ("Session", &session_id)],
                        &[],
                    )
                    .await?;
                }
            }
            "PLAY" => {
                let udp_cipher = if is_udp && is_pqc {
                    session_media_key.map(|k| Arc::new(Mutex::new(MediaCipher::new(k))))
                } else {
                    None
                };
                let cid = state.next_client_id.fetch_add(1, Ordering::Relaxed);
                {
                    let mut clients = state.clients.write().await;
                    clients.push(ServerClientEntry {
                        id: cid,
                        tx: media_tx.clone(),
                        udp_cipher,
                        is_udp,
                    });
                    let active = clients.len();
                    drop(clients);
                    state.stats.lock().await.active_clients = active;
                }
                registered_client_id = Some(cid);
                playing = true;
                write_rtsp_response(
                    &mut *stream,
                    resp_ver,
                    200,
                    "OK",
                    &cseq,
                    &[("Session", &session_id)],
                    &[],
                )
                .await?;
            }
            "TEARDOWN" => {
                write_rtsp_response(
                    &mut *stream,
                    resp_ver,
                    200,
                    "OK",
                    &cseq,
                    &[("Session", &session_id)],
                    &[],
                )
                .await?;
                break;
            }
            _ => {
                write_rtsp_response(
                    &mut *stream,
                    resp_ver,
                    405,
                    "Method Not Allowed",
                    &cseq,
                    &[],
                    &[],
                )
                .await?;
            }
        }
    }

    if let Some(cid) = registered_client_id {
        let mut clients = state.clients.write().await;
        clients.retain(|c| c.id != cid);
        let active = clients.len();
        drop(clients);
        state.stats.lock().await.active_clients = active;
    }

    Ok(())
}

use std::collections::{HashMap, VecDeque};
use std::future::Future;
use std::net::SocketAddr;
use std::pin::Pin;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, OnceLock};
use std::time::{Duration, Instant};

use koestream_crypto::{
    build_pqc_client_config, build_pqc_server_config, generate_self_signed_peer_cert,
    CryptoService, HybridHandshakeInit, PeerCertificate, PeerPairingInfo, SecurityMode,
    SessionKeys,
};
use rand::rngs::OsRng;
use rand::RngCore;
use rustls::pki_types::ServerName;
use serde::{Deserialize, Serialize};
use tokio::io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt};
use tokio::net::{TcpListener, TcpStream};
use tokio::sync::{oneshot, Mutex, RwLock};
use tokio::task::JoinHandle;
use tokio_rustls::{TlsAcceptor, TlsConnector};
use tracing::{debug, warn};

use crate::error::TransportError;
use crate::types::{build_active_uri, StreamSessionInfo, StreamingProtocol, TransportConfig};

/// Header carrying the ephemeral session token issued by `/api/connect`.
pub const SESSION_TOKEN_HEADER: &str = "x-koestream-token";
/// Maximum allowed header block size (64 KB).
pub const MAX_HTTP_HEADERS_BYTES: usize = 64 * 1024;
/// Maximum allowed HTTP request/response body size (16 MB).
pub const MAX_HTTP_BODY_BYTES: usize = 16 * 1024 * 1024;
/// Default session TTL (2 hours).
pub const DEFAULT_SESSION_TTL: Duration = Duration::from_secs(7200);
/// Default challenge nonce TTL (30 seconds).
pub const CHALLENGE_TTL: Duration = Duration::from_secs(30);
/// Default I/O timeout for control server/client TLS & HTTP operations.
pub const CONTROL_IO_TIMEOUT: Duration = Duration::from_secs(15);
/// Rate-limit sliding window for failed `/api/pair` attempts per source IP.
const PAIR_RATE_LIMIT_WINDOW: Duration = Duration::from_secs(60);
/// Maximum failed `/api/pair` attempts allowed per source IP within [`PAIR_RATE_LIMIT_WINDOW`].
const PAIR_MAX_FAILURES_PER_WINDOW: usize = 5;
/// Maximum concurrent pending challenge nonces.
const MAX_PENDING_CHALLENGES: usize = 512;

/// Parsed HTTP/1.1 request head (without body).
#[derive(Debug, Clone)]
pub struct HttpHead {
    pub method: String,
    pub path: String,
    pub headers: HashMap<String, String>,
}

impl HttpHead {
    pub fn header(&self, name: &str) -> Option<&str> {
        self.headers
            .get(&name.to_ascii_lowercase())
            .map(|s| s.as_str())
    }
}

/// Parsed HTTP/1.1 request.
#[derive(Debug, Clone)]
pub struct HttpRequest {
    pub method: String,
    pub path: String,
    pub headers: HashMap<String, String>,
    pub body: Vec<u8>,
}

impl HttpRequest {
    pub fn header(&self, name: &str) -> Option<&str> {
        self.headers
            .get(&name.to_ascii_lowercase())
            .map(|s| s.as_str())
    }
}

/// Serialized HTTP/1.1 response.
#[derive(Debug, Clone)]
pub struct HttpResponse {
    pub status: u16,
    pub reason: String,
    pub headers: Vec<(String, String)>,
    pub body: Vec<u8>,
}

impl HttpResponse {
    pub fn new(status: u16, reason: impl Into<String>, body: Vec<u8>) -> Self {
        Self {
            status,
            reason: reason.into(),
            headers: Vec::new(),
            body,
        }
    }

    pub fn with_header(mut self, name: impl Into<String>, value: impl Into<String>) -> Self {
        self.headers.push((name.into(), value.into()));
        self
    }

    pub fn json<T: Serialize>(status: u16, reason: &str, value: &T) -> Self {
        let body = serde_json::to_vec(value).unwrap_or_else(|_| b"{}".to_vec());
        Self::new(status, reason, body).with_header("Content-Type", "application/json")
    }

    pub fn text(status: u16, reason: &str, text: &str) -> Self {
        Self::new(status, reason, text.as_bytes().to_vec())
            .with_header("Content-Type", "text/plain; charset=utf-8")
    }

    pub fn error(status: u16, reason: &str, message: &str) -> Self {
        let payload = serde_json::json!({ "error": message });
        Self::json(status, reason, &payload)
    }

    pub fn header(&self, name: &str) -> Option<&str> {
        let lower = name.to_ascii_lowercase();
        self.headers
            .iter()
            .find(|(k, _)| k.to_ascii_lowercase() == lower)
            .map(|(_, v)| v.as_str())
    }
}

/// Reads only the HTTP/1.1 request head (up to `\r\n\r\n`) and returns any already-read body bytes.
pub async fn read_http_head<S: AsyncRead + Unpin>(
    stream: &mut S,
) -> Result<Option<(HttpHead, Vec<u8>)>, TransportError> {
    let mut buf = Vec::with_capacity(4096);
    let mut tmp = [0u8; 4096];
    let header_end = loop {
        if let Some(pos) = find_header_end(&buf) {
            break pos;
        }
        if buf.len() >= MAX_HTTP_HEADERS_BYTES {
            return Err(TransportError::Protocol("HTTP headers too large".into()));
        }
        let n = stream.read(&mut tmp).await?;
        if n == 0 {
            if buf.is_empty() {
                return Ok(None);
            }
            return Err(TransportError::Protocol(
                "unexpected EOF while reading HTTP headers".into(),
            ));
        }
        buf.extend_from_slice(&tmp[..n]);
    };

    let header_text = std::str::from_utf8(&buf[..header_end])
        .map_err(|_| TransportError::Protocol("invalid UTF-8 in HTTP headers".into()))?;
    let mut lines = header_text.split("\r\n");
    let request_line = lines
        .next()
        .ok_or_else(|| TransportError::Protocol("empty HTTP request line".into()))?;
    let mut parts = request_line.split_whitespace();
    let method = parts
        .next()
        .ok_or_else(|| TransportError::Protocol("missing HTTP method".into()))?
        .to_string();
    let path = parts
        .next()
        .ok_or_else(|| TransportError::Protocol("missing HTTP path".into()))?
        .to_string();

    let mut headers = HashMap::new();
    for line in lines {
        if let Some((k, v)) = line.split_once(':') {
            headers.insert(k.trim().to_ascii_lowercase(), v.trim().to_string());
        }
    }

    let body_start = header_end + 4;
    let leftover = buf[body_start..].to_vec();

    Ok(Some((
        HttpHead {
            method,
            path,
            headers,
        },
        leftover,
    )))
}

async fn read_http_body<S: AsyncRead + Unpin>(
    stream: &mut S,
    head: HttpHead,
    mut body: Vec<u8>,
) -> Result<HttpRequest, TransportError> {
    let content_length = head
        .headers
        .get("content-length")
        .and_then(|v| v.parse::<usize>().ok())
        .unwrap_or(0);
    if content_length > MAX_HTTP_BODY_BYTES {
        return Err(TransportError::Protocol("HTTP body too large".into()));
    }

    if body.len() < content_length {
        let mut tmp = vec![0u8; 64 * 1024];
        body.reserve(content_length - body.len());
        while body.len() < content_length {
            let max_read = (content_length - body.len()).min(tmp.len());
            let n = stream.read(&mut tmp[..max_read]).await?;
            if n == 0 {
                return Err(TransportError::Protocol(
                    "unexpected EOF while reading HTTP body".into(),
                ));
            }
            body.extend_from_slice(&tmp[..n]);
        }
    }
    body.truncate(content_length);

    Ok(HttpRequest {
        method: head.method,
        path: head.path,
        headers: head.headers,
        body,
    })
}

/// Reads one HTTP/1.1 request from an async stream.
pub async fn read_http_request<S: AsyncRead + Unpin>(
    stream: &mut S,
) -> Result<Option<HttpRequest>, TransportError> {
    let Some((head, leftover)) = read_http_head(stream).await? else {
        return Ok(None);
    };
    read_http_body(stream, head, leftover).await.map(Some)
}

/// Writes an HTTP/1.1 response with `Content-Length` and `Connection: close`.
pub async fn write_http_response<S: AsyncWrite + Unpin>(
    stream: &mut S,
    resp: &HttpResponse,
) -> Result<(), TransportError> {
    let mut out = format!("HTTP/1.1 {} {}\r\n", resp.status, resp.reason);
    let mut has_content_length = false;
    let mut has_connection = false;
    for (k, v) in &resp.headers {
        if k.eq_ignore_ascii_case("content-length") {
            has_content_length = true;
        }
        if k.eq_ignore_ascii_case("connection") {
            has_connection = true;
        }
        out.push_str(&format!("{k}: {v}\r\n"));
    }
    if !has_content_length {
        out.push_str(&format!("Content-Length: {}\r\n", resp.body.len()));
    }
    if !has_connection {
        out.push_str("Connection: close\r\n");
    }
    out.push_str("\r\n");

    if resp.body.is_empty() {
        stream.write_all(out.as_bytes()).await?;
    } else if resp.body.len() <= 64 * 1024 {
        let mut combined = Vec::with_capacity(out.len() + resp.body.len());
        combined.extend_from_slice(out.as_bytes());
        combined.extend_from_slice(&resp.body);
        stream.write_all(&combined).await?;
    } else {
        stream.write_all(out.as_bytes()).await?;
        stream.write_all(&resp.body).await?;
    }
    stream.flush().await?;
    Ok(())
}

/// Writes an HTTP/1.1 request and reads its full response.
pub async fn send_http_over_stream<S: AsyncRead + AsyncWrite + Unpin>(
    stream: &mut S,
    method: &str,
    path: &str,
    host: &str,
    headers: &[(&str, &str)],
    body: &[u8],
) -> Result<HttpResponse, TransportError> {
    let mut head = format!("{method} {path} HTTP/1.1\r\nHost: {host}\r\n");
    let mut has_ct = false;
    for (k, v) in headers {
        if k.eq_ignore_ascii_case("content-type") {
            has_ct = true;
        }
        head.push_str(&format!("{k}: {v}\r\n"));
    }
    if !body.is_empty() && !has_ct {
        head.push_str("Content-Type: application/octet-stream\r\n");
    }
    head.push_str(&format!(
        "Content-Length: {}\r\nConnection: close\r\n\r\n",
        body.len()
    ));

    if body.is_empty() {
        stream.write_all(head.as_bytes()).await?;
    } else if body.len() <= 64 * 1024 {
        let mut combined = Vec::with_capacity(head.len() + body.len());
        combined.extend_from_slice(head.as_bytes());
        combined.extend_from_slice(body);
        stream.write_all(&combined).await?;
    } else {
        stream.write_all(head.as_bytes()).await?;
        stream.write_all(body).await?;
    }
    stream.flush().await?;

    read_http_response(stream).await
}

/// Reads a single HTTP/1.1 response from an async stream.
pub async fn read_http_response<S: AsyncRead + Unpin>(
    stream: &mut S,
) -> Result<HttpResponse, TransportError> {
    let mut buf = Vec::with_capacity(4096);
    let mut tmp = [0u8; 4096];
    let header_end = loop {
        if let Some(pos) = find_header_end(&buf) {
            break pos;
        }
        if buf.len() >= MAX_HTTP_HEADERS_BYTES {
            return Err(TransportError::Protocol(
                "HTTP response headers too large".into(),
            ));
        }
        let n = stream.read(&mut tmp).await?;
        if n == 0 {
            return Err(TransportError::Protocol(
                "unexpected EOF while reading HTTP response".into(),
            ));
        }
        buf.extend_from_slice(&tmp[..n]);
    };

    let header_text = std::str::from_utf8(&buf[..header_end])
        .map_err(|_| TransportError::Protocol("invalid UTF-8 in HTTP response headers".into()))?;
    let mut lines = header_text.split("\r\n");
    let status_line = lines
        .next()
        .ok_or_else(|| TransportError::Protocol("empty HTTP status line".into()))?;
    let mut parts = status_line.splitn(3, ' ');
    let _version = parts.next();
    let status = parts
        .next()
        .and_then(|s| s.parse::<u16>().ok())
        .ok_or_else(|| TransportError::Protocol("invalid HTTP status code".into()))?;
    let reason = parts.next().unwrap_or("").to_string();

    let mut headers = Vec::new();
    let mut content_length: Option<usize> = None;
    for line in lines {
        if let Some((k, v)) = line.split_once(':') {
            let key = k.trim().to_string();
            let val = v.trim().to_string();
            if key.eq_ignore_ascii_case("content-length") {
                content_length = val.parse::<usize>().ok();
            }
            headers.push((key, val));
        }
    }

    let body_start = header_end + 4;
    let mut body = buf[body_start..].to_vec();
    if let Some(expected) = content_length {
        if expected > MAX_HTTP_BODY_BYTES {
            return Err(TransportError::Protocol(
                "HTTP response body too large".into(),
            ));
        }
        if body.len() < expected {
            let mut rbuf = vec![0u8; 64 * 1024];
            body.reserve(expected - body.len());
            while body.len() < expected {
                let max_read = (expected - body.len()).min(rbuf.len());
                let n = stream.read(&mut rbuf[..max_read]).await?;
                if n == 0 {
                    break;
                }
                body.extend_from_slice(&rbuf[..n]);
            }
        }
        body.truncate(expected);
    } else {
        stream.read_to_end(&mut body).await?;
    }

    Ok(HttpResponse {
        status,
        reason,
        headers,
        body,
    })
}

fn find_header_end(buf: &[u8]) -> Option<usize> {
    buf.windows(4).position(|w| w == b"\r\n\r\n")
}

/// Active authenticated session stored in [`SessionRegistry`].
#[derive(Debug, Clone)]
pub struct ActiveSession {
    pub token: String,
    pub peer_id: String,
    pub mode: SecurityMode,
    pub pqc_authenticated: bool,
    pub keys: SessionKeys,
    pub expires_at: Instant,
}

impl ActiveSession {
    pub fn is_expired(&self) -> bool {
        Instant::now() >= self.expires_at
    }
}

/// Thread-safe registry of active authenticated sessions shared across
/// `ControlServer`, `RtspTransport`, `WebRtcTransport`, `SrtTransport`, and `FileTransferReceiver`.
#[derive(Debug, Default)]
pub struct SessionRegistry {
    by_token: RwLock<HashMap<String, ActiveSession>>,
    by_srt_stream_id: RwLock<HashMap<String, String>>,
}

impl SessionRegistry {
    pub fn new() -> Self {
        Self::default()
    }

    pub async fn insert(&self, session: ActiveSession) {
        let srt_id = session.keys.srt_stream_id.clone();
        let token = session.token.clone();
        self.by_token.write().await.insert(token.clone(), session);
        self.by_srt_stream_id.write().await.insert(srt_id, token);
    }

    pub async fn get_by_token(&self, token: &str) -> Option<ActiveSession> {
        let guard = self.by_token.read().await;
        let session = guard.get(token.trim())?;
        if session.is_expired() {
            None
        } else {
            Some(session.clone())
        }
    }

    pub async fn get_by_srt_stream_id(&self, stream_id: &str) -> Option<ActiveSession> {
        let token = self.by_srt_stream_id.read().await.get(stream_id)?.clone();
        self.get_by_token(&token).await
    }

    pub async fn remove(&self, token: &str) {
        if let Some(removed) = self.by_token.write().await.remove(token.trim()) {
            self.by_srt_stream_id
                .write()
                .await
                .remove(&removed.keys.srt_stream_id);
        }
    }

    pub async fn purge_expired(&self) {
        let mut by_token = self.by_token.write().await;
        let mut expired_srt = Vec::new();
        by_token.retain(|_, s| {
            if s.is_expired() {
                expired_srt.push(s.keys.srt_stream_id.clone());
                false
            } else {
                true
            }
        });
        drop(by_token);
        if !expired_srt.is_empty() {
            let mut by_srt = self.by_srt_stream_id.write().await;
            for id in expired_srt {
                by_srt.remove(&id);
            }
        }
    }
}

/// Async handler invoked by `ControlServer` on `POST /api/webrtc/offer`.
pub type WebRtcOfferHandler = Arc<
    dyn Fn(
            String,
            SessionKeys,
        )
            -> Pin<Box<dyn Future<Output = Result<(String, String), TransportError>> + Send>>
        + Send
        + Sync,
>;

/// Accepted server-side TLS 1.3 PQC stream handed to streaming handlers.
pub type ServerTlsStream = tokio_rustls::server::TlsStream<TcpStream>;

/// Async handler invoked by `ControlServer` on `POST /api/file/stream`.
pub type FileStreamHandler = Arc<
    dyn Fn(
            HttpHead,
            Vec<u8>,
            ServerTlsStream,
            ActiveSession,
        ) -> Pin<Box<dyn Future<Output = Result<(), TransportError>> + Send>>
        + Send
        + Sync,
>;

/// Async handler invoked by `ControlServer` on `/api/file/*` and `/api/clipboard`.
pub type FileControlHandler = Arc<
    dyn Fn(HttpRequest, ActiveSession) -> Pin<Box<dyn Future<Output = HttpResponse> + Send>>
        + Send
        + Sync,
>;

/// Request payload for `POST /api/benchmark/configure` (PQC-authenticated only).
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct BenchmarkConfigRequest {
    pub protocol: String,       // "webrtc" | "rtsp" | "srt"
    pub security_mode: String,  // "pqc" | "open"
    pub rtsp_transport: String, // "tcp" | "udp"
    pub width: u32,
    pub height: u32,
    pub fps: u32,
    pub restore: bool,
}

/// Async handler invoked by `ControlServer` on `POST /api/benchmark/configure`.
pub type BenchmarkConfigHandler = Arc<
    dyn Fn(BenchmarkConfigRequest) -> Pin<Box<dyn Future<Output = Result<(), String>> + Send>>
        + Send
        + Sync,
>;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct NodeInfoResponse {
    pub peer_id: String,
    pub display_name: String,
    pub protocol: StreamingProtocol,
    pub security_mode: SecurityMode,
    pub control_port: u16,
    pub rtsp_port: u16,
    pub srt_port: u16,
    pub whep_port: u16,
    pub x25519_pub_hex: String,
    pub mlkem768_ek_hex: String,
    pub mlkem768_commit_hex: String,
    pub cert_sha256_hex: String,
    pub active_uri: String,
    pub cipher_suite: String,
    #[serde(default)]
    pub app_version: String,
    #[serde(default)]
    pub capabilities: Vec<String>,
}

/// Parses a `vX.Y.Z` / `X.Y.Z+build` SemVer string into `(major, minor, patch)`.
pub fn parse_semver_triple(raw: &str) -> Option<(u16, u16, u16)> {
    let trimmed = raw.trim();
    let trimmed = trimmed
        .strip_prefix('v')
        .or_else(|| trimmed.strip_prefix('V'))
        .unwrap_or(trimmed);
    let core = trimmed.split(['-', '+']).next()?.trim();
    let mut parts = core.split('.');
    let major = parts.next()?.parse::<u16>().ok()?;
    let minor = parts.next()?.parse::<u16>().ok()?;
    let patch = parts.next()?.parse::<u16>().ok()?;
    Some((major, minor, patch))
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PairRequest {
    pub peer_id: String,
    pub computer_name: String,
    pub otp_token: String,
    pub x25519_pub_hex: String,
    pub mlkem768_commit_hex: String,
    pub signaling_port: u16,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PairResponse {
    pub peer_id: String,
    pub display_name: String,
    pub x25519_pub_hex: String,
    pub mlkem768_commit_hex: String,
    pub sas: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ChallengeResponse {
    pub challenge_id: String,
    pub challenge_hex: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct HybridHandshakeInitDto {
    pub initiator_ephemeral_x25519_pub_hex: String,
    pub mlkem768_ciphertext_hex: String,
    pub transcript_nonce_hex: String,
}

impl HybridHandshakeInitDto {
    pub fn from_init(init: &HybridHandshakeInit) -> Self {
        Self {
            initiator_ephemeral_x25519_pub_hex: hex::encode(init.initiator_ephemeral_x25519_pub),
            mlkem768_ciphertext_hex: hex::encode(&init.mlkem768_ciphertext),
            transcript_nonce_hex: hex::encode(init.transcript_nonce),
        }
    }

    pub fn to_init(&self) -> Result<HybridHandshakeInit, TransportError> {
        let ephem_vec = hex::decode(self.initiator_ephemeral_x25519_pub_hex.trim())
            .map_err(|e| TransportError::Protocol(format!("invalid ephemeral X25519 hex: {e}")))?;
        let initiator_ephemeral_x25519_pub: [u8; 32] = ephem_vec
            .try_into()
            .map_err(|_| TransportError::Protocol("ephemeral X25519 must be 32 bytes".into()))?;
        let mlkem768_ciphertext = hex::decode(self.mlkem768_ciphertext_hex.trim())
            .map_err(|e| TransportError::Protocol(format!("invalid ML-KEM ciphertext hex: {e}")))?;
        let nonce_vec = hex::decode(self.transcript_nonce_hex.trim())
            .map_err(|e| TransportError::Protocol(format!("invalid transcript nonce hex: {e}")))?;
        let transcript_nonce: [u8; 32] = nonce_vec
            .try_into()
            .map_err(|_| TransportError::Protocol("transcript nonce must be 32 bytes".into()))?;
        Ok(HybridHandshakeInit {
            initiator_ephemeral_x25519_pub,
            mlkem768_ciphertext,
            transcript_nonce,
        })
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ConnectRequest {
    pub peer_id: String,
    #[serde(default)]
    pub challenge_id: String,
    #[serde(default)]
    pub hmac_signature_hex: String,
    #[serde(default)]
    pub hybrid_init: Option<HybridHandshakeInitDto>,
    #[serde(default)]
    pub is_usb_loopback: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ConnectResponse {
    pub session_token: String,
    pub protocol: StreamingProtocol,
    pub security_mode: SecurityMode,
    pub media_uri: String,
    pub control_port: u16,
    pub rtsp_port: u16,
    pub srt_port: u16,
    pub whep_port: u16,
    pub cipher_suite: String,
}

struct PendingChallenge {
    nonce: [u8; 32],
    expires_at: Instant,
}

struct SharedControlState {
    display_name: String,
    config: RwLock<TransportConfig>,
    crypto: Arc<Mutex<CryptoService>>,
    sessions: Arc<SessionRegistry>,
    challenges: Mutex<(VecDeque<String>, HashMap<String, PendingChallenge>)>,
    pair_failures: Mutex<HashMap<std::net::IpAddr, VecDeque<Instant>>>,
    cert: Arc<PeerCertificate>,
    webrtc_offer_handler: RwLock<Option<WebRtcOfferHandler>>,
    file_handler: RwLock<Option<FileControlHandler>>,
    file_stream_handler: RwLock<Option<FileStreamHandler>>,
    benchmark_handler: RwLock<Option<BenchmarkConfigHandler>>,
    bound_control_port: RwLock<u16>,
    keyframe_signal: AtomicU64,
}

/// Always-on TLS 1.3 PQC (`X25519MLKEM768`) control, pairing, key-binding,
/// and E2EE file-transfer server.
pub struct PqcControlServer {
    state: Arc<SharedControlState>,
    shutdown_tx: Option<oneshot::Sender<()>>,
    task: Option<JoinHandle<()>>,
}

impl PqcControlServer {
    pub fn new(
        display_name: impl Into<String>,
        config: TransportConfig,
        crypto: Arc<Mutex<CryptoService>>,
        sessions: Arc<SessionRegistry>,
        cert: Arc<PeerCertificate>,
    ) -> Self {
        let bound_port = config.control_port;
        let state = Arc::new(SharedControlState {
            display_name: display_name.into(),
            config: RwLock::new(config),
            crypto,
            sessions,
            challenges: Mutex::new((VecDeque::new(), HashMap::new())),
            pair_failures: Mutex::new(HashMap::new()),
            cert,
            webrtc_offer_handler: RwLock::new(None),
            file_handler: RwLock::new(None),
            file_stream_handler: RwLock::new(None),
            benchmark_handler: RwLock::new(None),
            bound_control_port: RwLock::new(bound_port),
            keyframe_signal: AtomicU64::new(0),
        });
        Self {
            state,
            shutdown_tx: None,
            task: None,
        }
    }

    /// Generates a self-signed certificate and constructs a [`PqcControlServer`].
    pub fn with_generated_cert(
        display_name: impl Into<String>,
        peer_id: &str,
        config: TransportConfig,
        crypto: Arc<Mutex<CryptoService>>,
        sessions: Arc<SessionRegistry>,
    ) -> Result<Self, TransportError> {
        let mut sans = vec![config.advertised_ip.clone()];
        if config.bind_ip != "0.0.0.0" && config.bind_ip != "::" {
            sans.push(config.bind_ip.clone());
        }
        let cert = Arc::new(generate_self_signed_peer_cert(peer_id, &sans)?);
        Ok(Self::new(display_name, config, crypto, sessions, cert))
    }

    pub fn certificate(&self) -> Arc<PeerCertificate> {
        self.state.cert.clone()
    }

    pub fn sessions(&self) -> Arc<SessionRegistry> {
        self.state.sessions.clone()
    }

    pub async fn set_webrtc_offer_handler(&self, handler: WebRtcOfferHandler) {
        *self.state.webrtc_offer_handler.write().await = Some(handler);
    }

    pub async fn set_file_handler(&self, handler: FileControlHandler) {
        *self.state.file_handler.write().await = Some(handler);
    }

    pub async fn set_file_stream_handler(&self, handler: FileStreamHandler) {
        *self.state.file_stream_handler.write().await = Some(handler);
    }

    pub async fn set_benchmark_handler(&self, handler: BenchmarkConfigHandler) {
        *self.state.benchmark_handler.write().await = Some(handler);
    }

    pub async fn update_config(&self, config: TransportConfig) {
        *self.state.config.write().await = config;
    }

    pub async fn local_port(&self) -> u16 {
        *self.state.bound_control_port.read().await
    }

    /// Monotonic counter incremented whenever a client completes `/api/connect`
    /// or `/api/webrtc/offer`, signaling the Android encoder to emit an IDR frame.
    pub fn keyframe_signal_count(&self) -> u64 {
        self.state.keyframe_signal.load(Ordering::Relaxed)
    }

    /// Starts the TLS 1.3 PQC TCP listener and returns the bound socket address.
    pub async fn start(&mut self) -> Result<SocketAddr, TransportError> {
        let (bind_ip, port) = {
            let cfg = self.state.config.read().await;
            (cfg.bind_ip.clone(), cfg.control_port)
        };
        let addr: SocketAddr = format!("{bind_ip}:{port}")
            .parse()
            .map_err(|e| TransportError::InvalidConfig(format!("invalid control addr: {e}")))?;
        let listener = TcpListener::bind(addr).await?;
        let local_addr = listener.local_addr()?;
        *self.state.bound_control_port.write().await = local_addr.port();
        {
            let mut cfg = self.state.config.write().await;
            cfg.control_port = local_addr.port();
        }

        let server_cfg = build_pqc_server_config(
            self.state.cert.cert_der.clone(),
            self.state.cert.key_der.to_vec(),
        )?;
        let acceptor = TlsAcceptor::from(server_cfg);

        let (shutdown_tx, mut shutdown_rx) = oneshot::channel();
        let state = self.state.clone();
        let task = tokio::spawn(async move {
            loop {
                tokio::select! {
                    _ = &mut shutdown_rx => {
                        debug!("PQC control server shutting down");
                        break;
                    }
                    accepted = listener.accept() => {
                        match accepted {
                            Ok((tcp, peer_addr)) => {
                                let acceptor = acceptor.clone();
                                let state = state.clone();
                                tokio::spawn(async move {
                                    if let Err(err) = handle_control_conn(acceptor, tcp, peer_addr, state).await {
                                        debug!("control conn {peer_addr} ended: {err}");
                                    }
                                });
                            }
                            Err(e) => {
                                warn!("control accept error: {e}");
                            }
                        }
                    }
                }
            }
        });

        self.shutdown_tx = Some(shutdown_tx);
        self.task = Some(task);
        Ok(local_addr)
    }

    pub async fn shutdown(&mut self) {
        if let Some(tx) = self.shutdown_tx.take() {
            let _ = tx.send(());
        }
        if let Some(task) = self.task.take() {
            let _ = task.await;
        }
    }
}

async fn handle_control_conn(
    acceptor: TlsAcceptor,
    tcp: TcpStream,
    peer_addr: SocketAddr,
    state: Arc<SharedControlState>,
) -> Result<(), TransportError> {
    let _ = tcp.set_nodelay(true);
    let mut tls = tokio::time::timeout(CONTROL_IO_TIMEOUT, acceptor.accept(tcp))
        .await
        .map_err(|_| TransportError::Timeout("TLS 1.3 PQC accept timed out".into()))?
        .map_err(|e| TransportError::Tls(format!("TLS 1.3 PQC accept failed: {e}")))?;

    let Some((head, leftover)) = tokio::time::timeout(CONTROL_IO_TIMEOUT, read_http_head(&mut tls))
        .await
        .map_err(|_| TransportError::Timeout("control HTTP read timed out".into()))??
    else {
        return Ok(());
    };

    let path = head.path.split('?').next().unwrap_or(head.path.as_str());
    if head.method == "POST" && path == "/api/file/stream" {
        let session = match head.header(SESSION_TOKEN_HEADER) {
            Some(token) => state.sessions.get_by_token(token).await,
            None => None,
        };
        let Some(session) = session.filter(|s| s.pqc_authenticated) else {
            let resp = HttpResponse::error(
                403,
                "Forbidden",
                "file stream requires a paired Zero-Trust PQC session",
            );
            let _ = tokio::time::timeout(CONTROL_IO_TIMEOUT, write_http_response(&mut tls, &resp))
                .await;
            let _ = tokio::time::timeout(Duration::from_secs(2), tls.shutdown()).await;
            return Ok(());
        };
        let handler = state.file_stream_handler.read().await.clone();
        let Some(handler) = handler else {
            let resp = HttpResponse::error(
                503,
                "Service Unavailable",
                "file stream receiver is not configured",
            );
            let _ = tokio::time::timeout(CONTROL_IO_TIMEOUT, write_http_response(&mut tls, &resp))
                .await;
            let _ = tokio::time::timeout(Duration::from_secs(2), tls.shutdown()).await;
            return Ok(());
        };
        return handler(head, leftover, tls, session).await;
    }

    let req = tokio::time::timeout(CONTROL_IO_TIMEOUT, read_http_body(&mut tls, head, leftover))
        .await
        .map_err(|_| TransportError::Timeout("control HTTP body read timed out".into()))??;

    let resp = dispatch_control_request(req, peer_addr, &state).await;
    tokio::time::timeout(CONTROL_IO_TIMEOUT, write_http_response(&mut tls, &resp))
        .await
        .map_err(|_| TransportError::Timeout("control HTTP write timed out".into()))??;
    let _ = tokio::time::timeout(Duration::from_secs(2), tls.shutdown()).await;
    Ok(())
}

async fn dispatch_control_request(
    req: HttpRequest,
    peer_addr: SocketAddr,
    state: &SharedControlState,
) -> HttpResponse {
    let path = req.path.split('?').next().unwrap_or(req.path.as_str());

    match (req.method.as_str(), path) {
        ("GET", "/api/ping") => HttpResponse::new(200, "OK", Vec::new()),
        ("GET", "/api/info") => {
            let cfg = state.config.read().await.clone();
            let crypto = state.crypto.lock().await;
            let pubs = crypto.public_keys();
            let info = NodeInfoResponse {
                peer_id: crypto.peer_id().to_string(),
                display_name: state.display_name.clone(),
                protocol: cfg.effective_protocol(),
                security_mode: cfg.effective_media_security_mode(),
                control_port: *state.bound_control_port.read().await,
                rtsp_port: cfg.rtsp.port,
                srt_port: cfg.srt.port,
                whep_port: cfg.webrtc.whep_http_port,
                x25519_pub_hex: hex::encode(pubs.x25519_pub),
                mlkem768_ek_hex: hex::encode(&pubs.mlkem768_ek),
                mlkem768_commit_hex: hex::encode(pubs.mlkem768_pub_hash),
                cert_sha256_hex: hex::encode(state.cert.cert_sha256),
                active_uri: build_active_uri(&cfg),
                cipher_suite: cipher_suite_label(&cfg).to_string(),
                app_version: env!("CARGO_PKG_VERSION").to_string(),
                capabilities: vec![
                    "stream_v1".to_string(),
                    "universal_qr".to_string(),
                    "version_check_v1".to_string(),
                ],
            };
            HttpResponse::json(200, "OK", &info)
        }
        ("POST", "/api/pair") => {
            let source_ip = peer_addr.ip();
            {
                let mut guard = state.pair_failures.lock().await;
                let now = Instant::now();
                if let Some(attempts) = guard.get_mut(&source_ip) {
                    while attempts
                        .front()
                        .is_some_and(|t| now.duration_since(*t) > PAIR_RATE_LIMIT_WINDOW)
                    {
                        attempts.pop_front();
                    }
                    if attempts.len() >= PAIR_MAX_FAILURES_PER_WINDOW {
                        return HttpResponse::error(
                            429,
                            "Too Many Requests",
                            "too many failed pairing attempts; retry later",
                        );
                    }
                }
            }
            let parsed: PairRequest = match serde_json::from_slice(&req.body) {
                Ok(p) => p,
                Err(e) => return HttpResponse::error(400, "Bad Request", &e.to_string()),
            };
            let mut crypto = state.crypto.lock().await;
            if !crypto.consume_qr_code(&parsed.otp_token) {
                drop(crypto);
                let mut guard = state.pair_failures.lock().await;
                let attempts = guard.entry(source_ip).or_default();
                attempts.push_back(Instant::now());
                return HttpResponse::error(403, "Forbidden", "invalid or unauthorized OTP token");
            }
            let info = PeerPairingInfo {
                peer_id: parsed.peer_id.clone(),
                computer_name: parsed.computer_name,
                remote_x25519_pub_hex: parsed.x25519_pub_hex,
                remote_mlkem_commit_hex: parsed.mlkem768_commit_hex,
                pairing_code: parsed.otp_token,
                host_ip: peer_addr.ip().to_string(),
                signaling_port: parsed.signaling_port,
            };
            if let Err(e) = crypto.pair_and_trust_peer(info) {
                return HttpResponse::error(400, "Bad Request", &e.to_string());
            }
            let sas = crypto
                .compute_sas_for_peer(&parsed.peer_id)
                .unwrap_or_else(|_| "000000".to_string());
            let pubs = crypto.public_keys();
            let resp = PairResponse {
                peer_id: crypto.peer_id().to_string(),
                display_name: state.display_name.clone(),
                x25519_pub_hex: hex::encode(pubs.x25519_pub),
                mlkem768_commit_hex: hex::encode(pubs.mlkem768_pub_hash),
                sas,
            };
            drop(crypto);
            state.pair_failures.lock().await.remove(&source_ip);
            HttpResponse::json(200, "OK", &resp)
        }
        ("POST", "/api/auth/challenge") => {
            let nonce = {
                let crypto = state.crypto.lock().await;
                crypto.generate_challenge()
            };
            let mut id_bytes = [0u8; 16];
            OsRng.fill_bytes(&mut id_bytes);
            let challenge_id = hex::encode(id_bytes);
            {
                let mut guard = state.challenges.lock().await;
                let (order, map) = &mut *guard;
                let now = Instant::now();
                map.retain(|_, c| c.expires_at > now);
                order.retain(|id| map.contains_key(id));
                while order.len() >= MAX_PENDING_CHALLENGES {
                    if let Some(evicted) = order.pop_front() {
                        map.remove(&evicted);
                    }
                }
                order.push_back(challenge_id.clone());
                map.insert(
                    challenge_id.clone(),
                    PendingChallenge {
                        nonce,
                        expires_at: now + CHALLENGE_TTL,
                    },
                );
            }
            let resp = ChallengeResponse {
                challenge_id,
                challenge_hex: hex::encode(nonce),
            };
            HttpResponse::json(200, "OK", &resp)
        }
        ("POST", "/api/connect") => {
            let parsed: ConnectRequest = match serde_json::from_slice(&req.body) {
                Ok(p) => p,
                Err(e) => return HttpResponse::error(400, "Bad Request", &e.to_string()),
            };
            let cfg = state.config.read().await.clone();

            // USB loopback 1-click plug-and-play policy (when explicitly enabled & PQC-over-USB not required).
            if peer_addr.ip().is_loopback()
                && cfg.is_usb_session
                && !cfg.require_pqc_over_usb
                && parsed.is_usb_loopback
            {
                let mut master = [0u8; 32];
                OsRng.fill_bytes(&mut master);
                let keys = match SessionKeys::derive_from_master(master) {
                    Ok(k) => k,
                    Err(e) => {
                        return HttpResponse::error(500, "Internal Server Error", &e.to_string())
                    }
                };
                let token = state.crypto.lock().await.issue_session_token(
                    &parsed.peer_id,
                    SecurityMode::Open,
                    DEFAULT_SESSION_TTL,
                );
                state
                    .sessions
                    .insert(ActiveSession {
                        token: token.clone(),
                        peer_id: parsed.peer_id,
                        mode: SecurityMode::Open,
                        pqc_authenticated: false,
                        keys,
                        expires_at: Instant::now() + DEFAULT_SESSION_TTL,
                    })
                    .await;
                let resp = ConnectResponse {
                    session_token: token,
                    protocol: cfg.effective_protocol(),
                    security_mode: SecurityMode::Open,
                    media_uri: build_active_uri(&cfg),
                    control_port: *state.bound_control_port.read().await,
                    rtsp_port: cfg.rtsp.port,
                    srt_port: cfg.srt.port,
                    whep_port: cfg.webrtc.whep_http_port,
                    cipher_suite: "USB-Loopback (TLS1.3-X25519MLKEM768 control)".to_string(),
                };
                state.keyframe_signal.fetch_add(1, Ordering::Relaxed);
                return HttpResponse::json(200, "OK", &resp);
            }

            // Open-mode LAN media shortcut (no pairing required for A/V only; file/clipboard stay PQC-only).
            if cfg.security_mode == SecurityMode::Open
                && parsed.hybrid_init.is_none()
                && parsed.challenge_id.trim().is_empty()
            {
                let mut master = [0u8; 32];
                OsRng.fill_bytes(&mut master);
                let keys = match SessionKeys::derive_from_master(master) {
                    Ok(k) => k,
                    Err(e) => {
                        return HttpResponse::error(500, "Internal Server Error", &e.to_string())
                    }
                };
                let token = state.crypto.lock().await.issue_session_token(
                    &parsed.peer_id,
                    SecurityMode::Open,
                    DEFAULT_SESSION_TTL,
                );
                state
                    .sessions
                    .insert(ActiveSession {
                        token: token.clone(),
                        peer_id: parsed.peer_id,
                        mode: SecurityMode::Open,
                        pqc_authenticated: false,
                        keys,
                        expires_at: Instant::now() + DEFAULT_SESSION_TTL,
                    })
                    .await;
                let resp = ConnectResponse {
                    session_token: token,
                    protocol: cfg.effective_protocol(),
                    security_mode: cfg.effective_media_security_mode(),
                    media_uri: build_active_uri(&cfg),
                    control_port: *state.bound_control_port.read().await,
                    rtsp_port: cfg.rtsp.port,
                    srt_port: cfg.srt.port,
                    whep_port: cfg.webrtc.whep_http_port,
                    cipher_suite: cipher_suite_label(&cfg).to_string(),
                };
                state.keyframe_signal.fetch_add(1, Ordering::Relaxed);
                return HttpResponse::json(200, "OK", &resp);
            }

            // Mandatory HMAC-SHA256 challenge-response + Hybrid X25519 + ML-KEM-768 handshake.
            let pending = {
                let mut guard = state.challenges.lock().await;
                let (_, map) = &mut *guard;
                map.remove(parsed.challenge_id.trim())
            };
            let Some(challenge) = pending else {
                return HttpResponse::error(
                    403,
                    "Forbidden",
                    "missing, expired, or replayed challenge_id",
                );
            };
            if Instant::now() >= challenge.expires_at {
                return HttpResponse::error(403, "Forbidden", "challenge expired");
            }

            let sig_bytes = match hex::decode(parsed.hmac_signature_hex.trim()) {
                Ok(b) if b.len() == 32 => {
                    let mut arr = [0u8; 32];
                    arr.copy_from_slice(&b);
                    arr
                }
                _ => {
                    return HttpResponse::error(403, "Forbidden", "invalid HMAC signature encoding")
                }
            };

            let Some(hybrid_dto) = parsed.hybrid_init else {
                return HttpResponse::error(
                    403,
                    "Forbidden",
                    "missing hybrid X25519 + ML-KEM-768 handshake init",
                );
            };
            let init = match hybrid_dto.to_init() {
                Ok(i) => i,
                Err(e) => return HttpResponse::error(403, "Forbidden", &e.to_string()),
            };

            let (token, session_keys) = {
                let mut crypto = state.crypto.lock().await;
                if let Err(e) = crypto.verify_peer_challenge(
                    &parsed.peer_id,
                    &challenge.nonce,
                    "connect",
                    &sig_bytes,
                    true,
                ) {
                    return HttpResponse::error(403, "Forbidden", &e.to_string());
                }
                let keys =
                    match crypto.accept_session(&parsed.peer_id, &init, b"koestream-connect-v1") {
                        Ok(k) => k,
                        Err(e) => return HttpResponse::error(403, "Forbidden", &e.to_string()),
                    };
                let token = crypto.issue_session_token(
                    &parsed.peer_id,
                    cfg.security_mode,
                    DEFAULT_SESSION_TTL,
                );
                (token, keys)
            };

            state
                .sessions
                .insert(ActiveSession {
                    token: token.clone(),
                    peer_id: parsed.peer_id,
                    mode: cfg.security_mode,
                    pqc_authenticated: true,
                    keys: session_keys,
                    expires_at: Instant::now() + DEFAULT_SESSION_TTL,
                })
                .await;

            let resp = ConnectResponse {
                session_token: token,
                protocol: cfg.effective_protocol(),
                security_mode: cfg.effective_media_security_mode(),
                media_uri: build_active_uri(&cfg),
                control_port: *state.bound_control_port.read().await,
                rtsp_port: cfg.rtsp.port,
                srt_port: cfg.srt.port,
                whep_port: cfg.webrtc.whep_http_port,
                cipher_suite: cipher_suite_label(&cfg).to_string(),
            };
            state.keyframe_signal.fetch_add(1, Ordering::Relaxed);
            HttpResponse::json(200, "OK", &resp)
        }
        ("POST", "/api/webrtc/offer") => {
            let Some(session) = authenticate_session_header(&req, &state.sessions).await else {
                return HttpResponse::error(403, "Forbidden", "valid X-KoeStream-Token required");
            };
            let handler = state.webrtc_offer_handler.read().await.clone();
            let Some(handler) = handler else {
                return HttpResponse::error(
                    503,
                    "Service Unavailable",
                    "WebRTC PQC server is not active",
                );
            };
            let offer_sdp = match String::from_utf8(req.body) {
                Ok(s) => s,
                Err(_) => return HttpResponse::error(400, "Bad Request", "invalid UTF-8 SDP"),
            };
            match handler(offer_sdp, session.keys).await {
                Ok((answer_sdp, resource_id)) => {
                    state.keyframe_signal.fetch_add(1, Ordering::Relaxed);
                    HttpResponse::new(201, "Created", answer_sdp.into_bytes())
                        .with_header("Content-Type", "application/sdp")
                        .with_header("Location", format!("/api/webrtc/resource/{resource_id}"))
                }
                Err(e) => HttpResponse::error(400, "Bad Request", &e.to_string()),
            }
        }
        ("POST", p) if p.starts_with("/api/file/") || p == "/api/clipboard" => {
            // Always-on Zero-Trust: file & clipboard transfer ALWAYS require an authenticated PQC session
            // regardless of whether media streaming is in Open or ZeroTrustPqc mode.
            let Some(session) = authenticate_session_header(&req, &state.sessions).await else {
                return HttpResponse::error(
                    403,
                    "Forbidden",
                    "file/clipboard transfer always requires an authenticated Zero-Trust session",
                );
            };
            if !session.pqc_authenticated {
                return HttpResponse::error(
                    403,
                    "Forbidden",
                    "file/clipboard transfer requires a paired Zero-Trust PQC session",
                );
            }
            let handler = state.file_handler.read().await.clone();
            let Some(handler) = handler else {
                return HttpResponse::error(
                    503,
                    "Service Unavailable",
                    "file transfer receiver is not configured",
                );
            };
            handler(req, session).await
        }
        ("POST", "/api/benchmark/configure") => {
            let Some(session) = authenticate_session_header(&req, &state.sessions).await else {
                return HttpResponse::error(
                    403,
                    "Forbidden",
                    "benchmark configuration requires an authenticated Zero-Trust session",
                );
            };
            if !session.pqc_authenticated {
                return HttpResponse::error(
                    403,
                    "Forbidden",
                    "benchmark configuration requires a paired Zero-Trust PQC session",
                );
            }
            let bench_req: BenchmarkConfigRequest = match serde_json::from_slice(&req.body) {
                Ok(r) => r,
                Err(e) => {
                    return HttpResponse::error(
                        400,
                        "Bad Request",
                        &format!("invalid benchmark request: {e}"),
                    );
                }
            };
            let handler = state.benchmark_handler.read().await.clone();
            let Some(handler) = handler else {
                return HttpResponse::error(
                    503,
                    "Service Unavailable",
                    "benchmark handler is not configured",
                );
            };
            match handler(bench_req).await {
                Ok(()) => HttpResponse::json(200, "OK", &serde_json::json!({ "ok": true })),
                Err(e) => HttpResponse::error(500, "Internal Server Error", &e),
            }
        }
        _ => HttpResponse::error(404, "Not Found", "unknown control endpoint"),
    }
}

async fn authenticate_session_header(
    req: &HttpRequest,
    sessions: &SessionRegistry,
) -> Option<ActiveSession> {
    let token = req.header(SESSION_TOKEN_HEADER)?;
    sessions.get_by_token(token).await
}

fn cipher_suite_label(cfg: &TransportConfig) -> &'static str {
    match (
        cfg.effective_protocol(),
        cfg.effective_media_security_mode(),
    ) {
        (StreamingProtocol::WebRtc, SecurityMode::Open) => "DTLS-SRTP (RFC 8827)",
        (StreamingProtocol::WebRtc, SecurityMode::ZeroTrustPqc) => {
            "TLS1.3-X25519MLKEM768 + DTLS-SRTP + SFrame ChaCha20-Poly1305"
        }
        (StreamingProtocol::Rtsp, SecurityMode::Open) => "Open (No Media Encryption)",
        (StreamingProtocol::Rtsp, SecurityMode::ZeroTrustPqc) => {
            "TLS1.3-X25519MLKEM768 + ChaCha20-Poly1305"
        }
        (StreamingProtocol::Srt, SecurityMode::Open) => {
            if cfg
                .srt
                .open_passphrase
                .as_deref()
                .is_some_and(|p| !p.is_empty())
            {
                "SRT AES-256"
            } else {
                "Open (No Media Encryption)"
            }
        }
        (StreamingProtocol::Srt, SecurityMode::ZeroTrustPqc) => {
            "SRT AES-256 + PQC ChaCha20-Poly1305"
        }
    }
}

/// TLS 1.3 PQC (`X25519MLKEM768`) control client for pairing, session setup,
/// WebRTC PQC signaling, and E2EE file/clipboard transfer.
#[derive(Debug, Clone)]
pub struct ControlClient {
    server_addr: SocketAddr,
    expected_cert_sha256: Option<[u8; 32]>,
    tls_config: Arc<OnceLock<Arc<rustls::ClientConfig>>>,
}

impl ControlClient {
    pub fn new(server_addr: SocketAddr, expected_cert_sha256: Option<[u8; 32]>) -> Self {
        Self {
            server_addr,
            expected_cert_sha256,
            tls_config: Arc::new(OnceLock::new()),
        }
    }

    pub fn server_addr(&self) -> SocketAddr {
        self.server_addr
    }

    fn client_config(&self) -> Result<Arc<rustls::ClientConfig>, TransportError> {
        if let Some(cfg) = self.tls_config.get() {
            return Ok(cfg.clone());
        }
        let cfg = build_pqc_client_config(self.expected_cert_sha256)?;
        let _ = self.tls_config.set(cfg.clone());
        Ok(cfg)
    }

    /// Opens a fresh `TCP_NODELAY` + TLS 1.3 PQC (`X25519MLKEM768`) stream using the cached `ClientConfig`.
    pub async fn open_tls_stream(
        &self,
    ) -> Result<tokio_rustls::client::TlsStream<TcpStream>, TransportError> {
        let client_cfg = self.client_config()?;
        let connector = TlsConnector::from(client_cfg);
        let tcp = tokio::time::timeout(CONTROL_IO_TIMEOUT, TcpStream::connect(self.server_addr))
            .await
            .map_err(|_| TransportError::Timeout("control TCP connect timed out".into()))??;
        let _ = tcp.set_nodelay(true);
        let server_name = ServerName::try_from("localhost")
            .map_err(|e| TransportError::Tls(format!("invalid server name: {e}")))?;
        let tls = tokio::time::timeout(CONTROL_IO_TIMEOUT, connector.connect(server_name, tcp))
            .await
            .map_err(|_| TransportError::Timeout("TLS 1.3 PQC connect timed out".into()))?
            .map_err(|e| TransportError::Tls(format!("TLS 1.3 PQC connect failed: {e}")))?;
        Ok(tls)
    }

    /// Sends an HTTP/1.1 request over a fresh TLS 1.3 PQC connection.
    pub async fn send_request(
        &self,
        method: &str,
        path: &str,
        headers: &[(&str, &str)],
        body: &[u8],
    ) -> Result<HttpResponse, TransportError> {
        let mut tls = self.open_tls_stream().await?;
        let host = self.server_addr.to_string();
        let resp = tokio::time::timeout(
            CONTROL_IO_TIMEOUT,
            send_http_over_stream(&mut tls, method, path, &host, headers, body),
        )
        .await
        .map_err(|_| TransportError::Timeout("control HTTP request timed out".into()))??;
        let _ = tokio::time::timeout(Duration::from_secs(2), tls.shutdown()).await;
        Ok(resp)
    }

    /// Lightweight RTT / liveness ping (`GET /api/ping`, empty 200 OK).
    pub async fn ping(&self) -> Result<(), TransportError> {
        let resp = self.send_request("GET", "/api/ping", &[], &[]).await?;
        if resp.status == 200 {
            Ok(())
        } else {
            Err(TransportError::Protocol(format!(
                "GET /api/ping failed with HTTP {}",
                resp.status
            )))
        }
    }

    /// Fetches `/api/info` from the remote control server.
    pub async fn fetch_info(&self) -> Result<NodeInfoResponse, TransportError> {
        let resp = self.send_request("GET", "/api/info", &[], &[]).await?;
        if resp.status != 200 {
            return Err(TransportError::Protocol(format!(
                "GET /api/info failed with HTTP {}",
                resp.status
            )));
        }
        serde_json::from_slice(&resp.body)
            .map_err(|e| TransportError::Protocol(format!("invalid NodeInfoResponse JSON: {e}")))
    }

    /// Pairs mutually using a 6-digit OTP token and trusts the remote peer locally.
    pub async fn pair_with_otp(
        &self,
        crypto: &mut CryptoService,
        computer_name: &str,
        otp_token: &str,
        signaling_port: u16,
    ) -> Result<PairResponse, TransportError> {
        let pubs = crypto.public_keys();
        let req = PairRequest {
            peer_id: crypto.peer_id().to_string(),
            computer_name: computer_name.to_string(),
            otp_token: otp_token.to_string(),
            x25519_pub_hex: hex::encode(pubs.x25519_pub),
            mlkem768_commit_hex: hex::encode(pubs.mlkem768_pub_hash),
            signaling_port,
        };
        let body = serde_json::to_vec(&req).map_err(|e| TransportError::Protocol(e.to_string()))?;
        let resp = self
            .send_request(
                "POST",
                "/api/pair",
                &[("Content-Type", "application/json")],
                &body,
            )
            .await?;
        if resp.status == 403 {
            return Err(TransportError::Forbidden("pairing OTP rejected".into()));
        }
        if resp.status != 200 {
            return Err(TransportError::Protocol(format!(
                "POST /api/pair failed with HTTP {}",
                resp.status
            )));
        }
        let pair_resp: PairResponse = serde_json::from_slice(&resp.body)
            .map_err(|e| TransportError::Protocol(format!("invalid PairResponse JSON: {e}")))?;

        crypto.pair_and_trust_peer(PeerPairingInfo {
            peer_id: pair_resp.peer_id.clone(),
            computer_name: pair_resp.display_name.clone(),
            remote_x25519_pub_hex: pair_resp.x25519_pub_hex.clone(),
            remote_mlkem_commit_hex: pair_resp.mlkem768_commit_hex.clone(),
            pairing_code: otp_token.to_string(),
            host_ip: self.server_addr.ip().to_string(),
            signaling_port: self.server_addr.port(),
        })?;
        Ok(pair_resp)
    }

    /// Performs the full Zero-Trust PQC connect flow:
    /// `GET /api/info` -> `POST /api/auth/challenge` -> HMAC sign -> Hybrid `X25519 + ML-KEM-768` -> `POST /api/connect`.
    pub async fn connect_pqc(
        &self,
        crypto: &CryptoService,
    ) -> Result<StreamSessionInfo, TransportError> {
        let info = self.fetch_info().await?;
        let cert_sha256 = hex::decode(info.cert_sha256_hex.trim())
            .ok()
            .and_then(|v| v.try_into().ok());

        // Fetch fresh challenge nonce.
        let ch_resp = self
            .send_request("POST", "/api/auth/challenge", &[], &[])
            .await?;
        if ch_resp.status != 200 {
            return Err(TransportError::Protocol(format!(
                "POST /api/auth/challenge failed with HTTP {}",
                ch_resp.status
            )));
        }
        let ch: ChallengeResponse = serde_json::from_slice(&ch_resp.body)
            .map_err(|e| TransportError::Protocol(e.to_string()))?;
        let ch_bytes: [u8; 32] = hex::decode(ch.challenge_hex.trim())
            .map_err(|e| TransportError::Protocol(e.to_string()))?
            .try_into()
            .map_err(|_| TransportError::Protocol("challenge nonce must be 32 bytes".into()))?;

        // Sign challenge with static peer key.
        let sig = crypto.sign_challenge_for_peer(&info.peer_id, &ch_bytes, "connect")?;

        // Encapsulate hybrid X25519 + ML-KEM-768 against stored commitment.
        let remote_ek = hex::decode(info.mlkem768_ek_hex.trim())
            .map_err(|e| TransportError::Protocol(format!("invalid ML-KEM EK hex: {e}")))?;
        let (init, session_keys) =
            crypto.initiate_session(&info.peer_id, &remote_ek, b"koestream-connect-v1")?;

        let connect_req = ConnectRequest {
            peer_id: crypto.peer_id().to_string(),
            challenge_id: ch.challenge_id,
            hmac_signature_hex: hex::encode(sig),
            hybrid_init: Some(HybridHandshakeInitDto::from_init(&init)),
            is_usb_loopback: false,
        };
        let body = serde_json::to_vec(&connect_req)
            .map_err(|e| TransportError::Protocol(e.to_string()))?;
        let resp = self
            .send_request(
                "POST",
                "/api/connect",
                &[("Content-Type", "application/json")],
                &body,
            )
            .await?;
        if resp.status == 403 {
            return Err(TransportError::Forbidden(
                "server rejected /api/connect (403 Forbidden)".into(),
            ));
        }
        if resp.status != 200 {
            return Err(TransportError::Protocol(format!(
                "POST /api/connect failed with HTTP {}",
                resp.status
            )));
        }
        let conn: ConnectResponse = serde_json::from_slice(&resp.body)
            .map_err(|e| TransportError::Protocol(e.to_string()))?;

        Ok(StreamSessionInfo {
            session_token: conn.session_token,
            session_keys: Some(session_keys),
            protocol: conn.protocol,
            security_mode: conn.security_mode,
            media_uri: conn.media_uri,
            control_port: conn.control_port,
            rtsp_port: conn.rtsp_port,
            srt_port: conn.srt_port,
            whep_port: conn.whep_port,
            cipher_suite: conn.cipher_suite,
            cert_sha256,
        })
    }

    /// 1-click USB loopback connect (allowed only when server runs with `is_usb_session && !require_pqc_over_usb`).
    pub async fn connect_usb_open(
        &self,
        peer_id: &str,
    ) -> Result<StreamSessionInfo, TransportError> {
        let connect_req = ConnectRequest {
            peer_id: peer_id.to_string(),
            challenge_id: String::new(),
            hmac_signature_hex: String::new(),
            hybrid_init: None,
            is_usb_loopback: true,
        };
        let body = serde_json::to_vec(&connect_req)
            .map_err(|e| TransportError::Protocol(e.to_string()))?;
        let resp = self
            .send_request(
                "POST",
                "/api/connect",
                &[("Content-Type", "application/json")],
                &body,
            )
            .await?;
        if resp.status == 403 {
            return Err(TransportError::Forbidden(
                "USB loopback connect rejected (Zero-Trust PQC required)".into(),
            ));
        }
        if resp.status != 200 {
            return Err(TransportError::Protocol(format!(
                "POST /api/connect (USB) failed with HTTP {}",
                resp.status
            )));
        }
        let conn: ConnectResponse = serde_json::from_slice(&resp.body)
            .map_err(|e| TransportError::Protocol(e.to_string()))?;
        Ok(StreamSessionInfo {
            session_token: conn.session_token,
            session_keys: None,
            protocol: conn.protocol,
            security_mode: conn.security_mode,
            media_uri: conn.media_uri,
            control_port: conn.control_port,
            rtsp_port: conn.rtsp_port,
            srt_port: conn.srt_port,
            whep_port: conn.whep_port,
            cipher_suite: conn.cipher_suite,
            cert_sha256: self.expected_cert_sha256,
        })
    }

    /// Open-mode LAN media connect without prior pairing (A/V only; file/clipboard stay PQC-only).
    pub async fn connect_open(&self, peer_id: &str) -> Result<StreamSessionInfo, TransportError> {
        let connect_req = ConnectRequest {
            peer_id: peer_id.to_string(),
            challenge_id: String::new(),
            hmac_signature_hex: String::new(),
            hybrid_init: None,
            is_usb_loopback: false,
        };
        let body = serde_json::to_vec(&connect_req)
            .map_err(|e| TransportError::Protocol(e.to_string()))?;
        let resp = self
            .send_request(
                "POST",
                "/api/connect",
                &[("Content-Type", "application/json")],
                &body,
            )
            .await?;
        if resp.status == 403 {
            return Err(TransportError::Forbidden(
                "Open connect rejected (Zero-Trust PQC pairing required)".into(),
            ));
        }
        if resp.status != 200 {
            return Err(TransportError::Protocol(format!(
                "POST /api/connect (Open) failed with HTTP {}",
                resp.status
            )));
        }
        let conn: ConnectResponse = serde_json::from_slice(&resp.body)
            .map_err(|e| TransportError::Protocol(e.to_string()))?;
        Ok(StreamSessionInfo {
            session_token: conn.session_token,
            session_keys: None,
            protocol: conn.protocol,
            security_mode: conn.security_mode,
            media_uri: conn.media_uri,
            control_port: conn.control_port,
            rtsp_port: conn.rtsp_port,
            srt_port: conn.srt_port,
            whep_port: conn.whep_port,
            cipher_suite: conn.cipher_suite,
            cert_sha256: self.expected_cert_sha256,
        })
    }

    /// Exchanges an SDP offer/answer over the authenticated TLS 1.3 PQC control channel.
    pub async fn exchange_webrtc_offer(
        &self,
        session_token: &str,
        sdp_offer: &str,
    ) -> Result<(String, Option<String>), TransportError> {
        let resp = self
            .send_request(
                "POST",
                "/api/webrtc/offer",
                &[
                    ("Content-Type", "application/sdp"),
                    (SESSION_TOKEN_HEADER, session_token),
                ],
                sdp_offer.as_bytes(),
            )
            .await?;
        if resp.status == 403 {
            return Err(TransportError::Forbidden(
                "WebRTC PQC offer rejected (403 Forbidden)".into(),
            ));
        }
        if resp.status != 200 && resp.status != 201 {
            return Err(TransportError::WebRtc(format!(
                "POST /api/webrtc/offer failed with HTTP {}",
                resp.status
            )));
        }
        let location = resp.header("location").map(|s| s.to_string());
        let answer_sdp = String::from_utf8(resp.body)
            .map_err(|_| TransportError::WebRtc("invalid UTF-8 SDP answer".into()))?;
        Ok((answer_sdp, location))
    }

    /// Requests the paired remote server to reconfigure protocol/security/resolution
    /// for an automated real-device benchmark run (PQC-authenticated only).
    pub async fn configure_benchmark(
        &self,
        session_token: &str,
        req: &BenchmarkConfigRequest,
    ) -> Result<(), TransportError> {
        let body = serde_json::to_vec(req)
            .map_err(|e| TransportError::InvalidConfig(format!("benchmark json encode: {e}")))?;
        let resp = self
            .send_request(
                "POST",
                "/api/benchmark/configure",
                &[
                    ("Content-Type", "application/json"),
                    (SESSION_TOKEN_HEADER, session_token),
                ],
                &body,
            )
            .await?;
        if resp.status == 403 {
            return Err(TransportError::Forbidden(
                "benchmark configure rejected (403 Forbidden)".into(),
            ));
        }
        if resp.status != 200 {
            let msg = String::from_utf8_lossy(&resp.body);
            return Err(TransportError::InvalidConfig(format!(
                "POST /api/benchmark/configure failed ({}): {}",
                resp.status, msg
            )));
        }
        Ok(())
    }
}

#[cfg(test)]
mod version_tests {
    use super::*;

    #[test]
    fn parses_semver_variants() {
        assert_eq!(parse_semver_triple("1.0.1"), Some((1, 0, 1)));
        assert_eq!(parse_semver_triple("v1.2.3+4"), Some((1, 2, 3)));
        assert_eq!(parse_semver_triple("V2.0.0-beta.1"), Some((2, 0, 0)));
        assert_eq!(parse_semver_triple(""), None);
        assert_eq!(parse_semver_triple("invalid"), None);
    }

    #[test]
    fn legacy_node_info_json_defaults_version_and_capabilities() {
        let raw = r#"{
            "peer_id": "p1",
            "display_name": "Phone",
            "protocol": "webrtc",
            "security_mode": "open",
            "control_port": 8765,
            "rtsp_port": 8554,
            "srt_port": 9000,
            "whep_port": 8768,
            "x25519_pub_hex": "",
            "mlkem768_ek_hex": "",
            "mlkem768_commit_hex": "",
            "cert_sha256_hex": "",
            "active_uri": "",
            "cipher_suite": ""
        }"#;
        let parsed: NodeInfoResponse = serde_json::from_str(raw).unwrap();
        assert!(parsed.app_version.is_empty());
        assert!(parsed.capabilities.is_empty());
    }
}

use std::net::SocketAddr;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

use async_trait::async_trait;
use bytes::Bytes;
use futures_util::{SinkExt, StreamExt, TryStreamExt};
use koestream_crypto::{FrameType, MediaCipher, SecurityMode};
use koestream_media::{
    DemuxedPacket, EncodedAudioFrame, EncodedVideoFrame, MpegTsDemuxer, MpegTsMuxer, TS_PACKET_SIZE,
};
use srt_protocol::access::RejectReason;
use srt_protocol::options::{
    DataRate, KeySize, LiveBandwidthMode, PacketSize, Percent, SenderDropDelay,
};
use srt_protocol::packet::ServerRejectReason;
use srt_protocol::settings::{KeySettings, Passphrase};
use srt_tokio::{SrtListener, SrtSocket};
use tokio::net::UdpSocket;
use tokio::sync::{mpsc, oneshot, Mutex, Notify, RwLock};
use tokio::task::JoinHandle;
use tracing::{debug, warn};

use crate::control::SessionRegistry;
use crate::error::TransportError;
use crate::traits::MediaTransport;
use crate::types::{
    build_active_uri, ReceivedMedia, StreamSessionInfo, TransportConfig, TransportStats,
};

const OPEN_TS_CHUNK_BYTES: usize = 7 * TS_PACKET_SIZE; // 1316 bytes
const PQC_TS_CHUNK_BYTES: usize = 6 * TS_PACKET_SIZE; // 1128 bytes (+ 28B AEAD <= 1316B)

struct SrtClientSender {
    id: u64,
    tx: mpsc::Sender<Vec<u8>>,
    cipher: Option<Arc<Mutex<MediaCipher>>>,
}

struct SrtServerState {
    clients: RwLock<Vec<SrtClientSender>>,
    next_client_id: AtomicU64,
    shutdown_notify: Notify,
    muxer: Mutex<MpegTsMuxer>,
    stats: Mutex<TransportStats>,
}

/// Real SRT Listener/Caller transport backed by `srt-tokio` and ISO 13818-1 MPEG-TS.
pub struct SrtTransport {
    config: TransportConfig,
    sessions: Arc<SessionRegistry>,
    active_uri: String,
    stats: Arc<Mutex<TransportStats>>,
    server_state: Option<Arc<SrtServerState>>,
    server_shutdown_tx: Option<oneshot::Sender<()>>,
    server_task: Option<JoinHandle<()>>,
    client_shutdown_tx: Option<oneshot::Sender<()>>,
    client_task: Option<JoinHandle<()>>,
    media_rx: Option<mpsc::Receiver<ReceivedMedia>>,
}

impl SrtTransport {
    pub fn new(config: TransportConfig, sessions: Arc<SessionRegistry>) -> Self {
        let active_uri = build_active_uri(&config);
        Self {
            config,
            sessions,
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

    /// Returns the actual bound UDP port after `start_server`.
    pub fn bound_port(&self) -> u16 {
        self.config.srt.port
    }
}

fn parse_srt_uri(
    target_uri: &str,
    default_port: u16,
) -> Result<(SocketAddr, Option<String>, bool), TransportError> {
    let (is_pqc, rest) = if let Some(r) = target_uri.strip_prefix("koestream+srt://") {
        (true, r)
    } else if let Some(r) = target_uri.strip_prefix("srt://") {
        (false, r)
    } else {
        return Err(TransportError::InvalidConfig(format!(
            "unsupported SRT URI scheme: {target_uri}"
        )));
    };

    let (authority, query) = match rest.split_once('?') {
        Some((a, q)) => (a, Some(q)),
        None => (rest, None),
    };
    let authority = authority.split('/').next().unwrap_or(authority);
    let addr_str = if authority.contains(':') {
        authority.to_string()
    } else {
        format!("{authority}:{default_port}")
    };
    let addr: SocketAddr = addr_str.parse().map_err(|e| {
        TransportError::InvalidConfig(format!("invalid SRT addr '{addr_str}': {e}"))
    })?;

    let mut passphrase = None;
    if let Some(q) = query {
        for pair in q.split('&') {
            if let Some((k, v)) = pair.split_once('=') {
                if k == "passphrase" && !v.is_empty() {
                    passphrase = Some(v.to_string());
                }
            }
        }
    }

    Ok((addr, passphrase, is_pqc))
}

#[async_trait]
impl MediaTransport for SrtTransport {
    async fn start_server(&mut self) -> Result<String, TransportError> {
        let bind_addr: SocketAddr = format!("{}:{}", self.config.bind_ip, self.config.srt.port)
            .parse()
            .map_err(|e| TransportError::InvalidConfig(format!("invalid SRT bind addr: {e}")))?;
        let udp = UdpSocket::bind(bind_addr).await?;
        let actual_addr = udp.local_addr()?;
        let actual_port = actual_addr.port();
        self.config.srt.port = actual_port;
        self.active_uri = build_active_uri(&self.config);

        let latency = Duration::from_millis(self.config.srt.latency_ms.max(20) as u64);
        let overhead_pct = u64::from(self.config.srt.arq_overhead_pct.clamp(5, 50));
        let drop_delay = if self.config.srt.tlpktdrop {
            SenderDropDelay::default()
        } else {
            SenderDropDelay::Extra(Duration::from_secs(60))
        };

        let mut builder = SrtListener::builder()
            .latency(latency)
            .bandwidth(LiveBandwidthMode::Estimated {
                expected: DataRate(2_000_000),
                overhead: Percent(overhead_pct),
            })
            .set(|o| {
                o.sender.max_payload_size = PacketSize(OPEN_TS_CHUNK_BYTES as u64);
                o.sender.drop_delay = drop_delay;
                o.connect.local = actual_addr;
            });

        let mode = self.config.effective_media_security_mode();
        let open_pass = self.config.srt.open_passphrase.clone();
        if mode == SecurityMode::Open {
            if let Some(pass) = open_pass.as_ref().filter(|p| !p.is_empty()) {
                builder = builder.encryption(32, pass.as_str());
            }
        }

        let (mut listener, mut incoming) = builder
            .socket(udp)
            .bind(actual_addr)
            .await
            .map_err(|e| TransportError::Srt(format!("SRT listener bind failed: {e}")))?;

        let cipher_suite = match mode {
            SecurityMode::Open => {
                if open_pass.as_deref().is_some_and(|p| !p.is_empty()) {
                    "SRT AES-256".to_string()
                } else {
                    "Open (No Media Encryption)".to_string()
                }
            }
            SecurityMode::ZeroTrustPqc => "SRT AES-256 + PQC ChaCha20-Poly1305".to_string(),
        };

        let muxer = MpegTsMuxer::new(
            self.config.video_codec,
            self.config.audio_config.codec,
            self.config.audio_config.channels,
        );
        let state = Arc::new(SrtServerState {
            clients: RwLock::new(Vec::new()),
            next_client_id: AtomicU64::new(1),
            shutdown_notify: Notify::new(),
            muxer: Mutex::new(muxer),
            stats: Mutex::new(TransportStats {
                active_uri: self.active_uri.clone(),
                cipher_suite: cipher_suite.clone(),
                ..Default::default()
            }),
        });
        self.server_state = Some(state.clone());
        {
            let mut st = self.stats.lock().await;
            st.active_uri = self.active_uri.clone();
            st.cipher_suite = cipher_suite;
        }

        let sessions = self.sessions.clone();
        let (shutdown_tx, mut shutdown_rx) = oneshot::channel();
        let task = tokio::spawn(async move {
            loop {
                tokio::select! {
                    _ = &mut shutdown_rx => {
                        debug!("SRT listener shutting down");
                        listener.close().await;
                        break;
                    }
                    maybe_req = incoming.incoming().next() => {
                        let Some(req) = maybe_req else { break; };
                        let state = state.clone();
                        let sessions = sessions.clone();
                        let open_pass = open_pass.clone();
                        tokio::spawn(async move {
                            let accepted = match mode {
                                SecurityMode::ZeroTrustPqc => {
                                    let Some(stream_id) = req.stream_id() else {
                                        let _ = req.reject(RejectReason::Server(ServerRejectReason::Forbidden)).await;
                                        return;
                                    };
                                    if req.key_size() != KeySize::AES256 {
                                        let _ = req.reject(RejectReason::Server(ServerRejectReason::BadRequest)).await;
                                        return;
                                    }
                                    let Some(active) = sessions.get_by_srt_stream_id(stream_id.as_str()).await else {
                                        let _ = req.reject(RejectReason::Server(ServerRejectReason::Forbidden)).await;
                                        return;
                                    };
                                    let key_settings = KeySettings {
                                        key_size: KeySize::AES256,
                                        passphrase: Passphrase::from(active.keys.srt_passphrase.as_str()),
                                    };
                                    let cipher = Arc::new(Mutex::new(MediaCipher::new(active.keys.media_key)));
                                    match req.accept(Some(key_settings)).await {
                                        Ok(sock) => (sock, Some(cipher)),
                                        Err(e) => {
                                            warn!("SRT PQC accept error: {e}");
                                            return;
                                        }
                                    }
                                }
                                SecurityMode::Open => {
                                    let key_settings = if let Some(pass) = open_pass.as_ref().filter(|p| !p.is_empty()) {
                                        if req.key_size() != KeySize::AES256 {
                                            let _ = req.reject(RejectReason::Server(ServerRejectReason::Unauthorized)).await;
                                            return;
                                        }
                                        Some(KeySettings {
                                            key_size: KeySize::AES256,
                                            passphrase: Passphrase::from(pass.as_str()),
                                        })
                                    } else {
                                        None
                                    };
                                    match req.accept(key_settings).await {
                                        Ok(sock) => (sock, None),
                                        Err(e) => {
                                            warn!("SRT Open accept error: {e}");
                                            return;
                                        }
                                    }
                                }
                            };

                            let (mut sock, cipher) = accepted;
                            let (tx, mut rx) = mpsc::channel::<Vec<u8>>(512);
                            let client_id = state.next_client_id.fetch_add(1, Ordering::Relaxed);
                            {
                                let mut clients = state.clients.write().await;
                                clients.push(SrtClientSender {
                                    id: client_id,
                                    tx,
                                    cipher,
                                });
                                let count = clients.len();
                                drop(clients);
                                state.stats.lock().await.active_clients = count;
                            }

                            loop {
                                tokio::select! {
                                    _ = state.shutdown_notify.notified() => break,
                                    maybe_payload = rx.recv() => {
                                        let Some(payload) = maybe_payload else { break; };
                                        if sock.send((Instant::now(), Bytes::from(payload))).await.is_err() {
                                            break;
                                        }
                                    }
                                    inbound = sock.try_next() => {
                                        match inbound {
                                            Ok(Some(_)) => {}
                                            Ok(None) | Err(_) => break,
                                        }
                                    }
                                }
                            }

                            {
                                let mut clients = state.clients.write().await;
                                clients.retain(|c| c.id != client_id);
                                let count = clients.len();
                                drop(clients);
                                state.stats.lock().await.active_clients = count;
                            }
                            let _ = sock.close().await;
                        });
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
        let (addr, uri_pass, is_pqc) = parse_srt_uri(target_uri, self.config.srt.port)?;
        let latency = Duration::from_millis(self.config.srt.latency_ms.max(20) as u64);

        let mut builder = SrtSocket::builder().latency(latency);
        let mut stream_id: Option<String> = None;
        let mut pqc_cipher: Option<MediaCipher> = None;

        if is_pqc {
            let sess = session.as_ref().ok_or_else(|| {
                TransportError::Forbidden("koestream+srt requires StreamSessionInfo".into())
            })?;
            let keys = sess.session_keys.as_ref().ok_or_else(|| {
                TransportError::Forbidden("koestream+srt requires PQC SessionKeys".into())
            })?;
            builder = builder.encryption(32, keys.srt_passphrase.as_str());
            stream_id = Some(keys.srt_stream_id.clone());
            pqc_cipher = Some(MediaCipher::new(keys.media_key));
        } else if let Some(pass) = uri_pass
            .as_deref()
            .or(self.config.srt.open_passphrase.as_deref())
            .filter(|p| !p.is_empty())
        {
            builder = builder.encryption(32, pass);
        }

        let mut socket = builder
            .call(addr, stream_id.as_deref())
            .await
            .map_err(|e| TransportError::Srt(format!("SRT call to {addr} failed: {e}")))?;

        let (media_tx, media_rx) = mpsc::channel(256);
        self.media_rx = Some(media_rx);
        self.active_uri = target_uri.to_string();

        let stats = self.stats.clone();
        stats.lock().await.active_uri = target_uri.to_string();

        let (shutdown_tx, mut shutdown_rx) = oneshot::channel();
        let task = tokio::spawn(async move {
            let mut demuxer = MpegTsDemuxer::new();
            let mut cipher = pqc_cipher;
            loop {
                tokio::select! {
                    _ = &mut shutdown_rx => {
                        let _ = socket.close().await;
                        break;
                    }
                    item = socket.try_next() => {
                        match item {
                            Ok(Some((_ts, bytes))) => {
                                let plain = if let Some(c) = cipher.as_mut() {
                                    match c.decrypt_media_frame(&bytes, true) {
                                        Ok((_, p)) => p,
                                        Err(e) => {
                                            debug!("SRT PQC decrypt failed: {e}");
                                            continue;
                                        }
                                    }
                                } else {
                                    bytes.to_vec()
                                };

                                {
                                    let mut st = stats.lock().await;
                                    st.packets_received += 1;
                                    st.bytes_received += bytes.len() as u64;
                                }

                                if let Ok(packets) = demuxer.push_bytes(&plain) {
                                    for pkt in packets {
                                        match pkt {
                                            DemuxedPacket::Video(v) => {
                                                let _ = media_tx.try_send(ReceivedMedia::Video(v));
                                            }
                                            DemuxedPacket::Audio(a) => {
                                                let _ = media_tx.try_send(ReceivedMedia::Audio(a));
                                            }
                                        }
                                    }
                                }
                            }
                            Ok(None) | Err(_) => break,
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
        let ts_bytes = state.muxer.lock().await.mux_video(frame);
        broadcast_ts(&state, &self.stats, &ts_bytes).await
    }

    async fn send_audio_frame(&mut self, frame: &EncodedAudioFrame) -> Result<(), TransportError> {
        let Some(state) = self.server_state.clone() else {
            return Err(TransportError::Closed);
        };
        let ts_bytes = state.muxer.lock().await.mux_audio(frame);
        broadcast_ts(&state, &self.stats, &ts_bytes).await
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

async fn broadcast_ts(
    state: &Arc<SrtServerState>,
    outer_stats: &Arc<Mutex<TransportStats>>,
    ts_bytes: &[u8],
) -> Result<(), TransportError> {
    let clients = state.clients.read().await;
    let mut sent = 0u64;
    let mut bytes_sent = 0u64;

    for client in clients.iter() {
        let chunk_size = if client.cipher.is_some() {
            PQC_TS_CHUNK_BYTES
        } else {
            OPEN_TS_CHUNK_BYTES
        };
        for chunk in ts_bytes.chunks(chunk_size) {
            let payload = if let Some(cipher) = &client.cipher {
                cipher
                    .lock()
                    .await
                    .encrypt_media_frame(FrameType::Generic, 0, chunk)?
            } else {
                chunk.to_vec()
            };
            if client.tx.try_send(payload).is_ok() {
                sent += 1;
                bytes_sent += chunk.len() as u64;
            }
        }
    }
    let active = clients.len();
    drop(clients);

    let mut st = state.stats.lock().await;
    st.packets_sent += sent;
    st.bytes_sent += bytes_sent;
    st.active_clients = active;
    *outer_stats.lock().await = st.clone();
    Ok(())
}

#![deny(unsafe_code)]

use std::net::SocketAddr;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicI32, AtomicU32, AtomicU64, Ordering};
use std::sync::{Arc, OnceLock};
use std::time::Duration;

use koestream_crypto::{CryptoService, QrPairingPayload, SecurityMode};
#[cfg(target_os = "linux")]
use koestream_media::platform::{
    linux::{LinuxPulseAudioOutput, LinuxV4l2VirtualCamera, LinuxVideoDecoder},
    AudioOutputSink, VideoDecoderSink, VirtualCameraBackend, VirtualCameraSink,
};
#[cfg(target_os = "windows")]
use koestream_media::platform::{
    windows::{WindowsAudioOutput, WindowsVideoDecoder, WindowsVirtualCamera},
    AudioOutputSink, VideoDecoderSink, VirtualCameraBackend, VirtualCameraSink,
};
#[cfg(not(any(target_os = "windows", target_os = "linux")))]
use koestream_media::transform_rgba;
use koestream_media::{
    compute_vu_rms, le_bytes_to_pcm_i16, set_media_ingress_sink, AudioCodec, AudioConfig,
    EncodedAudioFrame, EncodedVideoFrame, MediaIngressSink, OpusDecoderWrapper, OpusEncoderWrapper,
    PreviewRingBuffer, Rotation,
};
use koestream_transport::{
    build_active_uri, get_local_lan_ips, BeaconPayload, ControlClient, DiscoveryService,
    FileTransferClient, FileTransferReceiver, MediaTransport, PqcControlServer, ReceivedMedia,
    RtspTransport, SessionRegistry, SrtTransport, StreamingProtocol, UsbAdbManager,
    WebRtcTransport, DEFAULT_UDP_BEACON_PORT,
};
use tokio::runtime::Runtime;
use tokio::sync::{broadcast, Mutex, RwLock};
use tokio::task::JoinHandle;
use tracing::{debug, warn};

use crate::models::{
    FfiAdbDevice, FfiAudioOutputDevice, FfiClipboardNotice, FfiDiscoveredDevice,
    FfiNodeIdentityInfo, FfiPreviewFrame, FfiQrPairingData, FfiStreamConfig, FfiStreamTelemetry,
    FfiTransferProgress, FfiTrustedPeer, FfiVirtualDriverStatus,
};

/// Default peer ID before `init_node` is called.
const DEFAULT_PEER_ID: &str = "koestream-node";

/// Orders candidate LAN IPv4 addresses so real Wi-Fi/Ethernet subnets come
/// before virtual adapters (WSL, Hyper-V, Docker).
fn prioritize_lan_ips(mut ips: Vec<String>) -> Vec<String> {
    fn rank(ip: &str) -> u8 {
        if ip.starts_with("192.168.") {
            0
        } else if ip.starts_with("10.") {
            1
        } else if let Some(rest) = ip.strip_prefix("172.") {
            let second = rest
                .split('.')
                .next()
                .and_then(|s| s.parse::<u8>().ok())
                .unwrap_or(0);
            if (16..=31).contains(&second) {
                2
            } else {
                3
            }
        } else if ip == "127.0.0.1" {
            5
        } else {
            4
        }
    }
    ips.sort_by_key(|ip| rank(ip));
    ips
}

struct NativeIngressBridge {
    video_tx: tokio::sync::mpsc::Sender<EncodedVideoFrame>,
    audio_tx: tokio::sync::mpsc::Sender<(i64, u32, u8, Vec<i16>)>,
    mic_enabled: Arc<AtomicBool>,
    audio_only: Arc<AtomicBool>,
}

impl NativeIngressBridge {
    fn new(
        server_transport: Arc<Mutex<Option<Box<dyn MediaTransport>>>>,
        audio_config: Arc<RwLock<AudioConfig>>,
        opus_encoder: Arc<Mutex<Option<OpusEncoderWrapper>>>,
        mic_enabled: Arc<AtomicBool>,
        audio_only: Arc<AtomicBool>,
        rt: &tokio::runtime::Handle,
    ) -> Self {
        let (video_tx, mut video_rx) = tokio::sync::mpsc::channel::<EncodedVideoFrame>(16);
        let (audio_tx, mut audio_rx) = tokio::sync::mpsc::channel::<(i64, u32, u8, Vec<i16>)>(32);

        let srv_v = server_transport.clone();
        rt.spawn(async move {
            while let Some(frame) = video_rx.recv().await {
                let mut guard = srv_v.lock().await;
                if let Some(transport) = guard.as_mut() {
                    let _ = transport.send_video_nalu(&frame).await;
                }
            }
        });

        let srv_a = server_transport;
        rt.spawn(async move {
            while let Some((pts_us, sample_rate, channels, pcm_vec)) = audio_rx.recv().await {
                let cfg = audio_config.read().await.clone();
                let encoded = match cfg.codec {
                    AudioCodec::Opus => {
                        let mut guard = opus_encoder.lock().await;
                        if guard.is_none() {
                            *guard = OpusEncoderWrapper::new(cfg.clone()).ok();
                        }
                        let Some(enc) = guard.as_mut() else {
                            continue;
                        };
                        match enc.encode(&pcm_vec) {
                            Ok(data) if !data.is_empty() => EncodedAudioFrame {
                                codec: AudioCodec::Opus,
                                sample_rate,
                                channels,
                                pts_us,
                                data,
                            },
                            _ => continue,
                        }
                    }
                    AudioCodec::Pcm48k => EncodedAudioFrame {
                        codec: AudioCodec::Pcm48k,
                        sample_rate,
                        channels,
                        pts_us,
                        data: koestream_media::pcm_i16_to_le_bytes(&pcm_vec),
                    },
                };
                let mut guard = srv_a.lock().await;
                if let Some(transport) = guard.as_mut() {
                    let _ = transport.send_audio_frame(&encoded).await;
                }
            }
        });

        Self {
            video_tx,
            audio_tx,
            mic_enabled,
            audio_only,
        }
    }
}

impl MediaIngressSink for NativeIngressBridge {
    fn on_video_nalu(&self, frame: EncodedVideoFrame) {
        if self.audio_only.load(Ordering::Relaxed) {
            return;
        }
        let _ = self.video_tx.try_send(frame);
    }

    fn on_audio_pcm(&self, pts_us: i64, sample_rate: u32, channels: u8, pcm: &[i16]) {
        if !self.mic_enabled.load(Ordering::Relaxed) && !self.audio_only.load(Ordering::Relaxed) {
            return;
        }
        let _ = self
            .audio_tx
            .try_send((pts_us, sample_rate, channels, pcm.to_vec()));
    }
}

#[derive(Debug, Clone)]
struct ConnectedPeerState {
    ip: String,
    control_port: u16,
    session_token: String,
    control_key: Option<[u8; 32]>,
    cert_sha256: Option<[u8; 32]>,
    active_uri: String,
    cipher_suite: String,
    peer_app_version: String,
    peer_capabilities: Vec<String>,
}

/// Global headless Rust runtime backing `flutter_rust_bridge` v2 API calls.
pub struct KoeStreamRuntime {
    tokio_rt: Runtime,
    display_name: RwLock<String>,
    crypto: Arc<Mutex<CryptoService>>,
    sessions: Arc<SessionRegistry>,
    discovery: Mutex<DiscoveryService>,
    adb: UsbAdbManager,
    control_server: Mutex<Option<PqcControlServer>>,
    pairing_server: Mutex<Option<(PqcControlServer, u16)>>,
    server_transport: Arc<Mutex<Option<Box<dyn MediaTransport>>>>,
    client_transport: Arc<Mutex<Option<Box<dyn MediaTransport>>>>,
    client_pump_task: Mutex<Option<JoinHandle<()>>>,
    telemetry_task: Mutex<Option<JoinHandle<()>>>,
    connected_peer: Arc<RwLock<Option<ConnectedPeerState>>>,
    server_config: Arc<RwLock<Option<FfiStreamConfig>>>,
    saved_pre_bench_config: Mutex<Option<FfiStreamConfig>>,
    pending_capture_config: std::sync::Mutex<Option<(u32, u32, u32)>>,
    audio_config: Arc<RwLock<AudioConfig>>,
    opus_encoder: Arc<Mutex<Option<OpusEncoderWrapper>>>,
    mic_enabled: Arc<AtomicBool>,
    audio_only: Arc<AtomicBool>,
    server_running: Arc<AtomicBool>,
    preview_enabled: Arc<AtomicBool>,
    preview_ring: Arc<PreviewRingBuffer>,
    rotation_quarters: Arc<AtomicI32>,
    mirror_horizontal: Arc<AtomicBool>,
    freeze_video: Arc<AtomicBool>,
    audio_gain_pct: Arc<AtomicU32>,
    audio_muted: Arc<AtomicBool>,
    audio_monitor_enabled: Arc<AtomicBool>,
    selected_audio_output_idx: Arc<AtomicI32>,
    audio_vu_bits: Arc<AtomicU32>,
    measured_rtt_bits: Arc<AtomicU32>,
    measured_jitter_bits: Arc<AtomicU32>,
    received_video_frames: Arc<AtomicU64>,
    transfer_cancel: Arc<AtomicBool>,
    confirm_incoming_transfers: Arc<AtomicBool>,
    pending_confirmations:
        Arc<Mutex<std::collections::HashMap<String, tokio::sync::oneshot::Sender<bool>>>>,
    #[cfg_attr(not(target_os = "android"), allow(dead_code))]
    android_files_dir: std::sync::RwLock<Option<PathBuf>>,
    #[cfg_attr(not(target_os = "android"), allow(dead_code))]
    android_wrapping_key: std::sync::RwLock<Option<zeroize::Zeroizing<[u8; 32]>>>,
    telemetry_tx: broadcast::Sender<FfiStreamTelemetry>,
    preview_tx: broadcast::Sender<FfiPreviewFrame>,
    devices_tx: broadcast::Sender<Vec<FfiDiscoveredDevice>>,
    transfer_tx: broadcast::Sender<Option<FfiTransferProgress>>,
    clipboard_tx: broadcast::Sender<FfiClipboardNotice>,
    file_receiver: RwLock<Option<Arc<FileTransferReceiver>>>,
    #[cfg(any(target_os = "windows", target_os = "linux"))]
    dictation: Arc<crate::stt::DictationManager>,
}

static GLOBAL_RUNTIME: OnceLock<Arc<KoeStreamRuntime>> = OnceLock::new();

pub fn runtime() -> Arc<KoeStreamRuntime> {
    GLOBAL_RUNTIME
        .get_or_init(|| {
            let tokio_rt = tokio::runtime::Builder::new_multi_thread()
                .enable_all()
                .thread_name("koestream-rt")
                .build()
                .expect("failed to build Tokio runtime");

            let (telemetry_tx, _) = broadcast::channel(16);
            let (preview_tx, _) = broadcast::channel(4);
            let (devices_tx, _) = broadcast::channel(16);
            let (transfer_tx, _) = broadcast::channel(16);
            let (clipboard_tx, _) = broadcast::channel(16);

            let server_transport: Arc<Mutex<Option<Box<dyn MediaTransport>>>> =
                Arc::new(Mutex::new(None));
            let audio_config = Arc::new(RwLock::new(AudioConfig::default()));
            let opus_encoder = Arc::new(Mutex::new(None));
            let mic_enabled = Arc::new(AtomicBool::new(true));
            let audio_only = Arc::new(AtomicBool::new(false));

            set_media_ingress_sink(Arc::new(NativeIngressBridge::new(
                server_transport.clone(),
                audio_config.clone(),
                opus_encoder.clone(),
                mic_enabled.clone(),
                audio_only.clone(),
                tokio_rt.handle(),
            )));

            Arc::new(KoeStreamRuntime {
                tokio_rt,
                display_name: RwLock::new("KoeStream Node".to_string()),
                crypto: Arc::new(Mutex::new(CryptoService::new(DEFAULT_PEER_ID))),
                sessions: Arc::new(SessionRegistry::new()),
                discovery: Mutex::new(DiscoveryService::new()),
                adb: UsbAdbManager::new(None),
                control_server: Mutex::new(None),
                pairing_server: Mutex::new(None),
                server_transport,
                client_transport: Arc::new(Mutex::new(None)),
                client_pump_task: Mutex::new(None),
                telemetry_task: Mutex::new(None),
                connected_peer: Arc::new(RwLock::new(None)),
                server_config: Arc::new(RwLock::new(None)),
                saved_pre_bench_config: Mutex::new(None),
                pending_capture_config: std::sync::Mutex::new(None),
                audio_config,
                opus_encoder,
                mic_enabled,
                audio_only,
                server_running: Arc::new(AtomicBool::new(false)),
                preview_enabled: Arc::new(AtomicBool::new(false)),
                preview_ring: Arc::new(PreviewRingBuffer::new(false, 30, 1280, 720)),
                rotation_quarters: Arc::new(AtomicI32::new(0)),
                mirror_horizontal: Arc::new(AtomicBool::new(false)),
                freeze_video: Arc::new(AtomicBool::new(false)),
                audio_gain_pct: Arc::new(AtomicU32::new(100)),
                audio_muted: Arc::new(AtomicBool::new(false)),
                audio_monitor_enabled: Arc::new(AtomicBool::new(false)),
                selected_audio_output_idx: Arc::new(AtomicI32::new(-1)),
                audio_vu_bits: Arc::new(AtomicU32::new(0)),
                measured_rtt_bits: Arc::new(AtomicU32::new(0)),
                measured_jitter_bits: Arc::new(AtomicU32::new(0)),
                received_video_frames: Arc::new(AtomicU64::new(0)),
                transfer_cancel: Arc::new(AtomicBool::new(false)),
                confirm_incoming_transfers: Arc::new(AtomicBool::new(true)),
                pending_confirmations: Arc::new(Mutex::new(std::collections::HashMap::new())),
                android_files_dir: std::sync::RwLock::new(None),
                android_wrapping_key: std::sync::RwLock::new(None),
                telemetry_tx,
                preview_tx,
                devices_tx,
                transfer_tx,
                clipboard_tx,
                file_receiver: RwLock::new(None),
                #[cfg(any(target_os = "windows", target_os = "linux"))]
                dictation: Arc::new(crate::stt::DictationManager::new()),
            })
        })
        .clone()
}

impl KoeStreamRuntime {
    pub fn block_on<F: std::future::Future>(&self, fut: F) -> F::Output {
        self.tokio_rt.block_on(fut)
    }

    pub fn configure_android_storage(
        &self,
        files_dir: PathBuf,
        wrapping_key: zeroize::Zeroizing<[u8; 32]>,
    ) {
        if let Ok(mut guard) = self.android_files_dir.write() {
            *guard = Some(files_dir);
        }
        if let Ok(mut guard) = self.android_wrapping_key.write() {
            *guard = Some(wrapping_key);
        }
    }

    fn default_downloads_dir(&self) -> PathBuf {
        #[cfg(target_os = "android")]
        {
            if let Ok(guard) = self.android_files_dir.read() {
                if let Some(dir) = guard.as_ref() {
                    return dir.join("downloads");
                }
            }
            return PathBuf::from("/data/user/0/com.koestream/files/downloads");
        }
        #[cfg(target_os = "windows")]
        {
            if let Ok(profile) = std::env::var("USERPROFILE") {
                return PathBuf::from(profile).join("Downloads");
            }
        }
        #[cfg(all(not(target_os = "windows"), not(target_os = "android")))]
        {
            if let Ok(home) = std::env::var("HOME") {
                return PathBuf::from(home).join("Downloads");
            }
        }
        #[allow(unreachable_code)]
        {
            warn!("falling back to temp directory for downloads");
            std::env::temp_dir().join("koestream-downloads")
        }
    }

    pub fn init_node(
        self: &Arc<Self>,
        peer_id: String,
        display_name: String,
    ) -> Result<FfiNodeIdentityInfo, String> {
        self.block_on(async {
            let trimmed_peer_id = peer_id.trim();
            let clean_name = if display_name.trim().is_empty() {
                "KoeStream".to_string()
            } else {
                display_name.trim().to_string()
            };

            *self.display_name.write().await = clean_name.clone();
            let mut crypto_guard = self.crypto.lock().await;
            if trimmed_peer_id.is_empty() {
                let persistent: Result<CryptoService, String> = {
                    #[cfg(any(target_os = "windows", target_os = "linux"))]
                    {
                        koestream_crypto::default_os_store()
                            .and_then(|store| CryptoService::open_persistent("", store))
                            .map_err(|e| e.to_string())
                    }
                    #[cfg(target_os = "android")]
                    {
                        let dir = self.android_files_dir.read().ok().and_then(|g| g.clone());
                        let key = self
                            .android_wrapping_key
                            .read()
                            .ok()
                            .and_then(|g| g.clone());
                        match (dir, key) {
                            (Some(d), Some(k)) => koestream_crypto::EncryptedFileSecretStore::new(
                                d.join("keystore"),
                                *k,
                            )
                            .and_then(|store| CryptoService::open_persistent("", Box::new(store)))
                            .map_err(|e| e.to_string()),
                            _ => Err("Android keystore storage not configured".to_string()),
                        }
                    }
                    #[cfg(not(any(
                        target_os = "windows",
                        target_os = "linux",
                        target_os = "android"
                    )))]
                    {
                        Err("no persistent keystore on this platform".to_string())
                    }
                };
                match persistent {
                    Ok(svc) => {
                        *crypto_guard = svc;
                    }
                    Err(e) => {
                        warn!("falling back to ephemeral keystore: {e}");
                        let fallback_id = format!(
                            "koe-{}",
                            &hex::encode(
                                chrono::Utc::now()
                                    .timestamp_nanos_opt()
                                    .unwrap_or(0)
                                    .to_be_bytes()
                            )[..8]
                        );
                        *crypto_guard = CryptoService::new(&fallback_id);
                    }
                }
            } else {
                // Explicit peer_id (e.g. integration tests): keep isolated ephemeral service.
                *crypto_guard = CryptoService::new(trimmed_peer_id);
            }

            let clean_id = crypto_guard.peer_id().to_string();
            let pubs = crypto_guard.public_keys();
            let x_hex = hex::encode(pubs.x25519_pub);
            let m_hex = hex::encode(pubs.mlkem768_pub_hash);
            let fingerprint = x_hex
                .as_bytes()
                .chunks(4)
                .take(4)
                .map(|c| std::str::from_utf8(c).unwrap_or("").to_ascii_uppercase())
                .collect::<Vec<_>>()
                .join(":");
            drop(crypto_guard);

            self.ensure_telemetry_loop().await;

            #[cfg(target_os = "windows")]
            {
                let mut vcam = WindowsVirtualCamera;
                let _ = vcam.open(1920, 1080, 30, VirtualCameraBackend::DirectShowFilter);
            }

            // On desktop hosts, keep a TLS 1.3 PQC control + file receiver listener up so
            // paired phones can send files and clipboard text even before opening the QR modal.
            #[cfg(not(target_os = "android"))]
            {
                let _ = self.ensure_pairing_control_server(8767).await;
            }

            Ok(FfiNodeIdentityInfo {
                peer_id: clean_id,
                display_name: clean_name,
                fingerprint,
                x25519_pub_hex: x_hex,
                mlkem768_commit_hex: m_hex,
                local_ips: get_local_lan_ips(),
            })
        })
    }

    pub fn local_ips(&self) -> Vec<String> {
        get_local_lan_ips()
    }

    pub fn compute_active_uri(
        &self,
        config: &FfiStreamConfig,
        advertised_ip: Option<&str>,
    ) -> String {
        let ip = advertised_ip
            .filter(|s| !s.trim().is_empty())
            .map(|s| s.to_string())
            .unwrap_or_else(|| {
                get_local_lan_ips()
                    .into_iter()
                    .next()
                    .unwrap_or_else(|| "127.0.0.1".to_string())
            });
        build_active_uri(&config.to_transport_config(&ip))
    }

    fn build_file_receiver(&self) -> Arc<FileTransferReceiver> {
        let pending = self.pending_confirmations.clone();
        let confirm_cb: koestream_transport::ConfirmTransferCallback = Arc::new(move |req| {
            let pending = pending.clone();
            Box::pin(async move {
                let (tx, rx) = tokio::sync::oneshot::channel();
                pending.lock().await.insert(req.transfer_id.clone(), tx);
                let result = tokio::time::timeout(Duration::from_secs(60), rx).await;
                pending.lock().await.remove(&req.transfer_id);
                matches!(result, Ok(Ok(true)))
            })
        });
        Arc::new(FileTransferReceiver::new(
            self.default_downloads_dir(),
            self.confirm_incoming_transfers.load(Ordering::Relaxed),
            Some(confirm_cb),
        ))
    }

    pub fn set_confirm_incoming_transfers(&self, enabled: bool) {
        self.confirm_incoming_transfers
            .store(enabled, Ordering::Relaxed);
        self.block_on(async {
            if let Some(rx) = self.file_receiver.read().await.as_ref() {
                rx.set_require_confirmation(enabled);
            }
        });
    }

    pub fn respond_incoming_transfer(&self, transfer_id: &str, accept: bool) -> bool {
        self.block_on(async {
            if let Some(tx) = self.pending_confirmations.lock().await.remove(transfer_id) {
                tx.send(accept).is_ok()
            } else {
                false
            }
        })
    }

    async fn ensure_pairing_control_server(&self, signaling_port: u16) -> Result<u16, String> {
        let mut guard = self.pairing_server.lock().await;
        if let Some((_, port)) = guard.as_ref() {
            return Ok(*port);
        }

        let name = self.display_name.read().await.clone();
        let peer_id = self.crypto.lock().await.peer_id().to_string();
        let local_ips = prioritize_lan_ips(get_local_lan_ips());
        let advertised_ip = local_ips
            .first()
            .cloned()
            .unwrap_or_else(|| "127.0.0.1".to_string());

        let try_ports = if signaling_port != 0 {
            vec![signaling_port, 0]
        } else {
            vec![0]
        };

        let mut last_err = String::from("could not bind pairing control server");
        for port in try_ports {
            let tc = koestream_transport::TransportConfig {
                advertised_ip: advertised_ip.clone(),
                control_port: port,
                ..Default::default()
            };
            let mut srv = PqcControlServer::with_generated_cert(
                &name,
                &peer_id,
                tc,
                self.crypto.clone(),
                self.sessions.clone(),
            )
            .map_err(|e| e.to_string())?;

            let receiver = self.build_file_receiver();
            srv.set_file_handler(receiver.control_handler()).await;
            srv.set_file_stream_handler(receiver.stream_handler()).await;
            self.spawn_file_receiver_forwarders(receiver.clone());

            match srv.start().await {
                Ok(addr) => {
                    *self.file_receiver.write().await = Some(receiver);
                    let bound = addr.port();
                    *guard = Some((srv, bound));
                    return Ok(bound);
                }
                Err(e) => {
                    last_err = e.to_string();
                }
            }
        }
        Err(last_err)
    }

    pub fn generate_qr_pairing(&self, signaling_port: u16) -> Result<FfiQrPairingData, String> {
        self.block_on(async {
            let name = self.display_name.read().await.clone();
            let local_ips = prioritize_lan_ips(get_local_lan_ips());
            let bound_port = self.ensure_pairing_control_server(signaling_port).await?;

            let payload = self.crypto.lock().await.create_qr_pairing_payload(
                name,
                local_ips.clone(),
                bound_port,
            );
            let qr_uri = payload.to_qr_uri().map_err(|e| e.to_string())?;
            Ok(FfiQrPairingData {
                qr_uri,
                otp_token: payload.otp_token,
                peer_id: payload.peer_id,
                computer_name: payload.computer_name,
                local_ips,
                signaling_port: bound_port,
                x25519_pub_hex: payload.x25519_pub_hex,
                mlkem768_commit_hex: payload.mlkem768_pub_hash_hex,
            })
        })
    }

    pub fn parse_qr_pairing_uri(&self, raw_uri: &str) -> Result<FfiQrPairingData, String> {
        let p = QrPairingPayload::parse_qr_uri(raw_uri).map_err(|e| e.to_string())?;
        Ok(FfiQrPairingData {
            qr_uri: raw_uri.to_string(),
            otp_token: p.otp_token,
            peer_id: p.peer_id,
            computer_name: p.computer_name,
            local_ips: p.local_ips,
            signaling_port: p.signaling_port,
            x25519_pub_hex: p.x25519_pub_hex,
            mlkem768_commit_hex: p.mlkem768_pub_hash_hex,
        })
    }

    pub fn authorize_pairing_otp(&self, otp: &str) -> Result<(), String> {
        self.authorize_pairing_otp_on_port(otp, 8767)
    }

    pub fn authorize_pairing_otp_on_port(&self, otp: &str, port: u16) -> Result<(), String> {
        self.block_on(async {
            let clean = otp.trim().replace('#', "");
            if clean.is_empty() {
                return Err("OTP cannot be empty".to_string());
            }
            let name = self.display_name.read().await.clone();

            // 1. Collect high-priority candidates: USB reverse loopback + previously paired PC IPs.
            let mut candidates: Vec<String> = vec!["127.0.0.1".to_string()];
            {
                let crypto = self.crypto.lock().await;
                for p in crypto.trusted_peers() {
                    let ip = p.host_ip.trim();
                    if !ip.is_empty() && !candidates.iter().any(|c| c == ip) {
                        candidates.push(ip.to_string());
                    }
                }
            }

            // 2. Probe local /24 LAN subnets for any open pairing server on `port`.
            let my_ips = prioritize_lan_ips(get_local_lan_ips());
            let mut subnet_hosts: Vec<String> = Vec::new();
            for local_ip in &my_ips {
                let parts: Vec<&str> = local_ip.split('.').collect();
                if parts.len() == 4 {
                    let prefix = format!("{}.{}.{}", parts[0], parts[1], parts[2]);
                    for last in 1u8..=254u8 {
                        let ip = format!("{prefix}.{last}");
                        if my_ips.iter().any(|m| m == &ip) || candidates.iter().any(|c| c == &ip) {
                            continue;
                        }
                        if !subnet_hosts.contains(&ip) {
                            subnet_hosts.push(ip);
                        }
                    }
                }
            }

            let probe_targets = |ips: Vec<String>| async move {
                let sem = Arc::new(tokio::sync::Semaphore::new(64));
                let mut set = tokio::task::JoinSet::new();
                for ip in ips {
                    let sem = sem.clone();
                    set.spawn(async move {
                        let Ok(_permit) = sem.acquire_owned().await else {
                            return None;
                        };
                        let addr: SocketAddr = format!("{ip}:{port}").parse().ok()?;
                        match tokio::time::timeout(
                            Duration::from_millis(350),
                            tokio::net::TcpStream::connect(addr),
                        )
                        .await
                        {
                            Ok(Ok(_)) => Some(ip),
                            _ => None,
                        }
                    });
                }
                let mut open = Vec::new();
                while let Some(res) = set.join_next().await {
                    if let Ok(Some(ip)) = res {
                        open.push(ip);
                    }
                }
                open
            };

            let mut reachable = probe_targets(candidates).await;
            let mut last_err = String::from(
                "no PC pairing server accepted the PIN (keep Pair with QR open on your PC on the same network)",
            );

            // Try high-priority targets first before scanning the whole /24.
            for host_ip in reachable.drain(..) {
                let Ok(addr) = format!("{host_ip}:{port}").parse::<SocketAddr>() else {
                    continue;
                };
                let client = ControlClient::new(addr, None);
                let mut crypto = self.crypto.lock().await;
                match tokio::time::timeout(
                    Duration::from_secs(3),
                    client.pair_with_otp(&mut crypto, &name, &clean, port),
                )
                .await
                {
                    Ok(Ok(_)) => return Ok(()),
                    Ok(Err(e)) => last_err = e.to_string(),
                    Err(_) => last_err = format!("timeout connecting to {addr}"),
                }
            }

            if !subnet_hosts.is_empty() {
                let lan_open = probe_targets(subnet_hosts).await;
                for host_ip in lan_open {
                    let Ok(addr) = format!("{host_ip}:{port}").parse::<SocketAddr>() else {
                        continue;
                    };
                    let client = ControlClient::new(addr, None);
                    let mut crypto = self.crypto.lock().await;
                    match tokio::time::timeout(
                        Duration::from_secs(3),
                        client.pair_with_otp(&mut crypto, &name, &clean, port),
                    )
                    .await
                    {
                        Ok(Ok(_)) => return Ok(()),
                        Ok(Err(e)) => last_err = e.to_string(),
                        Err(_) => last_err = format!("timeout connecting to {addr}"),
                    }
                }
            }

            Err(last_err)
        })
    }

    pub fn list_trusted_peers(&self) -> Vec<FfiTrustedPeer> {
        self.block_on(async {
            self.crypto
                .lock()
                .await
                .trusted_peers()
                .into_iter()
                .map(|p| FfiTrustedPeer {
                    peer_id: p.peer_id,
                    computer_name: p.computer_name,
                    fingerprint: p.fingerprint,
                    paired_at_iso: p.paired_at_iso,
                    host_ip: p.host_ip,
                    signaling_port: p.signaling_port,
                })
                .collect()
        })
    }

    pub fn revoke_trusted_peer(&self, peer_id: &str) -> bool {
        self.block_on(async { self.crypto.lock().await.revoke_trusted_peer(peer_id) })
    }

    pub fn start_mobile_server(
        self: &Arc<Self>,
        config: FfiStreamConfig,
    ) -> Result<String, String> {
        self.block_on(async {
            self.stop_mobile_server_inner().await;

            let advertised_ip = get_local_lan_ips()
                .into_iter()
                .next()
                .unwrap_or_else(|| "127.0.0.1".to_string());
            let mut tc = config.to_transport_config(&advertised_ip);

            *self.audio_config.write().await = tc.audio_config.clone();
            *self.opus_encoder.lock().await = None;
            self.mic_enabled
                .store(config.mic_enabled, Ordering::Relaxed);
            self.audio_only.store(config.audio_only, Ordering::Relaxed);
            *self.server_config.write().await = Some(config.clone());

            let peer_id = self.crypto.lock().await.peer_id().to_string();
            let display_name = self.display_name.read().await.clone();

            // Always-on TLS 1.3 PQC control server.
            let mut ctrl = PqcControlServer::with_generated_cert(
                &display_name,
                &peer_id,
                tc.clone(),
                self.crypto.clone(),
                self.sessions.clone(),
            )
            .map_err(|e| e.to_string())?;
            let cert = ctrl.certificate();

            // Always-on E2EE file transfer receiver.
            let receiver = self.build_file_receiver();
            ctrl.set_file_handler(receiver.control_handler()).await;
            ctrl.set_file_stream_handler(receiver.stream_handler())
                .await;
            self.spawn_file_receiver_forwarders(receiver.clone());
            *self.file_receiver.write().await = Some(receiver);

            // PQC-authenticated remote benchmark reconfiguration handler.
            let me_bench = Arc::clone(self);
            ctrl.set_benchmark_handler(Arc::new(move |req| {
                let me_bench = Arc::clone(&me_bench);
                Box::pin(async move { me_bench.apply_remote_benchmark_config(req).await })
            }))
            .await;

            // Create and start selected media transport (wiring WebRTC PQC offer handler before boxing).
            let transport: Box<dyn MediaTransport> = match tc.effective_protocol() {
                StreamingProtocol::WebRtc => {
                    let mut w = WebRtcTransport::new(tc.clone());
                    w.start_server().await.map_err(|e| e.to_string())?;
                    if tc.effective_media_security_mode() == SecurityMode::ZeroTrustPqc {
                        if let Some(handler) = w.pqc_offer_handler() {
                            ctrl.set_webrtc_offer_handler(handler).await;
                        }
                    }
                    Box::new(w)
                }
                StreamingProtocol::Rtsp => {
                    let mut r = RtspTransport::new(tc.clone(), self.sessions.clone())
                        .with_certificate(cert);
                    r.start_server().await.map_err(|e| e.to_string())?;
                    Box::new(r)
                }
                StreamingProtocol::Srt => {
                    let mut s = SrtTransport::new(tc.clone(), self.sessions.clone());
                    s.start_server().await.map_err(|e| e.to_string())?;
                    Box::new(s)
                }
            };

            let ctrl_addr = ctrl.start().await.map_err(|e| e.to_string())?;
            tc.control_port = ctrl_addr.port();
            let active_uri = transport.active_uri();

            // Announce via mDNS + UDP beacons (best effort).
            let pubs = self.crypto.lock().await.public_keys();
            let beacon = BeaconPayload::new(
                peer_id,
                display_name,
                ctrl_addr.port(),
                tc.effective_protocol(),
                tc.effective_media_security_mode(),
                hex::encode(pubs.x25519_pub),
                hex::encode(pubs.mlkem768_pub_hash),
            );
            let mut disc = self.discovery.lock().await;
            disc.announce_mdns(&beacon, &advertised_ip);
            let broadcast_target: SocketAddr = format!("255.255.255.255:{DEFAULT_UDP_BEACON_PORT}")
                .parse()
                .expect("valid broadcast addr");
            let _ = disc
                .start_udp_broadcaster(beacon.clone(), broadcast_target, Duration::from_secs(2))
                .await;
            drop(disc);

            // Best-effort immediate unicast beacon directly to paired PCs so they auto-connect
            // even on Wi-Fi networks that drop or delay UDP broadcast packets.
            let paired_ips: Vec<String> = self
                .crypto
                .lock()
                .await
                .trusted_peers()
                .into_iter()
                .map(|p| p.host_ip)
                .filter(|ip| !ip.trim().is_empty())
                .collect();
            if !paired_ips.is_empty() {
                if let Ok(payload) = serde_json::to_vec(&beacon) {
                    if let Ok(sock) = tokio::net::UdpSocket::bind("0.0.0.0:0").await {
                        for ip in paired_ips {
                            if let Ok(target) =
                                format!("{ip}:{DEFAULT_UDP_BEACON_PORT}").parse::<SocketAddr>()
                            {
                                let _ = sock.send_to(&payload, target).await;
                            }
                        }
                    }
                }
            }

            *self.control_server.lock().await = Some(ctrl);
            *self.server_transport.lock().await = Some(transport);
            self.server_running.store(true, Ordering::Relaxed);
            self.ensure_telemetry_loop().await;

            Ok(active_uri)
        })
    }

    pub fn stop_mobile_server(&self) {
        self.block_on(self.stop_mobile_server_inner());
    }

    async fn stop_mobile_server_inner(&self) {
        self.server_running.store(false, Ordering::Relaxed);
        if let Some(mut t) = self.server_transport.lock().await.take() {
            let _ = t.shutdown().await;
        }
        if let Some(mut c) = self.control_server.lock().await.take() {
            c.shutdown().await;
        }
        self.discovery.lock().await.shutdown().await;
    }

    pub fn update_server_config(&self, config: FfiStreamConfig) -> Result<String, String> {
        self.block_on(async {
            self.mic_enabled
                .store(config.mic_enabled, Ordering::Relaxed);
            self.audio_only.store(config.audio_only, Ordering::Relaxed);
            let ip = get_local_lan_ips()
                .into_iter()
                .next()
                .unwrap_or_else(|| "127.0.0.1".to_string());
            let tc = config.to_transport_config(&ip);
            *self.audio_config.write().await = tc.audio_config.clone();
            *self.opus_encoder.lock().await = None;
            *self.server_config.write().await = Some(config);
            let guard = self.control_server.lock().await;
            if let Some(ctrl) = guard.as_ref() {
                ctrl.update_config(tc.clone()).await;
            }
            Ok(build_active_uri(&tc))
        })
    }

    pub fn take_pending_capture_config(&self) -> Option<(u32, u32, u32)> {
        self.pending_capture_config
            .lock()
            .ok()
            .and_then(|mut g| g.take())
    }

    pub fn remote_configure_benchmark(
        &self,
        ip: &str,
        control_port: u16,
        req: koestream_transport::BenchmarkConfigRequest,
    ) -> Result<(), String> {
        self.block_on(async {
            let addr: SocketAddr = format!("{ip}:{control_port}")
                .parse()
                .map_err(|e| format!("invalid endpoint: {e}"))?;
            let client = ControlClient::new(addr, None);
            let session = {
                let crypto = self.crypto.lock().await;
                client
                    .connect_pqc(&crypto)
                    .await
                    .map_err(|e| e.to_string())?
            };
            client
                .configure_benchmark(&session.session_token, &req)
                .await
                .map_err(|e| e.to_string())
        })
    }

    async fn apply_remote_benchmark_config(
        self: &Arc<Self>,
        req: koestream_transport::BenchmarkConfigRequest,
    ) -> Result<(), String> {
        let current = self
            .server_config
            .read()
            .await
            .clone()
            .ok_or_else(|| "mobile server is not running".to_string())?;

        let next = if req.restore {
            let Some(saved) = self.saved_pre_bench_config.lock().await.take() else {
                return Ok(());
            };
            if let Ok(mut slot) = self.pending_capture_config.lock() {
                *slot = Some((saved.width, saved.height, saved.fps));
            }
            saved
        } else {
            {
                let mut saved = self.saved_pre_bench_config.lock().await;
                if saved.is_none() {
                    *saved = Some(current.clone());
                }
            }
            let mut updated = current.clone();
            updated.protocol = match req.protocol.to_ascii_lowercase().as_str() {
                "rtsp" => crate::models::FfiStreamingProtocol::Rtsp,
                "srt" => crate::models::FfiStreamingProtocol::Srt,
                _ => crate::models::FfiStreamingProtocol::WebRtc,
            };
            updated.security_mode = if req.security_mode.eq_ignore_ascii_case("pqc") {
                crate::models::FfiSecurityMode::ZeroTrustPqc
            } else {
                crate::models::FfiSecurityMode::Open
            };
            updated.rtsp_transport = if req.rtsp_transport.eq_ignore_ascii_case("tcp") {
                crate::models::FfiRtspTransportMode::TcpInterleaved
            } else {
                crate::models::FfiRtspTransportMode::UdpUnicast
            };
            if req.width > 0 && req.height > 0 && req.fps > 0 {
                let changed = updated.width != req.width
                    || updated.height != req.height
                    || updated.fps != req.fps;
                updated.width = req.width;
                updated.height = req.height;
                updated.fps = req.fps;
                if changed {
                    if let Ok(mut slot) = self.pending_capture_config.lock() {
                        *slot = Some((req.width, req.height, req.fps));
                    }
                }
            }
            updated
        };

        let advertised_ip = get_local_lan_ips()
            .into_iter()
            .next()
            .unwrap_or_else(|| "127.0.0.1".to_string());
        let tc = next.to_transport_config(&advertised_ip);

        // Shut down ONLY the media transport; keep PqcControlServer on :8765 alive.
        if let Some(mut old) = self.server_transport.lock().await.take() {
            let _ = old.shutdown().await;
        }

        let ctrl_cert = {
            let guard = self.control_server.lock().await;
            guard.as_ref().map(|c| c.certificate())
        };

        let transport: Box<dyn MediaTransport> = match tc.effective_protocol() {
            StreamingProtocol::WebRtc => {
                let mut w = WebRtcTransport::new(tc.clone());
                w.start_server().await.map_err(|e| e.to_string())?;
                if tc.effective_media_security_mode() == SecurityMode::ZeroTrustPqc {
                    if let Some(handler) = w.pqc_offer_handler() {
                        if let Some(ctrl) = self.control_server.lock().await.as_ref() {
                            ctrl.set_webrtc_offer_handler(handler).await;
                        }
                    }
                }
                Box::new(w)
            }
            StreamingProtocol::Rtsp => {
                let mut r = RtspTransport::new(tc.clone(), self.sessions.clone());
                if let Some(cert) = ctrl_cert {
                    r = r.with_certificate(cert);
                }
                r.start_server().await.map_err(|e| e.to_string())?;
                Box::new(r)
            }
            StreamingProtocol::Srt => {
                let mut s = SrtTransport::new(tc.clone(), self.sessions.clone());
                s.start_server().await.map_err(|e| e.to_string())?;
                Box::new(s)
            }
        };

        *self.server_transport.lock().await = Some(transport);
        *self.server_config.write().await = Some(next);
        if let Some(ctrl) = self.control_server.lock().await.as_ref() {
            ctrl.update_config(tc).await;
        }
        Ok(())
    }

    pub fn pair_with_remote_pc(&self, qr_uri: &str) -> Result<FfiTrustedPeer, String> {
        self.block_on(async {
            let payload = QrPairingPayload::parse_qr_uri(qr_uri).map_err(|e| e.to_string())?;
            let candidates = {
                let ordered = prioritize_lan_ips(payload.local_ips.clone());
                if ordered.is_empty() {
                    vec!["127.0.0.1".to_string()]
                } else {
                    ordered
                }
            };
            let name = self.display_name.read().await.clone();
            let mut last_err = String::from("no reachable PC address");

            for host_ip in &candidates {
                let addr: SocketAddr = match format!("{host_ip}:{}", payload.signaling_port).parse()
                {
                    Ok(a) => a,
                    Err(e) => {
                        last_err = format!("invalid PC address {host_ip}: {e}");
                        continue;
                    }
                };
                let client = ControlClient::new(addr, None);
                let mut crypto = self.crypto.lock().await;
                let res = tokio::time::timeout(
                    Duration::from_secs(3),
                    client.pair_with_otp(
                        &mut crypto,
                        &name,
                        &payload.otp_token,
                        payload.signaling_port,
                    ),
                )
                .await;
                match res {
                    Ok(Ok(_)) => {
                        let peer = crypto
                            .trusted_peers()
                            .into_iter()
                            .find(|p| p.peer_id == payload.peer_id)
                            .ok_or_else(|| "paired peer missing".to_string())?;
                        return Ok(FfiTrustedPeer {
                            peer_id: peer.peer_id,
                            computer_name: peer.computer_name,
                            fingerprint: peer.fingerprint,
                            paired_at_iso: peer.paired_at_iso,
                            host_ip: host_ip.clone(),
                            signaling_port: peer.signaling_port,
                        });
                    }
                    Ok(Err(e)) => {
                        last_err = e.to_string();
                    }
                    Err(_) => {
                        last_err = format!("timeout connecting to {addr}");
                    }
                }
            }

            Err(format!(
                "Could not reach PC at {:?}:{}: {last_err}",
                candidates, payload.signaling_port
            ))
        })
    }

    pub fn start_discovery(&self, beacon_port: u16) -> Result<(), String> {
        self.block_on(async {
            let mut disc = self.discovery.lock().await;
            disc.start_mdns_browser();
            let bind_addr: SocketAddr = format!("0.0.0.0:{beacon_port}")
                .parse()
                .map_err(|e| format!("invalid beacon port: {e}"))?;
            let _ = disc.start_udp_listener(bind_addr).await;
            disc.start_stale_sweeper(Duration::from_secs(6));
            let mut rx = disc.subscribe();
            let tx = self.devices_tx.clone();
            self.tokio_rt.spawn(async move {
                while rx.changed().await.is_ok() {
                    let list = rx
                        .borrow()
                        .iter()
                        .cloned()
                        .map(FfiDiscoveredDevice::from)
                        .collect();
                    let _ = tx.send(list);
                }
            });
            Ok(())
        })
    }

    pub fn stop_discovery(&self) {
        self.block_on(async {
            self.discovery.lock().await.shutdown().await;
        });
    }

    pub fn scan_network(&self, control_port: u16) -> Vec<FfiDiscoveredDevice> {
        self.block_on(async {
            self.discovery
                .lock()
                .await
                .scan_subnets(control_port)
                .await
                .into_iter()
                .map(FfiDiscoveredDevice::from)
                .collect()
        })
    }

    pub fn list_discovered_devices(&self) -> Vec<FfiDiscoveredDevice> {
        self.block_on(async {
            self.discovery
                .lock()
                .await
                .snapshot()
                .await
                .into_iter()
                .map(FfiDiscoveredDevice::from)
                .collect()
        })
    }

    pub fn list_usb_adb_devices(&self) -> Result<Vec<FfiAdbDevice>, String> {
        self.block_on(async {
            self.adb
                .list_devices()
                .await
                .map(|list| list.into_iter().map(FfiAdbDevice::from).collect())
                .map_err(|e| e.to_string())
        })
    }

    pub fn enable_usb_adb_tunnel(
        &self,
        serial: Option<String>,
        control_port: u16,
        rtsp_port: u16,
        reverse_signaling_port: u16,
    ) -> Result<(), String> {
        self.block_on(async {
            self.adb
                .enable_tunnel(
                    serial.as_deref(),
                    control_port,
                    rtsp_port,
                    reverse_signaling_port,
                )
                .await
                .map_err(|e| e.to_string())
        })
    }

    pub fn connect_to_device(
        self: &Arc<Self>,
        ip: String,
        control_port: u16,
        otp_token: Option<String>,
        is_usb: bool,
        require_pqc_over_usb: bool,
    ) -> Result<String, String> {
        self.block_on(async {
            self.disconnect_device_inner().await;

            let addr: SocketAddr = format!("{ip}:{control_port}")
                .parse()
                .map_err(|e| format!("invalid endpoint '{ip}:{control_port}': {e}"))?;
            let ctrl_cli = ControlClient::new(addr, None);
            let info = ctrl_cli.fetch_info().await.map_err(|e| e.to_string())?;

            let session = if is_usb && !require_pqc_over_usb {
                let peer_id = self.crypto.lock().await.peer_id().to_string();
                ctrl_cli
                    .connect_usb_open(&peer_id)
                    .await
                    .map_err(|e| e.to_string())?
            } else {
                let is_trusted = self.crypto.lock().await.is_peer_trusted(&info.peer_id);
                if is_trusted {
                    let crypto = self.crypto.lock().await;
                    ctrl_cli
                        .connect_pqc(&crypto)
                        .await
                        .map_err(|e| e.to_string())?
                } else if let Some(otp) = otp_token.as_deref().filter(|s| !s.trim().is_empty()) {
                    let name = self.display_name.read().await.clone();
                    let mut crypto = self.crypto.lock().await;
                    ctrl_cli
                        .pair_with_otp(&mut crypto, &name, otp.trim(), 8767)
                        .await
                        .map_err(|e| e.to_string())?;
                    ctrl_cli
                        .connect_pqc(&crypto)
                        .await
                        .map_err(|e| e.to_string())?
                } else if info.security_mode == koestream_crypto::SecurityMode::Open {
                    // Open-mode A/V connects without prior pairing; file/clipboard stay PQC-only.
                    let peer_id = self.crypto.lock().await.peer_id().to_string();
                    ctrl_cli
                        .connect_open(&peer_id)
                        .await
                        .map_err(|e| e.to_string())?
                } else {
                    return Err("pairing required: provide 6-digit PIN or scan QR".to_string());
                }
            };

            let mut tc = koestream_transport::TransportConfig {
                bind_ip: "0.0.0.0".to_string(),
                advertised_ip: ip.clone(),
                protocol: session.protocol,
                security_mode: session.security_mode,
                control_port,
                is_usb_session: is_usb,
                require_pqc_over_usb,
                ..Default::default()
            };
            tc.rtsp.port = session.rtsp_port;
            tc.srt.port = session.srt_port;
            tc.webrtc.whep_http_port = session.whep_port;

            let mut transport: Box<dyn MediaTransport> = match session.protocol {
                StreamingProtocol::WebRtc => Box::new(WebRtcTransport::new(tc)),
                StreamingProtocol::Rtsp => Box::new(RtspTransport::new(tc, self.sessions.clone())),
                StreamingProtocol::Srt => Box::new(SrtTransport::new(tc, self.sessions.clone())),
            };

            let uri = session.media_uri.clone();
            transport
                .connect_client(&uri, Some(session.clone()))
                .await
                .map_err(|e| e.to_string())?;

            if let Some(rx) = transport.take_media_receiver() {
                let pump = self.spawn_client_media_pump(rx);
                *self.client_pump_task.lock().await = Some(pump);
            }

            let control_key = session.session_keys.as_ref().map(|k| k.control_key);
            *self.connected_peer.write().await = Some(ConnectedPeerState {
                ip,
                control_port,
                session_token: session.session_token,
                control_key,
                cert_sha256: session.cert_sha256,
                active_uri: uri.clone(),
                cipher_suite: session.cipher_suite,
                peer_app_version: info.app_version,
                peer_capabilities: info.capabilities,
            });
            *self.client_transport.lock().await = Some(transport);
            self.ensure_telemetry_loop().await;

            Ok(uri)
        })
    }

    pub fn disconnect_device(&self) {
        self.block_on(self.disconnect_device_inner());
    }

    async fn disconnect_device_inner(&self) {
        if let Some(task) = self.client_pump_task.lock().await.take() {
            task.abort();
        }
        if let Some(mut t) = self.client_transport.lock().await.take() {
            let _ = t.shutdown().await;
        }
        *self.connected_peer.write().await = None;
        self.audio_vu_bits
            .store(0.0f32.to_bits(), Ordering::Relaxed);
        self.measured_rtt_bits
            .store(0.0f32.to_bits(), Ordering::Relaxed);
        self.measured_jitter_bits
            .store(0.0f32.to_bits(), Ordering::Relaxed);
        self.received_video_frames.store(0, Ordering::Relaxed);
    }

    pub fn set_preview_enabled(&self, enabled: bool) {
        self.preview_enabled.store(enabled, Ordering::Relaxed);
        self.preview_ring.set_enabled(enabled);
    }

    pub fn set_video_transforms(&self, rotation_quarters: i32, mirror: bool, freeze: bool) {
        self.rotation_quarters
            .store(rotation_quarters.rem_euclid(4), Ordering::Relaxed);
        self.mirror_horizontal.store(mirror, Ordering::Relaxed);
        self.freeze_video.store(freeze, Ordering::Relaxed);
    }

    pub fn set_audio_controls(&self, gain_pct: u32, muted: bool, monitor_on_speakers: bool) {
        self.audio_gain_pct
            .store(gain_pct.min(400), Ordering::Relaxed);
        self.audio_muted.store(muted, Ordering::Relaxed);
        self.audio_monitor_enabled
            .store(monitor_on_speakers, Ordering::Relaxed);
    }

    pub fn set_audio_output_index(&self, idx: i32) {
        self.selected_audio_output_idx.store(idx, Ordering::Relaxed);
    }

    pub fn load_stt_model(
        &self,
        engine_kind: &str,
        ort_lib_path: &str,
        model_dir: &str,
        threads: usize,
    ) -> Result<(), String> {
        #[cfg(any(target_os = "windows", target_os = "linux"))]
        {
            self.dictation.load_model(
                engine_kind,
                PathBuf::from(ort_lib_path),
                PathBuf::from(model_dir),
                threads,
            )
        }
        #[cfg(not(any(target_os = "windows", target_os = "linux")))]
        {
            let _ = (engine_kind, ort_lib_path, model_dir, threads);
            Err("local dictation is only supported on desktop platforms".to_string())
        }
    }

    pub fn unload_stt_model(&self) {
        #[cfg(any(target_os = "windows", target_os = "linux"))]
        self.dictation.unload_model();
    }

    pub fn set_stt_listening(&self, enabled: bool) -> Result<(), String> {
        #[cfg(any(target_os = "windows", target_os = "linux"))]
        {
            self.dictation.set_listening(enabled)
        }
        #[cfg(not(any(target_os = "windows", target_os = "linux")))]
        {
            let _ = enabled;
            Err("local dictation is only supported on desktop platforms".to_string())
        }
    }

    pub fn stt_state_bits(&self) -> u32 {
        #[cfg(any(target_os = "windows", target_os = "linux"))]
        {
            self.dictation.state_bits()
        }
        #[cfg(not(any(target_os = "windows", target_os = "linux")))]
        {
            0
        }
    }

    pub fn take_stt_transcript(&self) -> Option<String> {
        #[cfg(any(target_os = "windows", target_os = "linux"))]
        {
            self.dictation.take_transcript()
        }
        #[cfg(not(any(target_os = "windows", target_os = "linux")))]
        {
            None
        }
    }

    pub fn stt_last_error(&self) -> Option<String> {
        #[cfg(any(target_os = "windows", target_os = "linux"))]
        {
            self.dictation.last_error()
        }
        #[cfg(not(any(target_os = "windows", target_os = "linux")))]
        {
            None
        }
    }

    /// Returns a packed 64-bit status of the connected peer's app version and capabilities.
    /// Returns `0` when no peer is connected.
    pub fn peer_version_status_packed(&self) -> u64 {
        let peer = self.block_on(async { self.connected_peer.read().await.clone() });
        let Some(p) = peer else {
            return 0;
        };
        let mut flags: u16 = 0x01; // connected
        let local = koestream_transport::control::parse_semver_triple(env!("CARGO_PKG_VERSION"))
            .unwrap_or((1, 0, 0));
        let (maj, min, pat) =
            match koestream_transport::control::parse_semver_triple(&p.peer_app_version) {
                Some(v) => {
                    flags |= 0x02; // version_known
                    if v < local {
                        flags |= 0x04; // peer_is_older
                    } else if v > local {
                        flags |= 0x08; // peer_is_newer
                    }
                    v
                }
                None => {
                    flags |= 0x04; // legacy peer without app_version is older
                    (0, 0, 0)
                }
            };
        if p.peer_capabilities.iter().any(|c| c == "stream_v1") {
            flags |= 0x10;
        }
        if p.peer_capabilities.iter().any(|c| c == "universal_qr") {
            flags |= 0x20;
        }
        ((maj as u64) << 48) | ((min as u64) << 32) | ((pat as u64) << 16) | (flags as u64)
    }

    pub fn virtual_driver_status(&self) -> FfiVirtualDriverStatus {
        #[cfg(target_os = "windows")]
        let outputs: Vec<FfiAudioOutputDevice> =
            koestream_media::platform::windows::WindowsAudioOutput::list_outputs()
                .unwrap_or_default()
                .into_iter()
                .map(|d| FfiAudioOutputDevice {
                    id: d.id,
                    name: d.name,
                })
                .collect();
        #[cfg(target_os = "linux")]
        let outputs: Vec<FfiAudioOutputDevice> = LinuxPulseAudioOutput::list_outputs()
            .unwrap_or_default()
            .into_iter()
            .map(|d| FfiAudioOutputDevice {
                id: d.id,
                name: d.name,
            })
            .collect();
        #[cfg(not(any(target_os = "windows", target_os = "linux")))]
        let outputs: Vec<FfiAudioOutputDevice> = Vec::new();

        #[cfg(target_os = "windows")]
        let (vcam_available, vcam_backend_name) = (
            is_windows_vcam_registered(),
            "KoeStream Virtual Camera (DirectShow)".to_string(),
        );
        #[cfg(target_os = "linux")]
        let (vcam_available, vcam_backend_name) = {
            let discovered = LinuxV4l2VirtualCamera::discover_v4l2loopback_device();
            let path_label = discovered
                .as_ref()
                .map(|p| p.display().to_string())
                .unwrap_or_else(|| "/dev/video2".to_string());
            (
                discovered.is_some(),
                format!("Linux v4l2loopback ({path_label})"),
            )
        };
        #[cfg(not(any(target_os = "windows", target_os = "linux")))]
        let (vcam_available, vcam_backend_name) = (false, "None".to_string());

        let virtual_audio = find_best_virtual_audio_output(&outputs);

        FfiVirtualDriverStatus {
            vcam_available,
            vcam_backend_name,
            virtual_audio_available: virtual_audio.is_some(),
            virtual_audio_device_name: virtual_audio.map(|o| o.name.clone()).unwrap_or_default(),
            audio_outputs: outputs,
        }
    }

    pub fn restart_virtual_camera(&self) -> Result<(), String> {
        #[cfg(target_os = "windows")]
        {
            let mut vcam = WindowsVirtualCamera;
            vcam.close();
            vcam.open(1920, 1080, 30, VirtualCameraBackend::DirectShowFilter)
                .map_err(|e| e.to_string())?;
        }
        #[cfg(target_os = "linux")]
        {
            let mut vcam = LinuxV4l2VirtualCamera::default_device();
            vcam.close();
            vcam.open(1920, 1080, 30, VirtualCameraBackend::V4l2Loopback)
                .map_err(|e| e.to_string())?;
        }
        Ok(())
    }

    async fn resolve_pqc_file_client(&self) -> Result<(FileTransferClient, String), String> {
        let my_id = self.crypto.lock().await.peer_id().to_string();
        let my_name = self.display_name.read().await.clone();

        // 1. Prefer the active connected peer (Desktop client -> Mobile server).
        if let Some(peer) = self.connected_peer.read().await.clone() {
            let addr: SocketAddr = format!("{}:{}", peer.ip, peer.control_port)
                .parse()
                .map_err(|e| format!("invalid peer addr: {e}"))?;
            let ctrl = ControlClient::new(addr, peer.cert_sha256);

            if let Some(control_key) = peer.control_key {
                return Ok((
                    FileTransferClient::new(ctrl, peer.session_token, control_key, my_id, my_name),
                    peer.ip,
                ));
            }

            // Connected in Open mode (USB or Wi-Fi): try upgrading control channel to PQC if paired.
            let upgrade = {
                let crypto = self.crypto.lock().await;
                tokio::time::timeout(Duration::from_secs(3), ctrl.connect_pqc(&crypto)).await
            };
            if let Ok(Ok(session)) = upgrade {
                if let Some(keys) = session.session_keys {
                    let control_key = keys.control_key;
                    let new_token = session.session_token.clone();
                    if let Some(active) = self.connected_peer.write().await.as_mut() {
                        active.session_token = new_token.clone();
                        active.control_key = Some(control_key);
                    }
                    return Ok((
                        FileTransferClient::new(ctrl, new_token, control_key, my_id, my_name),
                        peer.ip,
                    ));
                }
            }
            return Err(
                "Pairing required: pair devices first to send encrypted files or clipboard"
                    .to_string(),
            );
        }

        // 2. Fallback for Mobile -> PC (or Desktop with paired peer when A/V is idle).
        #[cfg_attr(not(target_os = "android"), allow(unused_mut))]
        let mut candidates: Vec<(String, u16, String)> = self
            .crypto
            .lock()
            .await
            .trusted_peers()
            .into_iter()
            .filter(|p| !p.host_ip.trim().is_empty())
            .map(|p| {
                let port = if p.signaling_port > 0 {
                    p.signaling_port
                } else {
                    8767
                };
                (p.host_ip, port, p.computer_name)
            })
            .collect();

        #[cfg(target_os = "android")]
        if !candidates.iter().any(|(ip, _, _)| ip == "127.0.0.1") {
            candidates.push(("127.0.0.1".to_string(), 8767, "USB PC".to_string()));
        }

        if candidates.is_empty() {
            return Err(
                "No paired device found. Pair a device first to send encrypted files or clipboard."
                    .to_string(),
            );
        }

        let mut last_err = String::from("could not reach any paired device");
        for (ip, port, label) in candidates {
            let addr: SocketAddr = match format!("{ip}:{port}").parse() {
                Ok(a) => a,
                Err(e) => {
                    last_err = format!("invalid peer addr {ip}:{port}: {e}");
                    continue;
                }
            };
            let ctrl = ControlClient::new(addr, None);
            let res = {
                let crypto = self.crypto.lock().await;
                tokio::time::timeout(Duration::from_secs(3), ctrl.connect_pqc(&crypto)).await
            };
            match res {
                Ok(Ok(session)) => {
                    if let Some(keys) = session.session_keys {
                        return Ok((
                            FileTransferClient::new(
                                ctrl,
                                session.session_token,
                                keys.control_key,
                                my_id,
                                my_name,
                            ),
                            label,
                        ));
                    }
                    last_err = "peer returned unencrypted session".to_string();
                }
                Ok(Err(e)) => {
                    last_err = e.to_string();
                }
                Err(_) => {
                    last_err = format!("timeout connecting to {addr}");
                }
            }
        }

        Err(format!("No reachable paired device found: {last_err}"))
    }

    pub fn send_files_to_peer(&self, file_paths: Vec<String>) -> Result<u32, String> {
        self.block_on(async {
            let (ft_cli, peer_label) = self.resolve_pqc_file_client().await?;

            let mut entries: Vec<(PathBuf, String)> = Vec::new();
            for path_str in &file_paths {
                let path = PathBuf::from(path_str);
                collect_files_recursive(&path, &path, &mut entries);
            }
            if entries.is_empty() {
                return Err("no readable files selected".to_string());
            }

            self.transfer_cancel.store(false, Ordering::Relaxed);
            let total_files = entries.len() as u32;
            let mut sent = 0u32;
            let mut last_name = String::new();
            let mut last_total = 0u64;
            for (idx, (path, rel_name)) in entries.into_iter().enumerate() {
                let total_bytes = std::fs::metadata(&path).map(|m| m.len()).unwrap_or(0);
                last_name = rel_name.clone();
                last_total = total_bytes;
                let tx = self.transfer_tx.clone();
                let peer_name = peer_label.clone();
                let file_name = rel_name.clone();
                let file_idx = idx as u32 + 1;
                let _ = tx.send(Some(FfiTransferProgress {
                    transfer_id: format!("tx-{idx}"),
                    direction: "sending".to_string(),
                    peer_name: peer_name.clone(),
                    current_file_name: file_name.clone(),
                    current_file_index: file_idx,
                    total_files_count: total_files,
                    transferred_bytes: 0,
                    total_bytes,
                    speed_bytes_per_sec: 0.0,
                    state: "awaiting_confirmation".to_string(),
                    saved_file_path: None,
                    error_message: None,
                }));
                if let Err(e) = ft_cli
                    .send_file_in_batch_with_progress(
                        &path,
                        &rel_name,
                        idx + 1,
                        total_files as usize,
                        Some(&self.transfer_cancel),
                        |sent_bytes, total, speed_bps| {
                            let _ = tx.send(Some(FfiTransferProgress {
                                transfer_id: format!("tx-{idx}"),
                                direction: "sending".to_string(),
                                peer_name: peer_name.clone(),
                                current_file_name: file_name.clone(),
                                current_file_index: file_idx,
                                total_files_count: total_files,
                                transferred_bytes: sent_bytes,
                                total_bytes: total,
                                speed_bytes_per_sec: speed_bps,
                                state: "in_progress".to_string(),
                                saved_file_path: None,
                                error_message: None,
                            }));
                        },
                    )
                    .await
                {
                    let _ = self.transfer_tx.send(None);
                    return Err(e.to_string());
                }
                sent += 1;
            }
            let _ = self.transfer_tx.send(Some(FfiTransferProgress {
                transfer_id: "tx-done".to_string(),
                direction: "sending".to_string(),
                peer_name: peer_label,
                current_file_name: last_name,
                current_file_index: total_files,
                total_files_count: total_files,
                transferred_bytes: last_total,
                total_bytes: last_total,
                speed_bytes_per_sec: 0.0,
                state: "completed".to_string(),
                saved_file_path: None,
                error_message: None,
            }));
            Ok(sent)
        })
    }

    pub fn send_clipboard_to_peer(&self, text: String) -> Result<(), String> {
        self.block_on(async {
            let (ft_cli, _) = self.resolve_pqc_file_client().await?;
            ft_cli
                .send_clipboard(&text)
                .await
                .map_err(|e| e.to_string())
        })
    }

    pub fn cancel_active_transfer(&self) {
        self.transfer_cancel.store(true, Ordering::Relaxed);
        let pending = self.pending_confirmations.clone();
        let tx = self.transfer_tx.clone();
        self.tokio_rt.spawn(async move {
            let mut map = pending.lock().await;
            for (_, sender) in map.drain() {
                let _ = sender.send(false);
            }
            let _ = tx.send(None);
        });
    }

    pub fn subscribe_telemetry(&self) -> broadcast::Receiver<FfiStreamTelemetry> {
        self.telemetry_tx.subscribe()
    }

    pub fn subscribe_preview_frames(&self) -> broadcast::Receiver<FfiPreviewFrame> {
        self.preview_tx.subscribe()
    }

    pub fn subscribe_discovered_devices(&self) -> broadcast::Receiver<Vec<FfiDiscoveredDevice>> {
        self.devices_tx.subscribe()
    }

    pub fn subscribe_transfer_progress(&self) -> broadcast::Receiver<Option<FfiTransferProgress>> {
        self.transfer_tx.subscribe()
    }

    pub fn subscribe_clipboard_notices(&self) -> broadcast::Receiver<FfiClipboardNotice> {
        self.clipboard_tx.subscribe()
    }

    fn spawn_file_receiver_forwarders(&self, receiver: Arc<FileTransferReceiver>) {
        let mut prog_rx = receiver.subscribe_progress();
        let prog_tx = self.transfer_tx.clone();
        self.tokio_rt.spawn(async move {
            while prog_rx.changed().await.is_ok() {
                let maybe = prog_rx.borrow().clone().map(|p| {
                    let state = match p.state {
                        koestream_transport::TransferState::Idle => "idle",
                        koestream_transport::TransferState::AwaitingConfirmation => {
                            "awaiting_confirmation"
                        }
                        koestream_transport::TransferState::InProgress => "in_progress",
                        koestream_transport::TransferState::Completed => "completed",
                        koestream_transport::TransferState::Cancelled => "cancelled",
                        koestream_transport::TransferState::Error => "error",
                    };
                    FfiTransferProgress {
                        transfer_id: p.transfer_id,
                        direction: format!("{:?}", p.direction).to_ascii_lowercase(),
                        peer_name: p.peer_name,
                        current_file_name: p.current_file_name,
                        current_file_index: p.current_file_index as u32,
                        total_files_count: p.total_files_count as u32,
                        transferred_bytes: p.transferred_bytes,
                        total_bytes: p.total_bytes,
                        speed_bytes_per_sec: p.speed_bytes_per_sec,
                        state: state.to_string(),
                        saved_file_path: p.saved_file_path,
                        error_message: p.error_message,
                    }
                });
                let _ = prog_tx.send(maybe);
            }
        });

        let mut cb_rx = receiver.subscribe_clipboard();
        let cb_tx = self.clipboard_tx.clone();
        self.tokio_rt.spawn(async move {
            while let Ok(notice) = cb_rx.recv().await {
                let _ = cb_tx.send(FfiClipboardNotice {
                    peer_id: notice.peer_id,
                    peer_name: notice.peer_name,
                    text: notice.text,
                });
            }
        });
    }

    fn spawn_client_media_pump(
        &self,
        mut rx: tokio::sync::mpsc::Receiver<ReceivedMedia>,
    ) -> JoinHandle<()> {
        let preview_enabled = self.preview_enabled.clone();
        let preview_ring = self.preview_ring.clone();
        let preview_tx = self.preview_tx.clone();
        let rotation_quarters = self.rotation_quarters.clone();
        let mirror_horizontal = self.mirror_horizontal.clone();
        let freeze_video = self.freeze_video.clone();
        let audio_gain_pct = self.audio_gain_pct.clone();
        let audio_muted = self.audio_muted.clone();
        let audio_monitor_enabled = self.audio_monitor_enabled.clone();
        let selected_audio_output_idx = self.selected_audio_output_idx.clone();
        let audio_vu_bits = self.audio_vu_bits.clone();
        let measured_rtt_bits = self.measured_rtt_bits.clone();
        let measured_jitter_bits = self.measured_jitter_bits.clone();
        let received_video_frames = self.received_video_frames.clone();
        let connected_peer = self.connected_peer.clone();
        let client_transport = self.client_transport.clone();
        #[cfg(any(target_os = "windows", target_os = "linux"))]
        let dictation = self.dictation.clone();

        self.tokio_rt.spawn(async move {
            let mut opus_dec: Option<OpusDecoderWrapper> = None;
            let mut last_video_arrival: Option<std::time::Instant> = None;
            let mut last_video_pts_us: Option<i64> = None;
            let mut last_audio_arrival: Option<std::time::Instant> = None;
            let mut last_audio_pts_us: Option<i64> = None;
            let mut jitter_ms: f64 = 0.0;

            #[cfg(target_os = "windows")]
            let mut win_vcam = {
                let mut v = WindowsVirtualCamera;
                let _ = v.open(1920, 1080, 30, VirtualCameraBackend::DirectShowFilter);
                v
            };
            #[cfg(target_os = "windows")]
            let mut vdec = WindowsVideoDecoder::new(Some(preview_ring.clone()));
            #[cfg(target_os = "windows")]
            let mut vdec_state: Option<(koestream_media::VideoCodec, u32, u32)> = None;
            #[cfg(target_os = "windows")]
            let mut audio_out = WindowsAudioOutput;
            #[cfg(target_os = "windows")]
            let mut audio_state: Option<(u32, u8, bool, i32)> = None;
            #[cfg(target_os = "windows")]
            let mut audio_out_open = false;

            #[cfg(target_os = "linux")]
            let mut lin_vdec = LinuxVideoDecoder::with_sinks(
                Some(preview_ring.clone()),
                LinuxV4l2VirtualCamera::discover_v4l2loopback_device(),
            );
            #[cfg(target_os = "linux")]
            let mut lin_vdec_state: Option<(koestream_media::VideoCodec, u32, u32)> = None;
            #[cfg(target_os = "linux")]
            let mut lin_audio = LinuxPulseAudioOutput::default();
            #[cfg(target_os = "linux")]
            let mut lin_audio_state: Option<(u32, u8, bool, i32)> = None;
            #[cfg(target_os = "linux")]
            let mut lin_audio_open = false;

            while let Some(media) = rx.recv().await {
                match media {
                    ReceivedMedia::Audio(frame) => {
                        let now = std::time::Instant::now();
                        if last_video_arrival.is_none() {
                            if let (Some(prev_arr), Some(prev_pts)) =
                                (last_audio_arrival, last_audio_pts_us)
                            {
                                let arr_ms = now.duration_since(prev_arr).as_secs_f64() * 1000.0;
                                let pts_ms = (frame.pts_us - prev_pts) as f64 / 1000.0;
                                if pts_ms > 0.0 && pts_ms < 2000.0 && arr_ms < 2000.0 {
                                    let d = (arr_ms - pts_ms).abs();
                                    jitter_ms += (d - jitter_ms) / 16.0;
                                    measured_jitter_bits
                                        .store((jitter_ms as f32).to_bits(), Ordering::Relaxed);
                                }
                            }
                        }
                        last_audio_arrival = Some(now);
                        last_audio_pts_us = Some(frame.pts_us);

                        let pcm = match frame.codec {
                            AudioCodec::Opus => {
                                if opus_dec.is_none() {
                                    let cfg = AudioConfig {
                                        codec: AudioCodec::Opus,
                                        sample_rate: frame.sample_rate,
                                        channels: frame.channels,
                                        ..Default::default()
                                    };
                                    opus_dec = OpusDecoderWrapper::new(&cfg).ok();
                                }
                                if let Some(dec) = opus_dec.as_mut() {
                                    dec.decode(&frame.data, false).unwrap_or_default()
                                } else {
                                    Vec::new()
                                }
                            }
                            AudioCodec::Pcm48k => le_bytes_to_pcm_i16(&frame.data),
                        };
                        if !pcm.is_empty() {
                            let gain = if audio_muted.load(Ordering::Relaxed) {
                                0.0f32
                            } else {
                                audio_gain_pct.load(Ordering::Relaxed) as f32 / 100.0
                            };
                            #[cfg(target_os = "windows")]
                            {
                                let monitor = audio_monitor_enabled.load(Ordering::Relaxed);
                                let selected_idx =
                                    selected_audio_output_idx.load(Ordering::Relaxed);
                                let desired =
                                    (frame.sample_rate, frame.channels, monitor, selected_idx);
                                if audio_state != Some(desired) {
                                    audio_out.close();
                                    audio_out_open = false;
                                    let target_id = if monitor {
                                        Some("default_physical".to_string())
                                    } else {
                                        let outputs: Vec<FfiAudioOutputDevice> =
                                            WindowsAudioOutput::list_outputs()
                                                .unwrap_or_default()
                                                .into_iter()
                                                .map(|d| FfiAudioOutputDevice {
                                                    id: d.id,
                                                    name: d.name,
                                                })
                                                .collect();
                                        if selected_idx >= 0 {
                                            outputs
                                                .get(selected_idx as usize)
                                                .or_else(|| {
                                                    find_best_virtual_audio_output(&outputs)
                                                })
                                                .map(|o| o.id.clone())
                                        } else {
                                            find_best_virtual_audio_output(&outputs)
                                                .map(|o| o.id.clone())
                                                .or_else(|| Some("virtual_auto".to_string()))
                                        }
                                    };
                                    if let Some(id) = target_id {
                                        match audio_out.open(&id, frame.sample_rate, frame.channels)
                                        {
                                            Ok(()) => {
                                                audio_out_open = true;
                                            }
                                            Err(e) => {
                                                warn!("WASAPI audio_out.open({id}) failed: {e}");
                                            }
                                        }
                                    }
                                    audio_state = Some(desired);
                                }
                                if audio_out_open {
                                    let _ = audio_out.push_pcm(&pcm, gain as f64);
                                }
                            }
                            #[cfg(target_os = "linux")]
                            {
                                let monitor = audio_monitor_enabled.load(Ordering::Relaxed);
                                let selected_idx =
                                    selected_audio_output_idx.load(Ordering::Relaxed);
                                let desired =
                                    (frame.sample_rate, frame.channels, monitor, selected_idx);
                                if lin_audio_state != Some(desired) {
                                    lin_audio.close();
                                    lin_audio_open = false;
                                    let target_id = if monitor {
                                        Some("default_physical".to_string())
                                    } else {
                                        let outputs: Vec<FfiAudioOutputDevice> =
                                            LinuxPulseAudioOutput::list_outputs()
                                                .unwrap_or_default()
                                                .into_iter()
                                                .map(|d| FfiAudioOutputDevice {
                                                    id: d.id,
                                                    name: d.name,
                                                })
                                                .collect();
                                        if selected_idx >= 0 {
                                            outputs
                                                .get(selected_idx as usize)
                                                .or_else(|| {
                                                    find_best_virtual_audio_output(&outputs)
                                                })
                                                .map(|o| o.id.clone())
                                        } else {
                                            find_best_virtual_audio_output(&outputs)
                                                .map(|o| o.id.clone())
                                                .or_else(|| Some("virtual_auto".to_string()))
                                        }
                                    };
                                    if let Some(id) = target_id {
                                        match lin_audio.open(&id, frame.sample_rate, frame.channels)
                                        {
                                            Ok(()) => {
                                                lin_audio_open = true;
                                            }
                                            Err(e) => {
                                                warn!(
                                                    "PulseAudio lin_audio.open({id}) failed: {e}"
                                                );
                                            }
                                        }
                                    }
                                    lin_audio_state = Some(desired);
                                }
                                if lin_audio_open {
                                    let _ = lin_audio.push_pcm(&pcm, gain as f64);
                                }
                            }
                            #[cfg(not(any(target_os = "windows", target_os = "linux")))]
                            {
                                let _ = &audio_monitor_enabled;
                                let _ = &selected_audio_output_idx;
                            }
                            #[cfg(any(target_os = "windows", target_os = "linux"))]
                            dictation.push_phone_audio(
                                &pcm,
                                frame.sample_rate,
                                frame.channels,
                                gain,
                            );
                            let rms = (compute_vu_rms(&pcm) * gain).clamp(0.0, 1.0);
                            audio_vu_bits.store(rms.to_bits(), Ordering::Relaxed);
                        }
                    }
                    ReceivedMedia::Video(vframe) => {
                        received_video_frames.fetch_add(1, Ordering::Relaxed);
                        let now = std::time::Instant::now();
                        if let (Some(prev_arr), Some(prev_pts)) =
                            (last_video_arrival, last_video_pts_us)
                        {
                            let arr_ms = now.duration_since(prev_arr).as_secs_f64() * 1000.0;
                            let pts_ms = (vframe.pts_us - prev_pts) as f64 / 1000.0;
                            if pts_ms > 0.0 && pts_ms < 2000.0 && arr_ms < 2000.0 {
                                let d = (arr_ms - pts_ms).abs();
                                jitter_ms += (d - jitter_ms) / 16.0;
                                measured_jitter_bits
                                    .store((jitter_ms as f32).to_bits(), Ordering::Relaxed);
                            }
                        }
                        last_video_arrival = Some(now);
                        last_video_pts_us = Some(vframe.pts_us);

                        if freeze_video.load(Ordering::Relaxed) {
                            continue;
                        }
                        #[cfg(target_os = "windows")]
                        {
                            let w = if vframe.width > 0 { vframe.width } else { 1280 };
                            let h = if vframe.height > 0 {
                                vframe.height
                            } else {
                                720
                            };
                            if vdec_state != Some((vframe.codec, w, h))
                                && vdec.init(vframe.codec, w, h, 30).is_ok()
                            {
                                vdec_state = Some((vframe.codec, w, h));
                                let _ =
                                    win_vcam.open(w, h, 30, VirtualCameraBackend::DirectShowFilter);
                            }
                            vdec.set_rotation(Rotation::from_quarter_turns(
                                rotation_quarters.load(Ordering::Relaxed),
                            ));
                            vdec.set_mirror(mirror_horizontal.load(Ordering::Relaxed));
                            let _ = vdec.decode_nalu(&vframe.data, vframe.pts_us, true);
                            if preview_enabled.load(Ordering::Relaxed) {
                                if let Some(frame) = preview_ring.take_latest() {
                                    let _ = preview_tx.send(FfiPreviewFrame {
                                        width: frame.width,
                                        height: frame.height,
                                        pts_us: vframe.pts_us,
                                        rgba_bytes: frame.rgba,
                                    });
                                }
                            }
                        }
                        #[cfg(target_os = "linux")]
                        {
                            let w = if vframe.width > 0 { vframe.width } else { 1280 };
                            let h = if vframe.height > 0 {
                                vframe.height
                            } else {
                                720
                            };
                            if lin_vdec_state != Some((vframe.codec, w, h))
                                && lin_vdec.init(vframe.codec, w, h, 30).is_ok()
                            {
                                lin_vdec_state = Some((vframe.codec, w, h));
                            }
                            lin_vdec.set_rotation(Rotation::from_quarter_turns(
                                rotation_quarters.load(Ordering::Relaxed),
                            ));
                            lin_vdec.set_mirror(mirror_horizontal.load(Ordering::Relaxed));
                            let _ = lin_vdec.decode_nalu(&vframe.data, vframe.pts_us, true);
                            if preview_enabled.load(Ordering::Relaxed) {
                                if let Some(frame) = preview_ring.take_latest() {
                                    let _ = preview_tx.send(FfiPreviewFrame {
                                        width: frame.width,
                                        height: frame.height,
                                        pts_us: vframe.pts_us,
                                        rgba_bytes: frame.rgba,
                                    });
                                }
                            }
                        }
                        #[cfg(not(any(target_os = "windows", target_os = "linux")))]
                        {
                            if !preview_enabled.load(Ordering::Relaxed) {
                                continue;
                            }
                            if let Some(frame) = preview_ring.take_latest() {
                                let rot = Rotation::from_quarter_turns(
                                    rotation_quarters.load(Ordering::Relaxed),
                                );
                                let mirror = mirror_horizontal.load(Ordering::Relaxed);
                                let mut out_rgba = vec![0u8; frame.rgba.len()];
                                if let Ok((out_w, out_h)) = transform_rgba(
                                    &frame.rgba,
                                    frame.width,
                                    frame.height,
                                    rot,
                                    mirror,
                                    &mut out_rgba,
                                ) {
                                    let _ = preview_tx.send(FfiPreviewFrame {
                                        width: out_w,
                                        height: out_h,
                                        pts_us: vframe.pts_us,
                                        rgba_bytes: out_rgba,
                                    });
                                }
                            }
                        }
                    }
                }
            }
            #[cfg(target_os = "windows")]
            {
                vdec.close();
                audio_out.close();
            }
            #[cfg(target_os = "linux")]
            {
                lin_vdec.close();
                lin_audio.close();
            }
            // Remote peer closed the media stream: clear connected state so UI disconnects immediately.
            *connected_peer.write().await = None;
            *client_transport.lock().await = None;
            audio_vu_bits.store(0.0f32.to_bits(), Ordering::Relaxed);
            measured_rtt_bits.store(0.0f32.to_bits(), Ordering::Relaxed);
            measured_jitter_bits.store(0.0f32.to_bits(), Ordering::Relaxed);
            debug!("client media pump exited");
        })
    }

    async fn ensure_telemetry_loop(self: &Arc<Self>) {
        let mut guard = self.telemetry_task.lock().await;
        if guard.is_some() {
            return;
        }
        let me = self.clone();
        *guard = Some(self.tokio_rt.spawn(async move {
            let mut ticker = tokio::time::interval(Duration::from_millis(250)); // 4 Hz
            let mut last_bytes: u64 = 0;
            let mut last_frames: u64 = 0;
            let mut frame_window = [0u64; 4];
            let mut frame_slot: usize = 0;
            let mut tick_count: u64 = 0;
            let probe_in_flight = Arc::new(AtomicBool::new(false));
            let consecutive_failures = Arc::new(AtomicU32::new(0));
            let mut cached_probe_client: Option<(String, u16, Option<[u8; 32]>, ControlClient)> =
                None;
            loop {
                ticker.tick().await;
                tick_count = tick_count.wrapping_add(1);
                let server_running = me.server_running.load(Ordering::Relaxed);
                let peer = me.connected_peer.read().await.clone();
                let connected = peer.is_some();

                if let Some(ref p) = peer {
                    let need_initial_rtt =
                        f32::from_bits(me.measured_rtt_bits.load(Ordering::Relaxed)) <= 0.0;
                    if (tick_count % 8 == 1 || need_initial_rtt)
                        && probe_in_flight
                            .compare_exchange(false, true, Ordering::SeqCst, Ordering::SeqCst)
                            .is_ok()
                    {
                        let ip = p.ip.clone();
                        let port = p.control_port;
                        let cert_sha256 = p.cert_sha256;
                        let probe_client = match cached_probe_client.as_ref() {
                            Some((c_ip, c_port, c_cert, cli))
                                if c_ip == &ip && *c_port == port && *c_cert == cert_sha256 =>
                            {
                                Some(cli.clone())
                            }
                            _ => format!("{ip}:{port}")
                                .parse::<SocketAddr>()
                                .ok()
                                .map(|addr| {
                                    let cli = ControlClient::new(addr, cert_sha256);
                                    cached_probe_client =
                                        Some((ip.clone(), port, cert_sha256, cli.clone()));
                                    cli
                                }),
                        };
                        let probe_flag = probe_in_flight.clone();
                        let fail_cnt = consecutive_failures.clone();
                        let me_probe = me.clone();
                        tokio::spawn(async move {
                            let ok_rtt = if let Some(ctrl) = probe_client {
                                let t0 = std::time::Instant::now();
                                match tokio::time::timeout(Duration::from_millis(1500), ctrl.ping())
                                    .await
                                {
                                    Ok(Ok(())) => {
                                        Some((t0.elapsed().as_secs_f64() * 1000.0).max(0.1))
                                    }
                                    Ok(Err(_)) => {
                                        // Fallback to /api/info for v1.0.0 peers without /api/ping.
                                        let t1 = std::time::Instant::now();
                                        match tokio::time::timeout(
                                            Duration::from_millis(1500),
                                            ctrl.fetch_info(),
                                        )
                                        .await
                                        {
                                            Ok(Ok(_)) => {
                                                Some((t1.elapsed().as_secs_f64() * 1000.0).max(0.1))
                                            }
                                            _ => None,
                                        }
                                    }
                                    Err(_) => None,
                                }
                            } else {
                                None
                            };
                            if let Some(rtt_ms) = ok_rtt {
                                fail_cnt.store(0, Ordering::Relaxed);
                                me_probe
                                    .measured_rtt_bits
                                    .store((rtt_ms as f32).to_bits(), Ordering::Relaxed);
                            } else {
                                let n = fail_cnt.fetch_add(1, Ordering::Relaxed) + 1;
                                if n >= 2 {
                                    fail_cnt.store(0, Ordering::Relaxed);
                                    me_probe.disconnect_device_inner().await;
                                }
                            }
                            probe_flag.store(false, Ordering::SeqCst);
                        });
                    }
                } else {
                    cached_probe_client = None;
                    consecutive_failures.store(0, Ordering::Relaxed);
                }

                let mut active_uri = String::new();
                let mut cipher_suite = String::new();
                let mut active_clients = 0u32;
                let mut rtt_ms = 0.0;
                let mut jitter_ms = 0.0;
                let mut packets_sent = 0u64;
                let mut packets_received = 0u64;
                let mut packets_lost = 0u64;
                let mut keyframe_requests = 0u64;
                let mut total_bytes = 0u64;

                if let Some(srv) = me.server_transport.lock().await.as_ref() {
                    let st = srv.stats();
                    active_uri = st.active_uri;
                    cipher_suite = st.cipher_suite;
                    active_clients = st.active_clients as u32;
                    packets_sent = st.packets_sent;
                    keyframe_requests = st.keyframe_requests;
                    total_bytes += st.bytes_sent;
                }
                if let Some(ctrl) = me.control_server.lock().await.as_ref() {
                    keyframe_requests =
                        keyframe_requests.saturating_add(ctrl.keyframe_signal_count());
                }
                if let Some(cli) = me.client_transport.lock().await.as_ref() {
                    let st = cli.stats();
                    if active_uri.is_empty() {
                        active_uri = st.active_uri;
                    }
                    if cipher_suite.is_empty() {
                        cipher_suite = st.cipher_suite;
                    }
                    rtt_ms = st.rtt_ms;
                    jitter_ms = st.jitter_ms;
                    packets_received = st.packets_received;
                    packets_lost = st.packets_lost;
                    total_bytes += st.bytes_received;
                }
                if rtt_ms <= 0.0 {
                    rtt_ms = f32::from_bits(me.measured_rtt_bits.load(Ordering::Relaxed)) as f64;
                }
                if jitter_ms <= 0.0 {
                    jitter_ms =
                        f32::from_bits(me.measured_jitter_bits.load(Ordering::Relaxed)) as f64;
                }
                if let Some(p) = peer {
                    if active_uri.is_empty() {
                        active_uri = p.active_uri;
                    }
                    if cipher_suite.is_empty() {
                        cipher_suite = p.cipher_suite;
                    }
                }

                let total_frames = me.received_video_frames.load(Ordering::Relaxed);
                let fps = if !connected || total_frames < last_frames {
                    frame_window = [0u64; 4];
                    last_frames = total_frames;
                    if !connected {
                        last_bytes = total_bytes;
                    }
                    0.0
                } else {
                    let delta_frames = total_frames.saturating_sub(last_frames);
                    last_frames = total_frames;
                    frame_window[frame_slot] = delta_frames;
                    frame_slot = (frame_slot + 1) % 4;
                    frame_window.iter().sum::<u64>() as f64
                };

                let delta_bytes = total_bytes.saturating_sub(last_bytes);
                last_bytes = total_bytes;
                let bitrate_kbps = (delta_bytes as f64 * 8.0 * 4.0) / 1000.0;
                let vu = f32::from_bits(me.audio_vu_bits.load(Ordering::Relaxed)) as f64;

                let total_pkts = packets_received.saturating_add(packets_lost);
                let packet_loss_pct = if total_pkts > 0 {
                    (packets_lost as f64 * 100.0) / total_pkts as f64
                } else {
                    0.0
                };

                let _ = me.telemetry_tx.send(FfiStreamTelemetry {
                    connected,
                    server_running,
                    active_clients,
                    fps,
                    bitrate_kbps,
                    rtt_ms,
                    packet_loss_pct,
                    jitter_ms,
                    audio_vu_rms: vu,
                    active_uri,
                    cipher_suite,
                    packets_sent,
                    packets_received,
                    keyframe_requests,
                });
            }
        }));
    }
}

fn collect_files_recursive(
    path: &std::path::Path,
    root: &std::path::Path,
    out: &mut Vec<(PathBuf, String)>,
) {
    if path.is_file() {
        let rel = if path == root {
            path.file_name()
                .map(|n| n.to_string_lossy().to_string())
                .unwrap_or_else(|| "file.bin".to_string())
        } else {
            let root_name = root
                .file_name()
                .map(|n| n.to_string_lossy().to_string())
                .unwrap_or_else(|| "folder".to_string());
            let suffix = path
                .strip_prefix(root)
                .unwrap_or(path)
                .to_string_lossy()
                .replace('\\', "/");
            format!("{root_name}/{suffix}")
        };
        out.push((path.to_path_buf(), rel));
    } else if path.is_dir() {
        if let Ok(entries) = std::fs::read_dir(path) {
            for entry in entries.flatten() {
                collect_files_recursive(&entry.path(), root, out);
            }
        }
    }
}

fn find_best_virtual_audio_output(
    outputs: &[FfiAudioOutputDevice],
) -> Option<&FfiAudioOutputDevice> {
    let rank = |name: &str| -> Option<u8> {
        let n = name.to_ascii_lowercase();
        if n.contains("16ch") {
            return None;
        }
        if n.contains("cable input") {
            Some(0)
        } else if n.contains("vb-cable") {
            Some(1)
        } else if n.contains("voicemeeter") {
            Some(2)
        } else if n.contains("koestream") {
            Some(3)
        } else if n.contains("virtual") {
            Some(4)
        } else {
            None
        }
    };
    outputs
        .iter()
        .filter_map(|o| rank(&o.name).map(|r| (r, o)))
        .min_by_key(|(r, _)| *r)
        .map(|(_, o)| o)
}

#[cfg(target_os = "windows")]
fn is_windows_vcam_registered() -> bool {
    use std::os::windows::process::CommandExt;
    const CREATE_NO_WINDOW: u32 = 0x0800_0000;
    const KEYS: [&str; 2] = [
        r"HKCU\Software\Classes\CLSID\{5C2CD55C-92AD-4999-8666-912BD3E70010}\InprocServer32",
        r"HKLM\Software\Classes\CLSID\{5C2CD55C-92AD-4999-8666-912BD3E70010}\InprocServer32",
    ];

    for key in KEYS {
        let Ok(output) = std::process::Command::new("reg")
            .args(["query", key, "/ve"])
            .creation_flags(CREATE_NO_WINDOW)
            .output()
        else {
            continue;
        };
        if !output.status.success() {
            continue;
        }
        let stdout = String::from_utf8_lossy(&output.stdout);
        for line in stdout.lines() {
            if let Some(pos) = line.to_ascii_uppercase().find("REG_SZ") {
                let path_str = line[pos + "REG_SZ".len()..].trim();
                if !path_str.is_empty() && std::path::Path::new(path_str).is_file() {
                    return true;
                }
            }
        }
    }
    false
}

#![deny(unsafe_code)]

use std::net::SocketAddr;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicI32, AtomicU32, Ordering};
use std::sync::{Arc, OnceLock};
use std::time::Duration;

use koestream_crypto::{CryptoService, PeerPairingInfo, QrPairingPayload, SecurityMode};
use koestream_media::{
    compute_vu_rms, le_bytes_to_pcm_i16, set_media_ingress_sink, transform_rgba, AudioCodec,
    AudioConfig, EncodedAudioFrame, EncodedVideoFrame, MediaIngressSink, OpusDecoderWrapper,
    OpusEncoderWrapper, PreviewRingBuffer, Rotation,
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

struct NativeIngressBridge {
    server_transport: Arc<Mutex<Option<Box<dyn MediaTransport>>>>,
    audio_config: Arc<RwLock<AudioConfig>>,
    opus_encoder: Arc<Mutex<Option<OpusEncoderWrapper>>>,
    mic_enabled: Arc<AtomicBool>,
    audio_only: Arc<AtomicBool>,
    rt: tokio::runtime::Handle,
}

impl MediaIngressSink for NativeIngressBridge {
    fn on_video_nalu(&self, frame: EncodedVideoFrame) {
        if self.audio_only.load(Ordering::Relaxed) {
            return;
        }
        let srv = self.server_transport.clone();
        self.rt.spawn(async move {
            let mut guard = srv.lock().await;
            if let Some(transport) = guard.as_mut() {
                let _ = transport.send_video_nalu(&frame).await;
            }
        });
    }

    fn on_audio_pcm(&self, pts_us: i64, sample_rate: u32, channels: u8, pcm: &[i16]) {
        if !self.mic_enabled.load(Ordering::Relaxed) && !self.audio_only.load(Ordering::Relaxed) {
            return;
        }
        let pcm_vec = pcm.to_vec();
        let srv = self.server_transport.clone();
        let cfg_lock = self.audio_config.clone();
        let enc_lock = self.opus_encoder.clone();
        self.rt.spawn(async move {
            let cfg = cfg_lock.read().await.clone();
            let encoded = match cfg.codec {
                AudioCodec::Opus => {
                    let mut guard = enc_lock.lock().await;
                    if guard.is_none() {
                        *guard = OpusEncoderWrapper::new(cfg.clone()).ok();
                    }
                    let Some(enc) = guard.as_mut() else {
                        return;
                    };
                    match enc.encode(&pcm_vec) {
                        Ok(data) if !data.is_empty() => EncodedAudioFrame {
                            codec: AudioCodec::Opus,
                            sample_rate,
                            channels,
                            pts_us,
                            data,
                        },
                        _ => return,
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
            let mut guard = srv.lock().await;
            if let Some(transport) = guard.as_mut() {
                let _ = transport.send_audio_frame(&encoded).await;
            }
        });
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
    server_transport: Arc<Mutex<Option<Box<dyn MediaTransport>>>>,
    client_transport: Arc<Mutex<Option<Box<dyn MediaTransport>>>>,
    client_pump_task: Mutex<Option<JoinHandle<()>>>,
    telemetry_task: Mutex<Option<JoinHandle<()>>>,
    connected_peer: RwLock<Option<ConnectedPeerState>>,
    server_config: Arc<RwLock<Option<FfiStreamConfig>>>,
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
    audio_vu_bits: Arc<AtomicU32>,
    transfer_cancel: Arc<AtomicBool>,
    telemetry_tx: broadcast::Sender<FfiStreamTelemetry>,
    preview_tx: broadcast::Sender<FfiPreviewFrame>,
    devices_tx: broadcast::Sender<Vec<FfiDiscoveredDevice>>,
    transfer_tx: broadcast::Sender<Option<FfiTransferProgress>>,
    clipboard_tx: broadcast::Sender<FfiClipboardNotice>,
    file_receiver: RwLock<Option<Arc<FileTransferReceiver>>>,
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

            set_media_ingress_sink(Arc::new(NativeIngressBridge {
                server_transport: server_transport.clone(),
                audio_config: audio_config.clone(),
                opus_encoder: opus_encoder.clone(),
                mic_enabled: mic_enabled.clone(),
                audio_only: audio_only.clone(),
                rt: tokio_rt.handle().clone(),
            }));

            Arc::new(KoeStreamRuntime {
                tokio_rt,
                display_name: RwLock::new("KoeStream Node".to_string()),
                crypto: Arc::new(Mutex::new(CryptoService::new(DEFAULT_PEER_ID))),
                sessions: Arc::new(SessionRegistry::new()),
                discovery: Mutex::new(DiscoveryService::new()),
                adb: UsbAdbManager::new(None),
                control_server: Mutex::new(None),
                server_transport,
                client_transport: Arc::new(Mutex::new(None)),
                client_pump_task: Mutex::new(None),
                telemetry_task: Mutex::new(None),
                connected_peer: RwLock::new(None),
                server_config: Arc::new(RwLock::new(None)),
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
                audio_vu_bits: Arc::new(AtomicU32::new(0)),
                transfer_cancel: Arc::new(AtomicBool::new(false)),
                telemetry_tx,
                preview_tx,
                devices_tx,
                transfer_tx,
                clipboard_tx,
                file_receiver: RwLock::new(None),
            })
        })
        .clone()
}

impl KoeStreamRuntime {
    pub fn block_on<F: std::future::Future>(&self, fut: F) -> F::Output {
        self.tokio_rt.block_on(fut)
    }

    pub fn init_node(
        self: &Arc<Self>,
        peer_id: String,
        display_name: String,
    ) -> Result<FfiNodeIdentityInfo, String> {
        self.block_on(async {
            let clean_id = if peer_id.trim().is_empty() {
                format!(
                    "koe-{}",
                    &hex::encode(
                        chrono::Utc::now()
                            .timestamp_nanos_opt()
                            .unwrap_or(0)
                            .to_be_bytes()
                    )[..8]
                )
            } else {
                peer_id.trim().to_string()
            };
            let clean_name = if display_name.trim().is_empty() {
                "KoeStream".to_string()
            } else {
                display_name.trim().to_string()
            };

            *self.display_name.write().await = clean_name.clone();
            let mut crypto_guard = self.crypto.lock().await;
            *crypto_guard = CryptoService::new(&clean_id);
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

    pub fn generate_qr_pairing(&self, signaling_port: u16) -> Result<FfiQrPairingData, String> {
        self.block_on(async {
            let name = self.display_name.read().await.clone();
            let local_ips = get_local_lan_ips();
            let payload = self.crypto.lock().await.create_qr_pairing_payload(
                name,
                local_ips.clone(),
                signaling_port,
            );
            let qr_uri = payload.to_qr_uri().map_err(|e| e.to_string())?;
            Ok(FfiQrPairingData {
                qr_uri,
                otp_token: payload.otp_token,
                peer_id: payload.peer_id,
                computer_name: payload.computer_name,
                local_ips,
                signaling_port,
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
        self.block_on(async {
            let name = self.display_name.read().await.clone();
            let clean = otp.trim().replace('#', "");
            if clean.is_empty() {
                return Err("OTP cannot be empty".to_string());
            }
            let mut crypto = self.crypto.lock().await;
            let pubs = crypto.public_keys();
            let info = PeerPairingInfo {
                peer_id: format!("pin-{clean}"),
                computer_name: format!("{name} (PIN)"),
                remote_x25519_pub_hex: hex::encode(pubs.x25519_pub),
                remote_mlkem_commit_hex: hex::encode(pubs.mlkem768_pub_hash),
                pairing_code: clean,
                host_ip: String::new(),
                signaling_port: 8767,
            };
            crypto
                .pair_and_trust_peer(info)
                .map_err(|e| e.to_string())?;
            Ok(())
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
            let downloads_dir = default_downloads_dir();
            let receiver = Arc::new(FileTransferReceiver::new(downloads_dir, false, None));
            ctrl.set_file_handler(receiver.control_handler()).await;
            self.spawn_file_receiver_forwarders(receiver.clone());
            *self.file_receiver.write().await = Some(receiver);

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
                .start_udp_broadcaster(beacon, broadcast_target, Duration::from_secs(2))
                .await;
            drop(disc);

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
            if let Some(ctrl) = self.control_server.lock().await.as_ref() {
                ctrl.update_config(tc.clone()).await;
            }
            Ok(build_active_uri(&tc))
        })
    }

    pub fn pair_with_remote_pc(&self, qr_uri: &str) -> Result<FfiTrustedPeer, String> {
        self.block_on(async {
            let payload = QrPairingPayload::parse_qr_uri(qr_uri).map_err(|e| e.to_string())?;
            let host_ip = payload
                .local_ips
                .first()
                .cloned()
                .unwrap_or_else(|| "127.0.0.1".to_string());
            let addr: SocketAddr = format!("{host_ip}:{}", payload.signaling_port)
                .parse()
                .map_err(|e| format!("invalid PC address: {e}"))?;
            let client = ControlClient::new(addr, None);
            let name = self.display_name.read().await.clone();
            let mut crypto = self.crypto.lock().await;
            client
                .pair_with_otp(
                    &mut crypto,
                    &name,
                    &payload.otp_token,
                    payload.signaling_port,
                )
                .await
                .map_err(|e| e.to_string())?;
            let peer = crypto
                .trusted_peers()
                .into_iter()
                .find(|p| p.peer_id == payload.peer_id)
                .ok_or_else(|| "paired peer missing".to_string())?;
            Ok(FfiTrustedPeer {
                peer_id: peer.peer_id,
                computer_name: peer.computer_name,
                fingerprint: peer.fingerprint,
                paired_at_iso: peer.paired_at_iso,
                host_ip: peer.host_ip,
                signaling_port: peer.signaling_port,
            })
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
            disc.start_stale_sweeper(Duration::from_secs(12));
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
                if !is_trusted {
                    let Some(otp) = otp_token.as_deref().filter(|s| !s.trim().is_empty()) else {
                        return Err("pairing required: provide 6-digit PIN or scan QR".to_string());
                    };
                    let name = self.display_name.read().await.clone();
                    let mut crypto = self.crypto.lock().await;
                    ctrl_cli
                        .pair_with_otp(&mut crypto, &name, otp.trim(), 8767)
                        .await
                        .map_err(|e| e.to_string())?;
                }
                let crypto = self.crypto.lock().await;
                ctrl_cli
                    .connect_pqc(&crypto)
                    .await
                    .map_err(|e| e.to_string())?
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
    }

    pub fn set_preview_enabled(&self, enabled: bool) {
        self.preview_enabled.store(enabled, Ordering::Relaxed);
    }

    pub fn set_video_transforms(&self, rotation_quarters: i32, mirror: bool, freeze: bool) {
        self.rotation_quarters
            .store(rotation_quarters.rem_euclid(4), Ordering::Relaxed);
        self.mirror_horizontal.store(mirror, Ordering::Relaxed);
        self.freeze_video.store(freeze, Ordering::Relaxed);
    }

    pub fn set_audio_controls(&self, gain_pct: u32, muted: bool, monitor_on_speakers: bool) {
        self.audio_gain_pct
            .store(gain_pct.min(200), Ordering::Relaxed);
        self.audio_muted.store(muted, Ordering::Relaxed);
        self.audio_monitor_enabled
            .store(monitor_on_speakers, Ordering::Relaxed);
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
        #[cfg(not(target_os = "windows"))]
        let outputs: Vec<FfiAudioOutputDevice> = Vec::new();

        let vcam_available =
            cfg!(target_os = "windows") || std::path::Path::new("/dev/video2").exists();
        let vcam_backend_name = if cfg!(target_os = "windows") {
            "KoeStream Virtual Camera (DirectShow)".to_string()
        } else if cfg!(target_os = "linux") {
            "Linux v4l2loopback (/dev/video2)".to_string()
        } else {
            "None".to_string()
        };

        let virtual_audio = outputs.iter().find(|o| {
            let n = o.name.to_ascii_lowercase();
            n.contains("vb-cable")
                || n.contains("cable input")
                || n.contains("voicemeeter")
                || n.contains("koestream")
                || n.contains("virtual")
        });

        FfiVirtualDriverStatus {
            vcam_available,
            vcam_backend_name,
            virtual_audio_available: virtual_audio.is_some(),
            virtual_audio_device_name: virtual_audio.map(|o| o.name.clone()).unwrap_or_default(),
            audio_outputs: outputs,
        }
    }

    pub fn restart_virtual_camera(&self) -> Result<(), String> {
        Ok(())
    }

    pub fn send_files_to_peer(&self, file_paths: Vec<String>) -> Result<u32, String> {
        self.block_on(async {
            let peer = self
                .connected_peer
                .read()
                .await
                .clone()
                .ok_or_else(|| "no connected peer".to_string())?;
            let control_key = peer
                .control_key
                .ok_or_else(|| "file transfer requires an authenticated PQC session".to_string())?;
            let addr: SocketAddr = format!("{}:{}", peer.ip, peer.control_port)
                .parse()
                .map_err(|e| format!("invalid peer addr: {e}"))?;
            let ctrl = ControlClient::new(addr, peer.cert_sha256);
            let my_id = self.crypto.lock().await.peer_id().to_string();
            let my_name = self.display_name.read().await.clone();
            let ft_cli =
                FileTransferClient::new(ctrl, peer.session_token, control_key, my_id, my_name);

            self.transfer_cancel.store(false, Ordering::Relaxed);
            let mut sent = 0u32;
            for path_str in file_paths {
                let path = PathBuf::from(&path_str);
                let name = path
                    .file_name()
                    .map(|n| n.to_string_lossy().to_string())
                    .unwrap_or_else(|| "file.bin".to_string());
                ft_cli
                    .send_file(&path, &name, Some(&self.transfer_cancel))
                    .await
                    .map_err(|e| e.to_string())?;
                sent += 1;
            }
            let _ = self.transfer_tx.send(None);
            Ok(sent)
        })
    }

    pub fn send_clipboard_to_peer(&self, text: String) -> Result<(), String> {
        self.block_on(async {
            let peer = self
                .connected_peer
                .read()
                .await
                .clone()
                .ok_or_else(|| "no connected peer".to_string())?;
            let control_key = peer.control_key.ok_or_else(|| {
                "clipboard sync requires an authenticated PQC session".to_string()
            })?;
            let addr: SocketAddr = format!("{}:{}", peer.ip, peer.control_port)
                .parse()
                .map_err(|e| format!("invalid peer addr: {e}"))?;
            let ctrl = ControlClient::new(addr, peer.cert_sha256);
            let my_id = self.crypto.lock().await.peer_id().to_string();
            let my_name = self.display_name.read().await.clone();
            let ft_cli =
                FileTransferClient::new(ctrl, peer.session_token, control_key, my_id, my_name);
            ft_cli
                .send_clipboard(&text)
                .await
                .map_err(|e| e.to_string())
        })
    }

    pub fn cancel_active_transfer(&self) {
        self.transfer_cancel.store(true, Ordering::Relaxed);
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
                let maybe = prog_rx.borrow().clone().map(|p| FfiTransferProgress {
                    transfer_id: p.transfer_id,
                    direction: format!("{:?}", p.direction).to_ascii_lowercase(),
                    peer_name: p.peer_name,
                    current_file_name: p.current_file_name,
                    current_file_index: p.current_file_index as u32,
                    total_files_count: p.total_files_count as u32,
                    transferred_bytes: p.transferred_bytes,
                    total_bytes: p.total_bytes,
                    speed_bytes_per_sec: p.speed_bytes_per_sec,
                    state: format!("{:?}", p.state).to_ascii_lowercase(),
                    saved_file_path: p.saved_file_path,
                    error_message: p.error_message,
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
        let audio_vu_bits = self.audio_vu_bits.clone();

        self.tokio_rt.spawn(async move {
            let mut opus_dec: Option<OpusDecoderWrapper> = None;
            while let Some(media) = rx.recv().await {
                match media {
                    ReceivedMedia::Audio(frame) => {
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
                            let rms = (compute_vu_rms(&pcm) * gain).clamp(0.0, 1.0);
                            audio_vu_bits.store(rms.to_bits(), Ordering::Relaxed);
                        }
                    }
                    ReceivedMedia::Video(vframe) => {
                        if freeze_video.load(Ordering::Relaxed) {
                            continue;
                        }
                        if !preview_enabled.load(Ordering::Relaxed) {
                            continue;
                        }
                        // Preview frame forwarding only occurs when UI monitor tab is active.
                        // Native platform decoder supplies RGBA bytes into preview_ring.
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
            loop {
                ticker.tick().await;
                let server_running = me.server_running.load(Ordering::Relaxed);
                let peer = me.connected_peer.read().await.clone();
                let connected = peer.is_some();

                let mut active_uri = String::new();
                let mut cipher_suite = String::new();
                let mut active_clients = 0u32;
                let mut rtt_ms = 0.0;
                let mut jitter_ms = 0.0;
                let mut packets_sent = 0u64;
                let mut packets_received = 0u64;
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
                    total_bytes += st.bytes_received;
                }
                if let Some(p) = peer {
                    if active_uri.is_empty() {
                        active_uri = p.active_uri;
                    }
                    if cipher_suite.is_empty() {
                        cipher_suite = p.cipher_suite;
                    }
                }

                let delta_bytes = total_bytes.saturating_sub(last_bytes);
                last_bytes = total_bytes;
                let bitrate_kbps = (delta_bytes as f64 * 8.0 * 4.0) / 1000.0;
                let vu = f32::from_bits(me.audio_vu_bits.load(Ordering::Relaxed)) as f64;

                let _ = me.telemetry_tx.send(FfiStreamTelemetry {
                    connected,
                    server_running,
                    active_clients,
                    fps: 0.0,
                    bitrate_kbps,
                    rtt_ms,
                    packet_loss_pct: 0.0,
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

fn default_downloads_dir() -> PathBuf {
    #[cfg(target_os = "windows")]
    {
        if let Ok(profile) = std::env::var("USERPROFILE") {
            return PathBuf::from(profile).join("Downloads");
        }
    }
    #[cfg(not(target_os = "windows"))]
    {
        if let Ok(home) = std::env::var("HOME") {
            return PathBuf::from(home).join("Downloads");
        }
    }
    warn!("falling back to current directory for downloads");
    std::env::temp_dir().join("koestream-downloads")
}

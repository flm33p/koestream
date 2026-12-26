use std::time::Duration;

use koestream_crypto::{SecurityMode, SessionKeys};
use koestream_media::{AudioConfig, EncodedAudioFrame, EncodedVideoFrame, VideoCodec};
use serde::{Deserialize, Serialize};

/// Supported real-time streaming protocols.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum StreamingProtocol {
    WebRtc,
    Rtsp,
    Srt,
}

/// RTP transport mode for RTSP 1.0/2.0 sessions.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize, Default)]
#[serde(rename_all = "snake_case")]
pub enum RtspTransportMode {
    #[default]
    UdpUnicast,
    TcpInterleaved,
}

/// RTSP protocol version policy.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize, Default)]
#[serde(rename_all = "snake_case")]
pub enum RtspVersionPolicy {
    #[default]
    Auto,
    Rtsp2Only,
}

/// Optional authentication for Open-mode RTSP servers.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum RtspOpenAuth {
    #[default]
    None,
    Basic {
        username: String,
        password: String,
    },
    Digest {
        username: String,
        password: String,
    },
}

/// Congestion control mode for WebRTC (`str0m`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(tag = "mode", rename_all = "snake_case")]
pub enum WebRtcCongestionControl {
    #[default]
    AdaptiveGcc,
    FixedLanBitrate {
        bps: u64,
    },
}

/// Receiver jitter/reordering target for WebRTC (`str0m`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize, Default)]
#[serde(rename_all = "snake_case")]
pub enum WebRtcJitterTarget {
    UltraLow15ms,
    #[default]
    Balanced40ms,
    Smooth100ms,
}

impl WebRtcJitterTarget {
    /// Target audio reordering timeout.
    pub fn duration(self) -> Duration {
        match self {
            Self::UltraLow15ms => Duration::from_millis(15),
            Self::Balanced40ms => Duration::from_millis(40),
            Self::Smooth100ms => Duration::from_millis(100),
        }
    }

    /// Video packet reordering buffer size.
    pub fn video_reorder_size(self) -> usize {
        match self {
            Self::UltraLow15ms => 16,
            Self::Balanced40ms => 32,
            Self::Smooth100ms => 64,
        }
    }

    /// Audio packet reordering buffer size.
    pub fn audio_reorder_size(self) -> usize {
        match self {
            Self::UltraLow15ms => 8,
            Self::Balanced40ms => 16,
            Self::Smooth100ms => 32,
        }
    }
}

/// WebRTC-specific configuration options.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct WebRtcConfig {
    pub whep_http_port: u16,
    pub congestion_control: WebRtcCongestionControl,
    pub enable_nack_pli: bool,
    pub jitter_target: WebRtcJitterTarget,
    pub sframe_pqc_enabled: bool,
    pub host_only_ice: bool,
}

impl Default for WebRtcConfig {
    fn default() -> Self {
        Self {
            whep_http_port: 8768,
            congestion_control: WebRtcCongestionControl::AdaptiveGcc,
            enable_nack_pli: true,
            jitter_target: WebRtcJitterTarget::Balanced40ms,
            sframe_pqc_enabled: true,
            host_only_ice: true,
        }
    }
}

/// RTSP 1.0/2.0 specific configuration options.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct RtspConfig {
    pub port: u16,
    pub stream_path: String,
    pub transport_mode: RtspTransportMode,
    pub version_policy: RtspVersionPolicy,
    pub open_auth: RtspOpenAuth,
}

impl Default for RtspConfig {
    fn default() -> Self {
        Self {
            port: 8554,
            stream_path: "/live".to_string(),
            transport_mode: RtspTransportMode::UdpUnicast,
            version_policy: RtspVersionPolicy::Auto,
            open_auth: RtspOpenAuth::None,
        }
    }
}

/// SRT specific configuration options.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SrtConfig {
    pub port: u16,
    pub latency_ms: u32,
    pub arq_overhead_pct: u8,
    pub tlpktdrop: bool,
    pub open_passphrase: Option<String>,
}

impl Default for SrtConfig {
    fn default() -> Self {
        Self {
            port: 9000,
            latency_ms: 40,
            arq_overhead_pct: 25,
            tlpktdrop: true,
            open_passphrase: None,
        }
    }
}

/// Deterministic packet loss, propagation delay, and jitter configuration for benchmarking.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
pub struct NetworkImpairment {
    /// Deterministic packet loss rate in parts per million (e.g. `20_000` = 2.0%, `50_000` = 5.0%).
    pub loss_ppm: u32,
    /// Base one-way propagation delay in microseconds.
    pub base_delay_us: u32,
    /// Symmetric jitter amplitude (±jitter_us, clamped >= 0) in microseconds.
    pub jitter_us: u32,
    /// Deterministic PRNG seed.
    pub seed: u64,
}

impl NetworkImpairment {
    /// Creates a [`NetworkImpairment`] from human-readable percentage and millisecond values.
    pub fn from_pct_ms(loss_pct: f64, base_delay_ms: f64, jitter_ms: f64, seed: u64) -> Self {
        let loss_ppm = (loss_pct.clamp(0.0, 100.0) * 10_000.0).round() as u32;
        let base_delay_us = (base_delay_ms.max(0.0) * 1_000.0).round() as u32;
        let jitter_us = (jitter_ms.max(0.0) * 1_000.0).round() as u32;
        Self {
            loss_ppm,
            base_delay_us,
            jitter_us,
            seed,
        }
    }

    /// Returns `true` when no loss, delay, or jitter is configured.
    pub fn is_noop(&self) -> bool {
        self.loss_ppm == 0 && self.base_delay_us == 0 && self.jitter_us == 0
    }
}

/// Complete transport configuration shared across protocols and control plane.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct TransportConfig {
    pub bind_ip: String,
    pub advertised_ip: String,
    pub protocol: StreamingProtocol,
    pub security_mode: SecurityMode,
    pub control_port: u16,
    pub video_codec: VideoCodec,
    pub audio_config: AudioConfig,
    pub width: u32,
    pub height: u32,
    pub fps: u32,
    pub audio_only: bool,
    pub is_usb_session: bool,
    pub require_pqc_over_usb: bool,
    pub webrtc: WebRtcConfig,
    pub rtsp: RtspConfig,
    pub srt: SrtConfig,
    /// Optional deterministic network impairment used by `koestream-bench` and tests.
    #[serde(default)]
    pub impairment: Option<NetworkImpairment>,
}

impl Default for TransportConfig {
    fn default() -> Self {
        Self {
            bind_ip: "0.0.0.0".to_string(),
            advertised_ip: "127.0.0.1".to_string(),
            protocol: StreamingProtocol::Rtsp,
            security_mode: SecurityMode::ZeroTrustPqc,
            control_port: 8765,
            video_codec: VideoCodec::H264,
            audio_config: AudioConfig::default(),
            width: 1280,
            height: 720,
            fps: 30,
            audio_only: false,
            is_usb_session: false,
            require_pqc_over_usb: false,
            webrtc: WebRtcConfig::default(),
            rtsp: RtspConfig::default(),
            srt: SrtConfig::default(),
            impairment: None,
        }
    }
}

impl TransportConfig {
    /// Returns the effective wire protocol (USB ADB tunnels always use RTSP TCP interleaved).
    pub fn effective_protocol(&self) -> StreamingProtocol {
        if self.is_usb_session {
            StreamingProtocol::Rtsp
        } else {
            self.protocol
        }
    }

    /// Returns the effective RTSP transport mode (TCP interleaved for USB tunnels).
    pub fn effective_rtsp_transport(&self) -> RtspTransportMode {
        if self.is_usb_session {
            RtspTransportMode::TcpInterleaved
        } else {
            self.rtsp.transport_mode
        }
    }

    /// Returns the effective security mode for the media plane.
    pub fn effective_media_security_mode(&self) -> SecurityMode {
        if self.is_usb_session && !self.require_pqc_over_usb {
            SecurityMode::Open
        } else {
            self.security_mode
        }
    }
}

/// Live runtime telemetry for an active transport.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct TransportStats {
    pub packets_sent: u64,
    pub packets_received: u64,
    pub bytes_sent: u64,
    pub bytes_received: u64,
    pub packets_lost: u64,
    pub rtt_ms: f64,
    pub jitter_ms: f64,
    pub retransmits: u64,
    pub active_clients: usize,
    pub cipher_suite: String,
    pub active_uri: String,
    pub keyframe_requests: u64,
}

/// Encoded media packet delivered by a client transport to `koestream-media`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ReceivedMedia {
    Video(EncodedVideoFrame),
    Audio(EncodedAudioFrame),
}

/// Session information returned by the TLS 1.3 PQC control plane on `/api/connect`.
#[derive(Debug, Clone)]
pub struct StreamSessionInfo {
    pub session_token: String,
    pub session_keys: Option<SessionKeys>,
    pub protocol: StreamingProtocol,
    pub security_mode: SecurityMode,
    pub media_uri: String,
    pub control_port: u16,
    pub rtsp_port: u16,
    pub srt_port: u16,
    pub whep_port: u16,
    pub cipher_suite: String,
    pub cert_sha256: Option<[u8; 32]>,
}

/// Builds the exact active wire URI for the configured protocol and security mode.
pub fn build_active_uri(config: &TransportConfig) -> String {
    let ip = config.advertised_ip.trim();
    let host = if ip.contains(':') && !ip.starts_with('[') {
        format!("[{ip}]")
    } else {
        ip.to_string()
    };

    let protocol = config.effective_protocol();
    let mode = config.effective_media_security_mode();

    match (protocol, mode) {
        (StreamingProtocol::WebRtc, SecurityMode::Open) => {
            format!("http://{host}:{}/whep", config.webrtc.whep_http_port)
        }
        (StreamingProtocol::WebRtc, SecurityMode::ZeroTrustPqc) => {
            format!("koestream+webrtc://{host}:{}", config.control_port)
        }
        (StreamingProtocol::Rtsp, sec) => {
            let scheme = match sec {
                SecurityMode::Open => "rtsp",
                SecurityMode::ZeroTrustPqc => "rtsps",
            };
            let raw_path = config.rtsp.stream_path.trim();
            let path = if config.audio_only && (raw_path.is_empty() || raw_path == "/live") {
                "/audio".to_string()
            } else if raw_path.starts_with('/') {
                raw_path.to_string()
            } else {
                format!("/{raw_path}")
            };
            format!("{scheme}://{host}:{}{path}", config.rtsp.port)
        }
        (StreamingProtocol::Srt, SecurityMode::Open) => {
            let base = format!(
                "srt://{host}:{}?mode=caller&latency={}",
                config.srt.port, config.srt.latency_ms
            );
            if let Some(pass) = config
                .srt
                .open_passphrase
                .as_deref()
                .filter(|p| !p.is_empty())
            {
                format!("{base}&pbkeylen=32&passphrase={pass}")
            } else {
                base
            }
        }
        (StreamingProtocol::Srt, SecurityMode::ZeroTrustPqc) => {
            format!("koestream+srt://{host}:{}", config.srt.port)
        }
    }
}

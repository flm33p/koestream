#![deny(unsafe_code)]

use koestream_crypto::SecurityMode;
use koestream_media::{AudioCodec, AudioConfig, AudioFrameDuration, VideoCodec};
use koestream_transport::{
    AdbDeviceInfo, DiscoveredDevice, DiscoverySource, RtspConfig, RtspOpenAuth, RtspTransportMode,
    RtspVersionPolicy, SrtConfig, StreamingProtocol, TransportConfig, WebRtcConfig,
    WebRtcCongestionControl, WebRtcJitterTarget,
};
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum FfiStreamingProtocol {
    WebRtc,
    Rtsp,
    Srt,
}

impl From<FfiStreamingProtocol> for StreamingProtocol {
    fn from(v: FfiStreamingProtocol) -> Self {
        match v {
            FfiStreamingProtocol::WebRtc => Self::WebRtc,
            FfiStreamingProtocol::Rtsp => Self::Rtsp,
            FfiStreamingProtocol::Srt => Self::Srt,
        }
    }
}

impl From<StreamingProtocol> for FfiStreamingProtocol {
    fn from(v: StreamingProtocol) -> Self {
        match v {
            StreamingProtocol::WebRtc => Self::WebRtc,
            StreamingProtocol::Rtsp => Self::Rtsp,
            StreamingProtocol::Srt => Self::Srt,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum FfiSecurityMode {
    Open,
    ZeroTrustPqc,
}

impl From<FfiSecurityMode> for SecurityMode {
    fn from(v: FfiSecurityMode) -> Self {
        match v {
            FfiSecurityMode::Open => Self::Open,
            FfiSecurityMode::ZeroTrustPqc => Self::ZeroTrustPqc,
        }
    }
}

impl From<SecurityMode> for FfiSecurityMode {
    fn from(v: SecurityMode) -> Self {
        match v {
            SecurityMode::Open => Self::Open,
            SecurityMode::ZeroTrustPqc => Self::ZeroTrustPqc,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum FfiVideoCodec {
    H264,
    H265,
    Av1,
}

impl From<FfiVideoCodec> for VideoCodec {
    fn from(v: FfiVideoCodec) -> Self {
        match v {
            FfiVideoCodec::H264 => Self::H264,
            FfiVideoCodec::H265 => Self::H265,
            FfiVideoCodec::Av1 => Self::Av1,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum FfiAudioCodec {
    Opus,
    Pcm48k,
}

impl From<FfiAudioCodec> for AudioCodec {
    fn from(v: FfiAudioCodec) -> Self {
        match v {
            FfiAudioCodec::Opus => Self::Opus,
            FfiAudioCodec::Pcm48k => Self::Pcm48k,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum FfiAudioFrameDuration {
    Ms10,
    Ms20,
}

impl From<FfiAudioFrameDuration> for AudioFrameDuration {
    fn from(v: FfiAudioFrameDuration) -> Self {
        match v {
            FfiAudioFrameDuration::Ms10 => Self::Ms10,
            FfiAudioFrameDuration::Ms20 => Self::Ms20,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum FfiRtspTransportMode {
    UdpUnicast,
    TcpInterleaved,
}

impl From<FfiRtspTransportMode> for RtspTransportMode {
    fn from(v: FfiRtspTransportMode) -> Self {
        match v {
            FfiRtspTransportMode::UdpUnicast => Self::UdpUnicast,
            FfiRtspTransportMode::TcpInterleaved => Self::TcpInterleaved,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum FfiRtspVersionPolicy {
    Auto,
    Rtsp2Only,
}

impl From<FfiRtspVersionPolicy> for RtspVersionPolicy {
    fn from(v: FfiRtspVersionPolicy) -> Self {
        match v {
            FfiRtspVersionPolicy::Auto => Self::Auto,
            FfiRtspVersionPolicy::Rtsp2Only => Self::Rtsp2Only,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum FfiWebRtcCongestionControl {
    AdaptiveGcc,
    FixedLanBitrate,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum FfiWebRtcJitterTarget {
    UltraLow15ms,
    Balanced40ms,
    Smooth100ms,
}

impl From<FfiWebRtcJitterTarget> for WebRtcJitterTarget {
    fn from(v: FfiWebRtcJitterTarget) -> Self {
        match v {
            FfiWebRtcJitterTarget::UltraLow15ms => Self::UltraLow15ms,
            FfiWebRtcJitterTarget::Balanced40ms => Self::Balanced40ms,
            FfiWebRtcJitterTarget::Smooth100ms => Self::Smooth100ms,
        }
    }
}

/// Complete stream configuration passed across the FRB v2 bridge.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct FfiStreamConfig {
    pub protocol: FfiStreamingProtocol,
    pub security_mode: FfiSecurityMode,
    pub control_port: u16,
    pub rtsp_port: u16,
    pub srt_port: u16,
    pub whep_http_port: u16,
    // Global video options
    pub video_codec: FfiVideoCodec,
    pub width: u32,
    pub height: u32,
    pub fps: u32,
    pub video_bitrate_bps: u32,
    pub gop_seconds: f64,
    pub camera_lens: String,
    pub torch_enabled: bool,
    pub mirror_horizontal: bool,
    pub audio_only: bool,
    // Global MIT-clean audio options
    pub mic_enabled: bool,
    pub noise_suppression: bool,
    pub audio_codec: FfiAudioCodec,
    pub audio_frame_duration: FfiAudioFrameDuration,
    pub audio_bitrate_bps: u32,
    pub audio_inband_fec: bool,
    // USB policy
    pub is_usb_session: bool,
    pub require_pqc_over_usb: bool,
    // WebRTC specific
    pub webrtc_cc: FfiWebRtcCongestionControl,
    pub webrtc_nack_pli: bool,
    pub webrtc_jitter: FfiWebRtcJitterTarget,
    pub webrtc_sframe_pqc: bool,
    pub webrtc_host_only_ice: bool,
    // RTSP specific
    pub rtsp_transport: FfiRtspTransportMode,
    pub rtsp_version_policy: FfiRtspVersionPolicy,
    pub rtsp_stream_path: String,
    pub rtsp_open_auth_enabled: bool,
    pub rtsp_open_auth_user: String,
    pub rtsp_open_auth_pass: String,
    // SRT specific
    pub srt_latency_ms: u32,
    pub srt_arq_overhead_pct: u8,
    pub srt_tlpktdrop: bool,
    pub srt_open_passphrase: String,
}

impl FfiStreamConfig {
    pub fn to_transport_config(&self, advertised_ip: &str) -> TransportConfig {
        let open_auth = if self.rtsp_open_auth_enabled && !self.rtsp_open_auth_user.is_empty() {
            RtspOpenAuth::Basic {
                username: self.rtsp_open_auth_user.clone(),
                password: self.rtsp_open_auth_pass.clone(),
            }
        } else {
            RtspOpenAuth::None
        };

        let cc = match self.webrtc_cc {
            FfiWebRtcCongestionControl::AdaptiveGcc => WebRtcCongestionControl::AdaptiveGcc,
            FfiWebRtcCongestionControl::FixedLanBitrate => {
                WebRtcCongestionControl::FixedLanBitrate {
                    bps: u64::from(self.video_bitrate_bps.max(500_000)),
                }
            }
        };

        let open_pass = if self.srt_open_passphrase.trim().is_empty() {
            None
        } else {
            Some(self.srt_open_passphrase.trim().to_string())
        };

        TransportConfig {
            bind_ip: "0.0.0.0".to_string(),
            advertised_ip: advertised_ip.to_string(),
            protocol: self.protocol.into(),
            security_mode: self.security_mode.into(),
            control_port: self.control_port,
            video_codec: self.video_codec.into(),
            audio_config: AudioConfig {
                codec: self.audio_codec.into(),
                sample_rate: 48_000,
                channels: 1,
                bitrate_bps: self.audio_bitrate_bps,
                frame_duration: self.audio_frame_duration.into(),
                inband_fec: self.audio_inband_fec,
                expected_packet_loss_pct: 5,
            },
            width: self.width,
            height: self.height,
            fps: self.fps,
            audio_only: self.audio_only,
            is_usb_session: self.is_usb_session,
            require_pqc_over_usb: self.require_pqc_over_usb,
            webrtc: WebRtcConfig {
                whep_http_port: self.whep_http_port,
                congestion_control: cc,
                enable_nack_pli: self.webrtc_nack_pli,
                jitter_target: self.webrtc_jitter.into(),
                sframe_pqc_enabled: self.webrtc_sframe_pqc,
                host_only_ice: self.webrtc_host_only_ice,
            },
            rtsp: RtspConfig {
                port: self.rtsp_port,
                stream_path: if self.rtsp_stream_path.trim().is_empty() {
                    "/live".to_string()
                } else {
                    self.rtsp_stream_path.trim().to_string()
                },
                transport_mode: self.rtsp_transport.into(),
                version_policy: self.rtsp_version_policy.into(),
                open_auth,
            },
            srt: SrtConfig {
                port: self.srt_port,
                latency_ms: self.srt_latency_ms,
                arq_overhead_pct: self.srt_arq_overhead_pct,
                tlpktdrop: self.srt_tlpktdrop,
                open_passphrase: open_pass,
            },
            impairment: None,
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct FfiNodeIdentityInfo {
    pub peer_id: String,
    pub display_name: String,
    pub fingerprint: String,
    pub x25519_pub_hex: String,
    pub mlkem768_commit_hex: String,
    pub local_ips: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct FfiQrPairingData {
    pub qr_uri: String,
    pub otp_token: String,
    pub peer_id: String,
    pub computer_name: String,
    pub local_ips: Vec<String>,
    pub signaling_port: u16,
    pub x25519_pub_hex: String,
    pub mlkem768_commit_hex: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct FfiTrustedPeer {
    pub peer_id: String,
    pub computer_name: String,
    pub fingerprint: String,
    pub paired_at_iso: String,
    pub host_ip: String,
    pub signaling_port: u16,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct FfiDiscoveredDevice {
    pub device_id: String,
    pub display_name: String,
    pub ip: String,
    pub control_port: u16,
    pub protocol: FfiStreamingProtocol,
    pub security_mode: FfiSecurityMode,
    pub ping_ms: u32,
    pub source: String,
}

impl From<DiscoveredDevice> for FfiDiscoveredDevice {
    fn from(d: DiscoveredDevice) -> Self {
        let source = match d.source {
            DiscoverySource::Mdns => "mdns",
            DiscoverySource::UdpBeacon => "udp",
            DiscoverySource::SubnetScan => "subnet",
            DiscoverySource::UsbAdb => "usb",
        }
        .to_string();
        Self {
            device_id: d.device_id,
            display_name: d.display_name,
            ip: d.ip,
            control_port: d.control_port,
            protocol: d.protocol.into(),
            security_mode: d.security_mode.into(),
            ping_ms: d.ping_ms,
            source,
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct FfiAdbDevice {
    pub serial: String,
    pub model: String,
    pub friendly_name: String,
    pub state: String,
    pub is_authorized: bool,
}

impl From<AdbDeviceInfo> for FfiAdbDevice {
    fn from(d: AdbDeviceInfo) -> Self {
        let friendly_name = d.friendly_name();
        Self {
            serial: d.serial,
            model: d.model,
            friendly_name,
            state: d.state,
            is_authorized: d.is_authorized,
        }
    }
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct FfiStreamTelemetry {
    pub connected: bool,
    pub server_running: bool,
    pub active_clients: u32,
    pub fps: f64,
    pub bitrate_kbps: f64,
    pub rtt_ms: f64,
    pub packet_loss_pct: f64,
    pub jitter_ms: f64,
    pub audio_vu_rms: f64,
    pub active_uri: String,
    pub cipher_suite: String,
    pub packets_sent: u64,
    pub packets_received: u64,
    pub keyframe_requests: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct FfiPreviewFrame {
    pub width: u32,
    pub height: u32,
    pub pts_us: i64,
    pub rgba_bytes: Vec<u8>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct FfiTransferProgress {
    pub transfer_id: String,
    pub direction: String,
    pub peer_name: String,
    pub current_file_name: String,
    pub current_file_index: u32,
    pub total_files_count: u32,
    pub transferred_bytes: u64,
    pub total_bytes: u64,
    pub speed_bytes_per_sec: f64,
    pub state: String,
    pub saved_file_path: Option<String>,
    pub error_message: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct FfiClipboardNotice {
    pub peer_id: String,
    pub peer_name: String,
    pub text: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct FfiAudioOutputDevice {
    pub id: String,
    pub name: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct FfiVirtualDriverStatus {
    pub vcam_available: bool,
    pub vcam_backend_name: String,
    pub virtual_audio_available: bool,
    pub virtual_audio_device_name: String,
    pub audio_outputs: Vec<FfiAudioOutputDevice>,
}

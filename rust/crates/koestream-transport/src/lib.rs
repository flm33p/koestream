//! `koestream-transport` — Multi-protocol streaming engine, TLS 1.3 PQC control plane,
//! triple-layer discovery, USB ADB tunnel manager, and always-on E2EE file/clipboard transfer.

pub mod control;
pub mod discovery;
pub mod error;
pub mod file_transfer;
pub mod impairment;
pub mod rtsp;
pub mod srt;
pub mod traits;
pub mod types;
pub mod usb_adb;
pub mod webrtc;

pub use control::{
    ActiveSession, BenchmarkConfigHandler, BenchmarkConfigRequest, ChallengeResponse,
    ConnectRequest, ConnectResponse, ControlClient, FileControlHandler, FileStreamHandler,
    HttpHead, HttpRequest, HttpResponse, NodeInfoResponse, PairRequest, PairResponse,
    PqcControlServer, ServerTlsStream, SessionRegistry, WebRtcOfferHandler, SESSION_TOKEN_HEADER,
};
pub use discovery::{
    get_local_lan_ips, BeaconPayload, DiscoveredDevice, DiscoveryService, DiscoverySource,
    BEACON_MAGIC, DEFAULT_UDP_BEACON_PORT, MDNS_SERVICE_TYPE,
};
pub use error::TransportError;
pub use file_transfer::{
    resolve_collision_safe_path, sanitize_relative_path, sanitize_transfer_id,
    ActiveTransferProgress, ClipboardReceivedNotice, ConfirmTransferCallback, FileTransferClient,
    FileTransferReceiver, IncomingTransferRequest, TransferCompletionNotice, TransferDirection,
    TransferState, DEFAULT_CHUNK_SIZE, STREAM_CHUNK_SIZE,
};
pub use impairment::{
    precise_sleep, DelayedUdpSender, ImpairmentEngine, ProxyImpairmentStats, UdpImpairmentProxy,
};
pub use rtsp::{build_sdp, parse_sdp, ParsedSdp, RtspTransport};
pub use srt::SrtTransport;
pub use traits::MediaTransport;
pub use types::{
    build_active_uri, NetworkImpairment, ReceivedMedia, RtspConfig, RtspOpenAuth,
    RtspTransportMode, RtspVersionPolicy, SrtConfig, StreamSessionInfo, StreamingProtocol,
    TransportConfig, TransportStats, WebRtcConfig, WebRtcCongestionControl, WebRtcJitterTarget,
};
pub use usb_adb::{parse_adb_devices_output, AdbDeviceInfo, UsbAdbManager};
pub use webrtc::WebRtcTransport;

use thiserror::Error;

/// Unified error type for `koestream-transport`.
#[derive(Debug, Error)]
pub enum TransportError {
    #[error("I/O error: {0}")]
    Io(#[from] std::io::Error),

    #[error("crypto error: {0}")]
    Crypto(#[from] koestream_crypto::CryptoError),

    #[error("media error: {0}")]
    Media(#[from] koestream_media::MediaError),

    #[error("TLS error: {0}")]
    Tls(String),

    #[error("authentication required: {0}")]
    AuthRequired(String),

    #[error("forbidden: {0}")]
    Forbidden(String),

    #[error("protocol error: {0}")]
    Protocol(String),

    #[error("RTSP error {status}: {reason}")]
    Rtsp { status: u16, reason: String },

    #[error("WebRTC error: {0}")]
    WebRtc(String),

    #[error("SRT error: {0}")]
    Srt(String),

    #[error("discovery error: {0}")]
    Discovery(String),

    #[error("ADB error: {0}")]
    Adb(String),

    #[error("file transfer error: {0}")]
    FileTransfer(String),

    #[error("timeout: {0}")]
    Timeout(String),

    #[error("transport is closed")]
    Closed,

    #[error("invalid configuration: {0}")]
    InvalidConfig(String),
}

use thiserror::Error;

/// Errors returned by `koestream-media` operations.
#[derive(Debug, Error)]
pub enum MediaError {
    #[error("invalid RTP packet: {0}")]
    InvalidRtpPacket(String),

    #[error("invalid Annex-B bitstream: {0}")]
    InvalidAnnexB(String),

    #[error("unsupported codec: {0}")]
    UnsupportedCodec(String),

    #[error("Opus codec error: {0}")]
    OpusError(String),

    #[error("MPEG-TS error: {0}")]
    MpegTsError(String),

    #[error("color conversion error: {0}")]
    ColorConversionError(String),

    #[error("buffer too small: expected at least {expected} bytes, got {actual}")]
    BufferTooSmall { expected: usize, actual: usize },

    #[error("media device error: {0}")]
    DeviceError(String),

    #[error("decoder error: {0}")]
    DecoderError(String),

    #[error("I/O error: {0}")]
    IoError(String),
}

impl From<std::io::Error> for MediaError {
    fn from(err: std::io::Error) -> Self {
        Self::IoError(err.to_string())
    }
}

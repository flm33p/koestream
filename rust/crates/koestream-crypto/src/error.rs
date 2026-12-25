use thiserror::Error;

/// Errors returned by `koestream-crypto` operations.
#[derive(Debug, Error)]
pub enum CryptoError {
    #[error("invalid key length: expected {expected} bytes, got {actual}")]
    InvalidKeyLength { expected: usize, actual: usize },

    #[error("invalid hex encoding: {0}")]
    InvalidHex(String),

    #[error("invalid base64 encoding: {0}")]
    InvalidBase64(String),

    #[error("ML-KEM-768 encapsulation key commitment mismatch")]
    CommitmentMismatch,

    #[error("rejected low-order X25519 public key (all-zero shared secret)")]
    LowOrderPublicKey,

    #[error("unknown or untrusted peer: {0}")]
    UnknownPeer(String),

    #[error("peer authentication failed")]
    AuthenticationFailed,

    #[error("replay attack detected: nonce or sequence already consumed")]
    ReplayDetected,

    #[error("invalid encrypted packet: {0}")]
    InvalidPacket(String),

    #[error("AEAD encryption failed")]
    AeadEncryptFailed,

    #[error("AEAD decryption/authentication failed")]
    AeadDecryptFailed,

    #[error("key rotation required: packet epoch limit reached")]
    KeyRotationRequired,

    #[error("invalid QR pairing payload: {0}")]
    InvalidQrPayload(String),

    #[error("TLS error: {0}")]
    TlsError(String),

    #[error("keystore error: {0}")]
    KeystoreError(String),

    #[error("serialization error: {0}")]
    SerializationError(String),
}

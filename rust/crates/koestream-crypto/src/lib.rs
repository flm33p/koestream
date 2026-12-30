//! `koestream-crypto` — Hybrid Post-Quantum cryptography for KoeStream.
//!
//! Provides:
//! - Hybrid `X25519 + ML-KEM-768` (FIPS 203) key agreement with `HKDF-SHA256`.
//! - `ChaCha20-Poly1305` AEAD media/clipboard encryption with re-keying and replay protection.
//! - `HMAC-SHA256` challenge-response authentication with a bounded replay-nonce cache.
//! - Compact `koestream://pair?data=...` QR payloads carrying ML-KEM-768 SHA-256 commitments.
//! - `rustls` TLS 1.3 PQC (`X25519MLKEM768`) server/client configurations.
//! - Cross-platform OS-native secret persistence (Windows DPAPI, Linux Secret Service, Android callback).

pub mod aead;
pub mod auth;
pub mod error;
pub mod hybrid_pqc;
pub mod keystore;
pub mod pairing;
pub mod service;
pub mod tls;
pub mod types;

pub use aead::{
    decrypt_clipboard_text, decrypt_generic_payload, encrypt_clipboard_text,
    encrypt_generic_payload, MediaCipher, MediaFrameHeader, ReplayWindow, StreamChunkCipher,
    MAX_EPOCH_DURATION, MAX_PACKETS_PER_EPOCH, MIN_PACKET_LEN, NONCE_LEN, TAG_LEN,
};
pub use auth::{
    generate_challenge_nonce, sign_challenge, ChallengeAuthenticator, SessionTokenEntry,
    SessionTokenStore, MAX_TRACKED_NONCES,
};
pub use error::CryptoError;
pub use hybrid_pqc::{
    compute_six_digit_sas, initiate_hybrid_handshake, verify_mlkem768_commitment,
    HybridHandshakeInit, NodeIdentity, MLKEM768_CT_LEN, MLKEM768_EK_LEN, PQC_HKDF_SALT,
    X25519_KEY_LEN,
};
#[cfg(target_os = "linux")]
pub use keystore::LinuxKeyringStore;
#[cfg(target_os = "windows")]
pub use keystore::WindowsDpapiStore;
pub use keystore::{
    default_os_store, CallbackSecretStore, EncryptedFileSecretStore, IdentityStore,
    MemorySecretStore, SecretStore,
};
pub use pairing::{generate_pairing_token_128bit, generate_six_digit_otp, QrPairingPayload};
pub use service::{CryptoService, PeerPairingInfo};
pub use tls::{
    build_pqc_client_config, build_pqc_server_config, generate_self_signed_peer_cert,
    pqc_crypto_provider, PeerCertificate,
};
pub use types::{FrameType, IdentityPublicKeys, SecurityMode, SessionKeys, TrustedPeer};

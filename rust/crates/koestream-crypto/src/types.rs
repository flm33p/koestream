use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use base64::Engine;
use hkdf::Hkdf;
use serde::{Deserialize, Serialize};
use sha2::Sha256;
use zeroize::{Zeroize, ZeroizeOnDrop};

use crate::error::CryptoError;

/// Security mode governing a streaming session.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SecurityMode {
    /// Compatible with external clients (OBS, VLC, FFmpeg, WebRTC browsers).
    Open,
    /// Strictly KoeStream-to-KoeStream with hybrid PQC + mutual pairing.
    ZeroTrustPqc,
}

/// Media frame type encoded in the first byte of the AEAD nonce.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
#[repr(u8)]
pub enum FrameType {
    VideoKeyframe = 1,
    VideoDelta = 2,
    Audio = 3,
    Control = 4,
    Generic = 5,
}

impl TryFrom<u8> for FrameType {
    type Error = CryptoError;

    fn try_from(value: u8) -> Result<Self, Self::Error> {
        match value {
            1 => Ok(Self::VideoKeyframe),
            2 => Ok(Self::VideoDelta),
            3 => Ok(Self::Audio),
            4 => Ok(Self::Control),
            5 => Ok(Self::Generic),
            other => Err(CryptoError::InvalidPacket(format!(
                "unknown frame type byte: {other}"
            ))),
        }
    }
}

/// Persistent record of a mutually paired and trusted remote peer.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct TrustedPeer {
    pub peer_id: String,
    pub computer_name: String,
    pub x25519_public_key_hex: String,
    pub mlkem768_public_key_hash_hex: String,
    pub fingerprint: String,
    pub paired_at_iso: String,
    pub pairing_code: String,
    pub host_ip: String,
    pub signaling_port: u16,
}

/// Public key material belonging to a local node identity.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct IdentityPublicKeys {
    pub x25519_pub: [u8; 32],
    pub mlkem768_ek: Vec<u8>,
    pub mlkem768_pub_hash: [u8; 32],
}

/// Domain-separated ephemeral session keys derived from a hybrid PQC handshake.
#[derive(Debug, Clone, PartialEq, Eq, Zeroize, ZeroizeOnDrop)]
pub struct SessionKeys {
    pub master_key: [u8; 32],
    pub auth_key: [u8; 32],
    pub media_key: [u8; 32],
    pub control_key: [u8; 32],
    /// 32-character URL-safe base64 passphrase derived for SRT AES-256 gating.
    pub srt_passphrase: String,
    /// Ephemeral `koestream:<24-hex>` stream ID for SRT caller gating.
    pub srt_stream_id: String,
}

impl SessionKeys {
    /// Derives domain-separated subkeys from a 32-byte master key via HKDF-SHA256.
    pub fn derive_from_master(master_key: [u8; 32]) -> Result<Self, CryptoError> {
        let hkdf = Hkdf::<Sha256>::new(Some(b"koestream-session-keys-v1"), &master_key);

        let mut auth_key = [0u8; 32];
        let mut media_key = [0u8; 32];
        let mut control_key = [0u8; 32];
        let mut srt_material = [0u8; 36];

        hkdf.expand(b"koestream-session-auth-v1", &mut auth_key)
            .map_err(|_| CryptoError::AeadEncryptFailed)?;
        hkdf.expand(b"koestream-session-media-v1", &mut media_key)
            .map_err(|_| CryptoError::AeadEncryptFailed)?;
        hkdf.expand(b"koestream-session-control-v1", &mut control_key)
            .map_err(|_| CryptoError::AeadEncryptFailed)?;
        hkdf.expand(b"koestream-session-srt-v1", &mut srt_material)
            .map_err(|_| CryptoError::AeadEncryptFailed)?;

        // 24 bytes -> exactly 32 URL-safe base64 chars (no padding).
        let srt_passphrase = URL_SAFE_NO_PAD.encode(&srt_material[..24]);
        let srt_stream_id = format!("koestream:{}", hex::encode(&srt_material[24..36]));
        srt_material.zeroize();

        Ok(Self {
            master_key,
            auth_key,
            media_key,
            control_key,
            srt_passphrase,
            srt_stream_id,
        })
    }
}

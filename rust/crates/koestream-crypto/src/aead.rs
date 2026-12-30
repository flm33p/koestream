use std::time::{Duration, Instant};

use chacha20poly1305::aead::{Aead, Payload};
use chacha20poly1305::{ChaCha20Poly1305, KeyInit, Nonce};
use rand::rngs::OsRng;
use rand::RngCore;
use zeroize::Zeroizing;

use crate::error::CryptoError;
use crate::types::FrameType;

/// Nonce length in bytes for ChaCha20-Poly1305.
pub const NONCE_LEN: usize = 12;
/// Poly1305 authentication tag length in bytes.
pub const TAG_LEN: usize = 16;
/// Minimum encrypted packet length (`nonce + tag`).
pub const MIN_PACKET_LEN: usize = NONCE_LEN + TAG_LEN;
/// Maximum packets encrypted under a single key epoch ($2^{24}$).
pub const MAX_PACKETS_PER_EPOCH: u64 = 1 << 24;
/// Maximum lifetime of a single key epoch (1 hour).
pub const MAX_EPOCH_DURATION: Duration = Duration::from_secs(3600);

/// Parsed header encoded inside the 12-byte AEAD nonce.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct MediaFrameHeader {
    pub frame_type: FrameType,
    pub flags: u8,
    pub key_epoch: u16,
    pub sequence: u64,
}

impl MediaFrameHeader {
    /// Encodes the header into a 12-byte big-endian nonce:
    /// `[frame_type(1B), flags(1B), key_epoch(2B), sequence(8B)]`.
    pub fn to_nonce(&self) -> [u8; NONCE_LEN] {
        let mut nonce = [0u8; NONCE_LEN];
        nonce[0] = self.frame_type as u8;
        nonce[1] = self.flags;
        nonce[2..4].copy_from_slice(&self.key_epoch.to_be_bytes());
        nonce[4..12].copy_from_slice(&self.sequence.to_be_bytes());
        nonce
    }

    /// Parses a header from a 12-byte nonce.
    pub fn from_nonce(nonce: &[u8; NONCE_LEN]) -> Result<Self, CryptoError> {
        let frame_type = FrameType::try_from(nonce[0])?;
        let flags = nonce[1];
        let key_epoch = u16::from_be_bytes([nonce[2], nonce[3]]);
        let sequence = u64::from_be_bytes([
            nonce[4], nonce[5], nonce[6], nonce[7], nonce[8], nonce[9], nonce[10], nonce[11],
        ]);
        Ok(Self {
            frame_type,
            flags,
            key_epoch,
            sequence,
        })
    }
}

/// 64-packet sliding-window replay protector scoped to the active key epoch.
#[derive(Debug, Clone, Default)]
pub struct ReplayWindow {
    initialized: bool,
    current_epoch: u16,
    highest_seq: u64,
    bitmap: u64,
}

impl ReplayWindow {
    /// Creates an empty replay window.
    pub fn new() -> Self {
        Self::default()
    }

    /// Checks whether `(epoch, seq)` is fresh and records it if accepted.
    pub fn check_and_accept(&mut self, epoch: u16, seq: u64) -> Result<(), CryptoError> {
        if !self.initialized {
            self.initialized = true;
            self.current_epoch = epoch;
            self.highest_seq = seq;
            self.bitmap = 1;
            return Ok(());
        }

        if epoch < self.current_epoch {
            return Err(CryptoError::ReplayDetected);
        }

        if epoch > self.current_epoch {
            self.current_epoch = epoch;
            self.highest_seq = seq;
            self.bitmap = 1;
            return Ok(());
        }

        if seq > self.highest_seq {
            let shift = seq - self.highest_seq;
            if shift >= 64 {
                self.bitmap = 1;
            } else {
                self.bitmap = (self.bitmap << shift) | 1;
            }
            self.highest_seq = seq;
            Ok(())
        } else {
            let diff = self.highest_seq - seq;
            if diff >= 64 {
                return Err(CryptoError::ReplayDetected);
            }
            let mask = 1u64 << diff;
            if (self.bitmap & mask) != 0 {
                return Err(CryptoError::ReplayDetected);
            }
            self.bitmap |= mask;
            Ok(())
        }
    }
}

/// Stateful ChaCha20-Poly1305 AEAD media frame cipher with epoch tracking and replay protection.
pub struct MediaCipher {
    key: Zeroizing<[u8; 32]>,
    cipher: ChaCha20Poly1305,
    key_epoch: u16,
    tx_seq: u64,
    epoch_started_at: Instant,
    replay_window: ReplayWindow,
}

impl MediaCipher {
    /// Creates a new cipher starting at epoch 0 and sequence 0.
    pub fn new(key: [u8; 32]) -> Self {
        let cipher = ChaCha20Poly1305::new((&key).into());
        Self {
            key: Zeroizing::new(key),
            cipher,
            key_epoch: 0,
            tx_seq: 0,
            epoch_started_at: Instant::now(),
            replay_window: ReplayWindow::new(),
        }
    }

    /// Returns the active key epoch.
    pub fn key_epoch(&self) -> u16 {
        self.key_epoch
    }

    /// Returns the next transmit sequence number.
    pub fn tx_sequence(&self) -> u64 {
        self.tx_seq
    }

    /// Returns `true` when the epoch packet limit or duration limit has been reached.
    pub fn needs_rekey(&self) -> bool {
        self.tx_seq >= MAX_PACKETS_PER_EPOCH
            || self.epoch_started_at.elapsed() >= MAX_EPOCH_DURATION
    }

    /// Rotates to a new 32-byte key, increments the epoch, and resets the sequence counter.
    pub fn rekey(&mut self, new_key: [u8; 32]) -> u16 {
        self.key = Zeroizing::new(new_key);
        self.cipher = ChaCha20Poly1305::new((&*self.key).into());
        self.key_epoch = self.key_epoch.wrapping_add(1);
        self.tx_seq = 0;
        self.epoch_started_at = Instant::now();
        self.key_epoch
    }

    /// Encrypts a media frame into a newly allocated packet: `nonce (12B) || ciphertext || tag (16B)`.
    pub fn encrypt_media_frame(
        &mut self,
        frame_type: FrameType,
        flags: u8,
        payload: &[u8],
    ) -> Result<Vec<u8>, CryptoError> {
        let mut out = Vec::with_capacity(MIN_PACKET_LEN + payload.len());
        self.encrypt_media_frame_into(frame_type, flags, payload, &mut out)?;
        Ok(out)
    }

    /// Encrypts a media frame into a caller-provided reusable buffer.
    pub fn encrypt_media_frame_into(
        &mut self,
        frame_type: FrameType,
        flags: u8,
        payload: &[u8],
        out: &mut Vec<u8>,
    ) -> Result<(), CryptoError> {
        if self.tx_seq >= MAX_PACKETS_PER_EPOCH {
            return Err(CryptoError::KeyRotationRequired);
        }

        let header = MediaFrameHeader {
            frame_type,
            flags,
            key_epoch: self.key_epoch,
            sequence: self.tx_seq,
        };
        let nonce_bytes = header.to_nonce();
        let nonce = Nonce::from_slice(&nonce_bytes);

        let ciphertext = self
            .cipher
            .encrypt(
                nonce,
                Payload {
                    msg: payload,
                    aad: &nonce_bytes,
                },
            )
            .map_err(|_| CryptoError::AeadEncryptFailed)?;

        out.clear();
        out.reserve(NONCE_LEN + ciphertext.len());
        out.extend_from_slice(&nonce_bytes);
        out.extend_from_slice(&ciphertext);

        self.tx_seq += 1;
        Ok(())
    }

    /// Decrypts and authenticates a packet, optionally enforcing the sliding replay window
    /// strictly *after* AEAD authentication succeeds.
    pub fn decrypt_media_frame(
        &mut self,
        packet: &[u8],
        enforce_replay: bool,
    ) -> Result<(MediaFrameHeader, Vec<u8>), CryptoError> {
        let (header, plaintext) = self.decrypt_media_frame_stateless(packet)?;
        if enforce_replay {
            self.replay_window
                .check_and_accept(header.key_epoch, header.sequence)?;
        }
        Ok((header, plaintext))
    }

    /// Decrypts and authenticates a packet without mutating the replay window.
    pub fn decrypt_media_frame_stateless(
        &self,
        packet: &[u8],
    ) -> Result<(MediaFrameHeader, Vec<u8>), CryptoError> {
        if packet.len() < MIN_PACKET_LEN {
            return Err(CryptoError::InvalidPacket(format!(
                "encrypted packet too short: {} bytes (min {MIN_PACKET_LEN})",
                packet.len()
            )));
        }

        let nonce_bytes: [u8; NONCE_LEN] = packet[..NONCE_LEN]
            .try_into()
            .map_err(|_| CryptoError::InvalidPacket("invalid nonce slice".into()))?;
        let header = MediaFrameHeader::from_nonce(&nonce_bytes)?;
        let nonce = Nonce::from_slice(&nonce_bytes);

        let plaintext = self
            .cipher
            .decrypt(
                nonce,
                Payload {
                    msg: &packet[NONCE_LEN..],
                    aad: &nonce_bytes,
                },
            )
            .map_err(|_| CryptoError::AeadDecryptFailed)?;

        Ok((header, plaintext))
    }

    /// Forces the internal sequence counter (exposed solely for unit tests).
    #[cfg(test)]
    pub(crate) fn set_tx_sequence_for_test(&mut self, seq: u64) {
        self.tx_seq = seq;
    }
}

/// Encrypts an arbitrary binary payload using a random 12-byte OS nonce.
pub fn encrypt_generic_payload(key: &[u8; 32], payload: &[u8]) -> Result<Vec<u8>, CryptoError> {
    let cipher = ChaCha20Poly1305::new(key.into());
    let mut nonce_bytes = [0u8; NONCE_LEN];
    OsRng.fill_bytes(&mut nonce_bytes);
    let nonce = Nonce::from_slice(&nonce_bytes);

    let ciphertext = cipher
        .encrypt(
            nonce,
            Payload {
                msg: payload,
                aad: &nonce_bytes,
            },
        )
        .map_err(|_| CryptoError::AeadEncryptFailed)?;

    let mut out = Vec::with_capacity(NONCE_LEN + ciphertext.len());
    out.extend_from_slice(&nonce_bytes);
    out.extend_from_slice(&ciphertext);
    Ok(out)
}

/// Decrypts and authenticates a packet produced by [`encrypt_generic_payload`].
pub fn decrypt_generic_payload(key: &[u8; 32], packet: &[u8]) -> Result<Vec<u8>, CryptoError> {
    if packet.len() < MIN_PACKET_LEN {
        return Err(CryptoError::InvalidPacket(format!(
            "encrypted packet too short: {} bytes (min {MIN_PACKET_LEN})",
            packet.len()
        )));
    }
    let cipher = ChaCha20Poly1305::new(key.into());
    let nonce_bytes = &packet[..NONCE_LEN];
    let nonce = Nonce::from_slice(nonce_bytes);

    cipher
        .decrypt(
            nonce,
            Payload {
                msg: &packet[NONCE_LEN..],
                aad: nonce_bytes,
            },
        )
        .map_err(|_| CryptoError::AeadDecryptFailed)
}

/// Encrypts UTF-8 clipboard text and returns a lowercase hex string.
pub fn encrypt_clipboard_text(key: &[u8; 32], text: &str) -> Result<String, CryptoError> {
    let packet = encrypt_generic_payload(key, text.as_bytes())?;
    Ok(hex::encode(packet))
}

/// Reusable ChaCha20-Poly1305 AEAD cipher for high-throughput file streaming.
///
/// Uses a single random 4-byte transfer prefix combined with a strictly monotonic
/// 8-byte big-endian chunk index as the 12-byte nonce, authenticating the nonce
/// as AAD to prevent chunk reordering, replay, or truncation.
pub struct StreamChunkCipher {
    cipher: ChaCha20Poly1305,
    prefix: Option<[u8; 4]>,
}

impl StreamChunkCipher {
    /// Creates a sender cipher with a fresh random 4-byte transfer prefix.
    pub fn new_sender(key: &[u8; 32]) -> Self {
        let mut prefix = [0u8; 4];
        OsRng.fill_bytes(&mut prefix);
        Self {
            cipher: ChaCha20Poly1305::new(key.into()),
            prefix: Some(prefix),
        }
    }

    /// Creates a receiver cipher that locks onto the prefix observed in chunk 0.
    pub fn new_receiver(key: &[u8; 32]) -> Self {
        Self {
            cipher: ChaCha20Poly1305::new(key.into()),
            prefix: None,
        }
    }

    /// Encrypts `plaintext` for `chunk_idx` into `out` (`nonce(12B) || ciphertext || tag(16B)`).
    pub fn encrypt_into(
        &self,
        chunk_idx: u64,
        plaintext: &[u8],
        out: &mut Vec<u8>,
    ) -> Result<(), CryptoError> {
        let prefix = self.prefix.ok_or_else(|| {
            CryptoError::InvalidPacket("stream sender missing nonce prefix".into())
        })?;
        let mut nonce_bytes = [0u8; NONCE_LEN];
        nonce_bytes[..4].copy_from_slice(&prefix);
        nonce_bytes[4..12].copy_from_slice(&chunk_idx.to_be_bytes());
        let nonce = Nonce::from_slice(&nonce_bytes);

        let ciphertext = self
            .cipher
            .encrypt(
                nonce,
                Payload {
                    msg: plaintext,
                    aad: &nonce_bytes,
                },
            )
            .map_err(|_| CryptoError::AeadEncryptFailed)?;

        out.clear();
        out.reserve(NONCE_LEN + ciphertext.len());
        out.extend_from_slice(&nonce_bytes);
        out.extend_from_slice(&ciphertext);
        Ok(())
    }

    /// Decrypts `packet` and verifies it matches `expected_chunk_idx` and the locked transfer prefix.
    pub fn decrypt_expected(
        &mut self,
        expected_chunk_idx: u64,
        packet: &[u8],
    ) -> Result<Vec<u8>, CryptoError> {
        if packet.len() < MIN_PACKET_LEN {
            return Err(CryptoError::InvalidPacket(format!(
                "encrypted stream chunk too short: {} bytes (min {MIN_PACKET_LEN})",
                packet.len()
            )));
        }
        let nonce_bytes: [u8; NONCE_LEN] = packet[..NONCE_LEN]
            .try_into()
            .map_err(|_| CryptoError::InvalidPacket("invalid stream chunk nonce slice".into()))?;
        let obs_prefix: [u8; 4] = [
            nonce_bytes[0],
            nonce_bytes[1],
            nonce_bytes[2],
            nonce_bytes[3],
        ];
        let obs_idx = u64::from_be_bytes([
            nonce_bytes[4],
            nonce_bytes[5],
            nonce_bytes[6],
            nonce_bytes[7],
            nonce_bytes[8],
            nonce_bytes[9],
            nonce_bytes[10],
            nonce_bytes[11],
        ]);
        if obs_idx != expected_chunk_idx {
            return Err(CryptoError::ReplayDetected);
        }
        match self.prefix {
            Some(expected_prefix) if expected_prefix != obs_prefix => {
                return Err(CryptoError::ReplayDetected);
            }
            None => {
                self.prefix = Some(obs_prefix);
            }
            _ => {}
        }
        let nonce = Nonce::from_slice(&nonce_bytes);
        self.cipher
            .decrypt(
                nonce,
                Payload {
                    msg: &packet[NONCE_LEN..],
                    aad: &nonce_bytes,
                },
            )
            .map_err(|_| CryptoError::AeadDecryptFailed)
    }
}

/// Decrypts a hex-encoded clipboard payload produced by [`encrypt_clipboard_text`].
pub fn decrypt_clipboard_text(key: &[u8; 32], cipher_hex: &str) -> Result<String, CryptoError> {
    let bytes =
        hex::decode(cipher_hex.trim()).map_err(|e| CryptoError::InvalidHex(e.to_string()))?;
    let plaintext = decrypt_generic_payload(key, &bytes)?;
    String::from_utf8(plaintext)
        .map_err(|e| CryptoError::InvalidPacket(format!("invalid UTF-8 clipboard text: {e}")))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn replay_window_accepts_out_of_order_and_blocks_duplicates() {
        let mut window = ReplayWindow::new();
        assert!(window.check_and_accept(0, 10).is_ok());
        assert!(window.check_and_accept(0, 8).is_ok());
        assert!(window.check_and_accept(0, 10).is_err());
        assert!(window.check_and_accept(0, 8).is_err());
        assert!(window.check_and_accept(0, 74).is_ok());
        assert!(window.check_and_accept(0, 10).is_err());
        // Epoch bump resets window safely.
        assert!(window.check_and_accept(1, 0).is_ok());
        assert!(window.check_and_accept(0, 100).is_err());
    }

    #[test]
    fn media_cipher_enforces_epoch_limit_and_rekey() {
        let mut tx = MediaCipher::new([0x11u8; 32]);
        tx.set_tx_sequence_for_test(MAX_PACKETS_PER_EPOCH);
        assert!(tx.needs_rekey());
        assert!(matches!(
            tx.encrypt_media_frame(FrameType::Audio, 0, b"pcm"),
            Err(CryptoError::KeyRotationRequired)
        ));

        let new_epoch = tx.rekey([0x22u8; 32]);
        assert_eq!(new_epoch, 1);
        assert_eq!(tx.tx_sequence(), 0);
        assert!(!tx.needs_rekey());
        assert!(tx.encrypt_media_frame(FrameType::Audio, 0, b"pcm").is_ok());
    }
}

use base64::engine::general_purpose::{URL_SAFE, URL_SAFE_NO_PAD};
use base64::Engine;
use rand::rngs::OsRng;
use rand::{Rng, RngCore};
use serde::{Deserialize, Serialize};

use crate::error::CryptoError;

const UNIVERSAL_QR_PREFIX: &str = "https://koestream.flm33p.com/pair#data=";
const ACCEPTED_QR_PREFIXES: &[&str] = &[
    "https://koestream.flm33p.com/pair#data=",
    "https://koestream.flm33p.com/pair/#data=",
    "https://koestream.flm33p.com/pair?data=",
    "https://koestream.flm33p.com/pair/?data=",
    "koestream://pair?data=",
    "koestream://pair#data=",
];

fn default_version() -> u8 {
    2
}

/// Compact QR pairing payload embedding X25519 pubkey + SHA-256 commitment of ML-KEM-768 key.
///
/// The full 1,184-byte ML-KEM-768 encapsulation key is transmitted during the
/// first TLS/control handshake packet and verified against `mlkem768_pub_hash_hex`,
/// keeping the QR code compact and fast to scan on mobile cameras.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct QrPairingPayload {
    #[serde(rename = "v", default = "default_version")]
    pub version: u8,
    #[serde(rename = "id")]
    pub peer_id: String,
    #[serde(rename = "name")]
    pub computer_name: String,
    #[serde(rename = "ips")]
    pub local_ips: Vec<String>,
    #[serde(rename = "port")]
    pub signaling_port: u16,
    #[serde(rename = "pub")]
    pub x25519_pub_hex: String,
    #[serde(rename = "pqc")]
    pub mlkem768_pub_hash_hex: String,
    #[serde(rename = "otp")]
    pub otp_token: String,
}

impl QrPairingPayload {
    /// Validates all payload fields before encoding or trusting.
    pub fn validate(&self) -> Result<(), CryptoError> {
        if self.peer_id.trim().is_empty() {
            return Err(CryptoError::InvalidQrPayload("empty peer_id".into()));
        }
        if self.otp_token.trim().is_empty() {
            return Err(CryptoError::InvalidQrPayload("empty otp_token".into()));
        }
        if self.signaling_port == 0 {
            return Err(CryptoError::InvalidQrPayload(
                "signaling_port must be > 0".into(),
            ));
        }
        decode_hex_32(&self.x25519_pub_hex, "x25519_pub_hex")?;
        decode_hex_32(&self.mlkem768_pub_hash_hex, "mlkem768_pub_hash_hex")?;
        Ok(())
    }

    /// Encodes this payload into a universal HTTPS QR URI whose `#data=` fragment
    /// is never sent to the remote web server.
    pub fn to_qr_uri(&self) -> Result<String, CryptoError> {
        self.validate()?;
        let json =
            serde_json::to_vec(self).map_err(|e| CryptoError::SerializationError(e.to_string()))?;
        let encoded = URL_SAFE_NO_PAD.encode(json);
        Ok(format!("{UNIVERSAL_QR_PREFIX}{encoded}"))
    }

    /// Parses and validates a universal HTTPS or legacy `koestream://pair` QR URI.
    pub fn parse_qr_uri(raw: &str) -> Result<Self, CryptoError> {
        let trimmed = raw.trim();
        let data = ACCEPTED_QR_PREFIXES
            .iter()
            .find_map(|prefix| trimmed.strip_prefix(prefix))
            .ok_or_else(|| {
                CryptoError::InvalidQrPayload(
                    "URI must start with https://koestream.flm33p.com/pair#data= or koestream://pair?data=".into(),
                )
            })?;
        if data.is_empty() {
            return Err(CryptoError::InvalidQrPayload("empty data parameter".into()));
        }
        let decoded = URL_SAFE_NO_PAD
            .decode(data)
            .or_else(|_| URL_SAFE.decode(data))
            .map_err(|e| CryptoError::InvalidBase64(e.to_string()))?;
        let payload: Self = serde_json::from_slice(&decoded)
            .map_err(|e| CryptoError::InvalidQrPayload(e.to_string()))?;
        payload.validate()?;
        Ok(payload)
    }

    /// Decodes the 32-byte X25519 public key.
    pub fn x25519_pub_bytes(&self) -> Result<[u8; 32], CryptoError> {
        decode_hex_32(&self.x25519_pub_hex, "x25519_pub_hex")
    }

    /// Decodes the 32-byte SHA-256 ML-KEM-768 commitment.
    pub fn mlkem768_commitment_bytes(&self) -> Result<[u8; 32], CryptoError> {
        decode_hex_32(&self.mlkem768_pub_hash_hex, "mlkem768_pub_hash_hex")
    }
}

/// Generates a uniform random 6-digit OTP pairing code (`100000`..=`999999`).
pub fn generate_six_digit_otp() -> String {
    let code: u32 = OsRng.gen_range(100_000..=999_999);
    code.to_string()
}

/// Generates a random 128-bit hex pairing token.
pub fn generate_pairing_token_128bit() -> String {
    let mut bytes = [0u8; 16];
    OsRng.fill_bytes(&mut bytes);
    hex::encode(bytes)
}

pub(crate) fn decode_hex_32(input: &str, field: &str) -> Result<[u8; 32], CryptoError> {
    let bytes =
        hex::decode(input.trim()).map_err(|e| CryptoError::InvalidHex(format!("{field}: {e}")))?;
    bytes
        .try_into()
        .map_err(|v: Vec<u8>| CryptoError::InvalidKeyLength {
            expected: 32,
            actual: v.len(),
        })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample_payload() -> QrPairingPayload {
        QrPairingPayload {
            version: 2,
            peer_id: "pc-1".into(),
            computer_name: "Studio PC".into(),
            local_ips: vec!["192.168.1.10".into()],
            signaling_port: 8767,
            x25519_pub_hex: "aa".repeat(32),
            mlkem768_pub_hash_hex: "bb".repeat(32),
            otp_token: "123456".into(),
        }
    }

    #[test]
    fn universal_and_legacy_qr_uris_round_trip() {
        let payload = sample_payload();
        let uri = payload.to_qr_uri().unwrap();
        assert!(uri.starts_with("https://koestream.flm33p.com/pair#data="));
        assert_eq!(QrPairingPayload::parse_qr_uri(&uri).unwrap(), payload);

        let b64 = uri.split("#data=").nth(1).unwrap();
        let legacy = format!("koestream://pair?data={b64}");
        assert_eq!(QrPairingPayload::parse_qr_uri(&legacy).unwrap(), payload);
        let slash = format!("https://koestream.flm33p.com/pair/#data={b64}");
        assert_eq!(QrPairingPayload::parse_qr_uri(&slash).unwrap(), payload);
    }
}

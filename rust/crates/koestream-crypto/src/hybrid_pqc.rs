use hkdf::Hkdf;
use ml_kem::kem::{Decapsulate, DecapsulationKey, Encapsulate, EncapsulationKey};
use ml_kem::{Encoded, EncodedSizeUser, KemCore, MlKem768, MlKem768Params};
use rand::rngs::OsRng;
use rand::RngCore;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use subtle::ConstantTimeEq;
use x25519_dalek::{EphemeralSecret, PublicKey, StaticSecret};
use zeroize::{Zeroize, Zeroizing};

use crate::error::CryptoError;
use crate::types::{IdentityPublicKeys, SessionKeys};

/// Length in bytes of an X25519 public or secret key.
pub const X25519_KEY_LEN: usize = 32;
/// Length in bytes of an ML-KEM-768 encapsulation (public) key (FIPS 203).
pub const MLKEM768_EK_LEN: usize = 1184;
/// Length in bytes of an ML-KEM-768 ciphertext (FIPS 203).
pub const MLKEM768_CT_LEN: usize = 1088;
/// HKDF salt for hybrid PQC key agreement.
pub const PQC_HKDF_SALT: &[u8] = b"koestream-pqc-v1-salt";

/// Local node cryptographic identity combining X25519 and ML-KEM-768 keys.
pub struct NodeIdentity {
    master_seed: Zeroizing<[u8; 32]>,
    x25519_secret: StaticSecret,
    x25519_public: PublicKey,
    mlkem_dk: DecapsulationKey<MlKem768Params>,
    mlkem_ek: EncapsulationKey<MlKem768Params>,
    mlkem_ek_bytes: Vec<u8>,
    mlkem_commitment: [u8; 32],
}

impl std::fmt::Debug for NodeIdentity {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("NodeIdentity")
            .field("x25519_public", &hex::encode(self.x25519_public.as_bytes()))
            .field("mlkem_commitment", &hex::encode(self.mlkem_commitment))
            .finish_non_exhaustive()
    }
}

impl NodeIdentity {
    /// Generates a fresh random identity using the OS CSPRNG.
    pub fn generate() -> Self {
        let mut seed = [0u8; 32];
        OsRng.fill_bytes(&mut seed);
        let identity = Self::from_master_seed(seed);
        seed.zeroize();
        identity
    }

    /// Deterministically constructs an identity from a 32-byte master seed.
    ///
    /// Uses domain-separated HKDF-SHA256 expansion so the same seed always
    /// yields the exact same X25519 and ML-KEM-768 keypairs across restarts.
    pub fn from_master_seed(seed: [u8; 32]) -> Self {
        let hkdf = Hkdf::<Sha256>::new(Some(b"koestream-identity-v1"), &seed);

        let mut x25519_bytes = Zeroizing::new([0u8; 32]);
        let mut mlkem_d = Zeroizing::new([0u8; 32]);
        let mut mlkem_z = Zeroizing::new([0u8; 32]);

        hkdf.expand(b"x25519-static-secret", &mut *x25519_bytes)
            .expect("32-byte HKDF expansion cannot fail");
        hkdf.expand(b"mlkem768-seed-d", &mut *mlkem_d)
            .expect("32-byte HKDF expansion cannot fail");
        hkdf.expand(b"mlkem768-seed-z", &mut *mlkem_z)
            .expect("32-byte HKDF expansion cannot fail");

        let x25519_secret = StaticSecret::from(*x25519_bytes);
        let x25519_public = PublicKey::from(&x25519_secret);

        let (mlkem_dk, mlkem_ek) =
            MlKem768::generate_deterministic(&(*mlkem_d).into(), &(*mlkem_z).into());
        let mlkem_ek_bytes = mlkem_ek.as_bytes().as_slice().to_vec();
        let mlkem_commitment = sha256_bytes(&mlkem_ek_bytes);

        Self {
            master_seed: Zeroizing::new(seed),
            x25519_secret,
            x25519_public,
            mlkem_dk,
            mlkem_ek,
            mlkem_ek_bytes,
            mlkem_commitment,
        }
    }

    /// Returns the 32-byte master seed for encrypted persistence in an OS keystore.
    pub fn master_seed(&self) -> &[u8; 32] {
        &self.master_seed
    }

    /// Returns the public key bundle safe to share with peers.
    pub fn public_keys(&self) -> IdentityPublicKeys {
        IdentityPublicKeys {
            x25519_pub: *self.x25519_public.as_bytes(),
            mlkem768_ek: self.mlkem_ek_bytes.clone(),
            mlkem768_pub_hash: self.mlkem_commitment,
        }
    }

    /// Raw 32-byte X25519 public key.
    pub fn x25519_public_bytes(&self) -> [u8; 32] {
        *self.x25519_public.as_bytes()
    }

    /// Lowercase hex encoding of the 32-byte X25519 public key.
    pub fn x25519_public_hex(&self) -> String {
        hex::encode(self.x25519_public.as_bytes())
    }

    /// Raw ML-KEM-768 encapsulation key bytes (1,184 bytes).
    pub fn mlkem768_ek_bytes(&self) -> &[u8] {
        &self.mlkem_ek_bytes
    }

    /// SHA-256 commitment of the ML-KEM-768 encapsulation key.
    pub fn mlkem768_commitment(&self) -> [u8; 32] {
        self.mlkem_commitment
    }

    /// Lowercase hex encoding of the ML-KEM-768 commitment.
    pub fn mlkem768_commitment_hex(&self) -> String {
        hex::encode(self.mlkem_commitment)
    }

    /// Reference to the ML-KEM-768 encapsulation key.
    pub fn mlkem_ek(&self) -> &EncapsulationKey<MlKem768Params> {
        &self.mlkem_ek
    }

    /// Human-readable colon-separated uppercase fingerprint (first 8 bytes of SHA-256).
    pub fn fingerprint(&self) -> String {
        let mut hasher = Sha256::new();
        hasher.update(self.x25519_public.as_bytes());
        hasher.update(self.mlkem_commitment);
        let digest = hasher.finalize();
        digest[..8]
            .iter()
            .map(|b| format!("{b:02X}"))
            .collect::<Vec<_>>()
            .join(":")
    }

    /// Derives a symmetric static shared key with a trusted peer for HMAC challenge-response.
    pub fn derive_static_peer_key(
        &self,
        remote_x25519_pub: &[u8; 32],
        remote_mlkem_commitment: &[u8; 32],
    ) -> Result<Zeroizing<[u8; 32]>, CryptoError> {
        let remote_pub = PublicKey::from(*remote_x25519_pub);
        let shared = self.x25519_secret.diffie_hellman(&remote_pub);
        if is_all_zero(shared.as_bytes()) {
            return Err(CryptoError::LowOrderPublicKey);
        }

        let mut local_entry = [0u8; 64];
        local_entry[..32].copy_from_slice(self.x25519_public.as_bytes());
        local_entry[32..].copy_from_slice(&self.mlkem_commitment);

        let mut remote_entry = [0u8; 64];
        remote_entry[..32].copy_from_slice(remote_x25519_pub);
        remote_entry[32..].copy_from_slice(remote_mlkem_commitment);

        let (first, second) = if local_entry <= remote_entry {
            (local_entry, remote_entry)
        } else {
            (remote_entry, local_entry)
        };

        let mut info_hasher = Sha256::new();
        info_hasher.update(b"koestream-static-peer-auth-v1");
        info_hasher.update(first);
        info_hasher.update(second);
        let info = info_hasher.finalize();

        let hkdf = Hkdf::<Sha256>::new(Some(PQC_HKDF_SALT), shared.as_bytes());
        let mut out = Zeroizing::new([0u8; 32]);
        hkdf.expand(&info, &mut *out)
            .map_err(|_| CryptoError::AeadEncryptFailed)?;
        Ok(out)
    }

    /// Completes the responder side of a Hybrid X25519 + ML-KEM-768 handshake.
    pub fn complete_hybrid_handshake(
        &self,
        init: &HybridHandshakeInit,
        context: &[u8],
    ) -> Result<SessionKeys, CryptoError> {
        if init.mlkem768_ciphertext.len() != MLKEM768_CT_LEN {
            return Err(CryptoError::InvalidKeyLength {
                expected: MLKEM768_CT_LEN,
                actual: init.mlkem768_ciphertext.len(),
            });
        }

        let eph_pub = PublicKey::from(init.initiator_ephemeral_x25519_pub);
        let x25519_ss = self.x25519_secret.diffie_hellman(&eph_pub);
        if is_all_zero(x25519_ss.as_bytes()) {
            return Err(CryptoError::LowOrderPublicKey);
        }

        let ct_arr: &[u8; MLKEM768_CT_LEN] = init
            .mlkem768_ciphertext
            .as_slice()
            .try_into()
            .map_err(|_| CryptoError::InvalidKeyLength {
                expected: MLKEM768_CT_LEN,
                actual: init.mlkem768_ciphertext.len(),
            })?;
        let mlkem_ss = self
            .mlkem_dk
            .decapsulate(&(*ct_arr).into())
            .map_err(|_| CryptoError::InvalidPacket("ML-KEM-768 decapsulation failed".into()))?;

        let transcript_hash = compute_transcript_hash(
            self.x25519_public.as_bytes(),
            &self.mlkem_commitment,
            &init.initiator_ephemeral_x25519_pub,
            &init.mlkem768_ciphertext,
            &init.transcript_nonce,
            context,
        );

        let master_key =
            combine_hybrid_secrets(x25519_ss.as_bytes(), mlkem_ss.as_slice(), &transcript_hash)?;
        SessionKeys::derive_from_master(*master_key)
    }
}

/// First message sent by the initiator during a Hybrid X25519 + ML-KEM-768 handshake.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct HybridHandshakeInit {
    pub initiator_ephemeral_x25519_pub: [u8; 32],
    pub mlkem768_ciphertext: Vec<u8>,
    pub transcript_nonce: [u8; 32],
}

/// Verifies that a raw ML-KEM-768 encapsulation key matches its SHA-256 commitment
/// in constant time.
pub fn verify_mlkem768_commitment(
    ek_bytes: &[u8],
    expected_commitment: &[u8; 32],
) -> Result<(), CryptoError> {
    if ek_bytes.len() != MLKEM768_EK_LEN {
        return Err(CryptoError::InvalidKeyLength {
            expected: MLKEM768_EK_LEN,
            actual: ek_bytes.len(),
        });
    }
    let actual = sha256_bytes(ek_bytes);
    if actual.ct_eq(expected_commitment).into() {
        Ok(())
    } else {
        Err(CryptoError::CommitmentMismatch)
    }
}

/// Computes a symmetric 6-digit Short Authentication String (e.g. `"482-910"`).
pub fn compute_six_digit_sas(
    local_id: &str,
    remote_id: &str,
    local_x25519: &[u8; 32],
    remote_x25519: &[u8; 32],
    local_mlkem_commit: &[u8; 32],
    remote_mlkem_commit: &[u8; 32],
) -> String {
    let local_str = format!(
        "{local_id}|{}|{}",
        hex::encode(local_x25519),
        hex::encode(local_mlkem_commit)
    );
    let remote_str = format!(
        "{remote_id}|{}|{}",
        hex::encode(remote_x25519),
        hex::encode(remote_mlkem_commit)
    );

    let (first, second) = if local_str <= remote_str {
        (local_str, remote_str)
    } else {
        (remote_str, local_str)
    };

    let mut hasher = Sha256::new();
    hasher.update(first.as_bytes());
    hasher.update(b"|");
    hasher.update(second.as_bytes());
    let digest = hasher.finalize();

    let value = ((u32::from(digest[0]) << 16) | (u32::from(digest[1]) << 8) | u32::from(digest[2]))
        % 1_000_000;
    format!("{:03}-{:03}", value / 1000, value % 1000)
}

/// Initiates a Hybrid X25519 + ML-KEM-768 handshake against a responder's public keys.
pub fn initiate_hybrid_handshake(
    remote_x25519_pub: &[u8; 32],
    remote_mlkem_ek: &[u8],
    expected_mlkem_commitment: Option<&[u8; 32]>,
    context: &[u8],
) -> Result<(HybridHandshakeInit, SessionKeys), CryptoError> {
    if remote_mlkem_ek.len() != MLKEM768_EK_LEN {
        return Err(CryptoError::InvalidKeyLength {
            expected: MLKEM768_EK_LEN,
            actual: remote_mlkem_ek.len(),
        });
    }

    let remote_commit = sha256_bytes(remote_mlkem_ek);
    if let Some(expected) = expected_mlkem_commitment {
        if remote_commit.ct_ne(expected).into() {
            return Err(CryptoError::CommitmentMismatch);
        }
    }

    let eph_secret = EphemeralSecret::random_from_rng(OsRng);
    let eph_pub = PublicKey::from(&eph_secret);
    let x25519_ss = eph_secret.diffie_hellman(&PublicKey::from(*remote_x25519_pub));
    if is_all_zero(x25519_ss.as_bytes()) {
        return Err(CryptoError::LowOrderPublicKey);
    }

    let ek_encoded: Encoded<EncapsulationKey<MlKem768Params>> = remote_mlkem_ek
        .try_into()
        .map_err(|_| CryptoError::InvalidKeyLength {
            expected: MLKEM768_EK_LEN,
            actual: remote_mlkem_ek.len(),
        })?;
    let ek = EncapsulationKey::<MlKem768Params>::from_bytes(&ek_encoded);

    let (ct, mlkem_ss) = ek
        .encapsulate(&mut OsRng)
        .map_err(|_| CryptoError::InvalidPacket("ML-KEM-768 encapsulation failed".into()))?;
    let ct_bytes = ct.as_slice().to_vec();

    let mut transcript_nonce = [0u8; 32];
    OsRng.fill_bytes(&mut transcript_nonce);

    let transcript_hash = compute_transcript_hash(
        remote_x25519_pub,
        &remote_commit,
        eph_pub.as_bytes(),
        &ct_bytes,
        &transcript_nonce,
        context,
    );

    let master_key =
        combine_hybrid_secrets(x25519_ss.as_bytes(), mlkem_ss.as_slice(), &transcript_hash)?;
    let session_keys = SessionKeys::derive_from_master(*master_key)?;

    let init = HybridHandshakeInit {
        initiator_ephemeral_x25519_pub: *eph_pub.as_bytes(),
        mlkem768_ciphertext: ct_bytes,
        transcript_nonce,
    };

    Ok((init, session_keys))
}

fn combine_hybrid_secrets(
    x25519_ss: &[u8],
    mlkem_ss: &[u8],
    transcript_hash: &[u8; 32],
) -> Result<Zeroizing<[u8; 32]>, CryptoError> {
    if x25519_ss.len() != 32 || mlkem_ss.len() != 32 {
        return Err(CryptoError::InvalidKeyLength {
            expected: 32,
            actual: if x25519_ss.len() != 32 {
                x25519_ss.len()
            } else {
                mlkem_ss.len()
            },
        });
    }
    let mut ikm = Zeroizing::new([0u8; 64]);
    ikm[..32].copy_from_slice(x25519_ss);
    ikm[32..].copy_from_slice(mlkem_ss);

    let hkdf = Hkdf::<Sha256>::new(Some(PQC_HKDF_SALT), &*ikm);
    let mut master_key = Zeroizing::new([0u8; 32]);
    hkdf.expand(transcript_hash, &mut *master_key)
        .map_err(|_| CryptoError::AeadEncryptFailed)?;
    Ok(master_key)
}

fn compute_transcript_hash(
    remote_x25519_pub: &[u8; 32],
    remote_mlkem_commit: &[u8; 32],
    eph_pub: &[u8; 32],
    mlkem_ct: &[u8],
    transcript_nonce: &[u8; 32],
    context: &[u8],
) -> [u8; 32] {
    let mut hasher = Sha256::new();
    hasher.update(b"koestream-hybrid-v1");
    hasher.update(remote_x25519_pub);
    hasher.update(remote_mlkem_commit);
    hasher.update(eph_pub);
    hasher.update(mlkem_ct);
    hasher.update(transcript_nonce);
    hasher.update((context.len() as u64).to_be_bytes());
    hasher.update(context);
    hasher.finalize().into()
}

pub(crate) fn sha256_bytes(data: &[u8]) -> [u8; 32] {
    Sha256::digest(data).into()
}

fn is_all_zero(bytes: &[u8]) -> bool {
    let zero = [0u8; 32];
    bytes.len() == 32 && bytes.ct_eq(&zero).into()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn deterministic_identity_seed_round_trip() {
        let seed = [0x42u8; 32];
        let id_a = NodeIdentity::from_master_seed(seed);
        let id_b = NodeIdentity::from_master_seed(seed);
        let id_c = NodeIdentity::from_master_seed([0x43u8; 32]);

        assert_eq!(id_a.x25519_public_bytes(), id_b.x25519_public_bytes());
        assert_eq!(id_a.mlkem768_ek_bytes(), id_b.mlkem768_ek_bytes());
        assert_eq!(id_a.fingerprint(), id_b.fingerprint());

        assert_ne!(id_a.x25519_public_bytes(), id_c.x25519_public_bytes());
        assert_ne!(id_a.mlkem768_commitment(), id_c.mlkem768_commitment());
    }

    #[test]
    fn hybrid_handshake_derives_identical_keys() {
        let bob = NodeIdentity::generate();
        let bob_pub = bob.public_keys();
        let ctx = b"koestream-control-8765";

        let (init, alice_keys) = initiate_hybrid_handshake(
            &bob_pub.x25519_pub,
            &bob_pub.mlkem768_ek,
            Some(&bob_pub.mlkem768_pub_hash),
            ctx,
        )
        .expect("initiate should succeed");

        let bob_keys = bob
            .complete_hybrid_handshake(&init, ctx)
            .expect("complete should succeed");

        assert_eq!(alice_keys, bob_keys);
    }

    #[test]
    fn sas_is_symmetric_and_formatted() {
        let alice = NodeIdentity::generate();
        let bob = NodeIdentity::generate();
        let sas_ab = compute_six_digit_sas(
            "alice",
            "bob",
            &alice.x25519_public_bytes(),
            &bob.x25519_public_bytes(),
            &alice.mlkem768_commitment(),
            &bob.mlkem768_commitment(),
        );
        let sas_ba = compute_six_digit_sas(
            "bob",
            "alice",
            &bob.x25519_public_bytes(),
            &alice.x25519_public_bytes(),
            &bob.mlkem768_commitment(),
            &alice.mlkem768_commitment(),
        );
        assert_eq!(sas_ab, sas_ba);
        assert_eq!(sas_ab.len(), 7);
        assert_eq!(&sas_ab[3..4], "-");
        assert!(sas_ab[..3].chars().all(|c| c.is_ascii_digit()));
        assert!(sas_ab[4..].chars().all(|c| c.is_ascii_digit()));
    }
}

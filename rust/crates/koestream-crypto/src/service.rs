use std::collections::HashMap;
use std::time::{Duration, Instant};

use chrono::Utc;
use zeroize::Zeroizing;

use crate::auth::{
    generate_challenge_nonce, sign_challenge, ChallengeAuthenticator, SessionTokenStore,
};
use crate::error::CryptoError;
use crate::hybrid_pqc::{
    compute_six_digit_sas, initiate_hybrid_handshake, HybridHandshakeInit, NodeIdentity,
};
use crate::keystore::{IdentityStore, SecretStore};
use crate::pairing::{decode_hex_32, generate_six_digit_otp, QrPairingPayload};
use crate::types::{IdentityPublicKeys, SecurityMode, SessionKeys, TrustedPeer};

/// Default lifetime of a generated QR/PIN pairing OTP (5 minutes).
pub const OTP_TTL: Duration = Duration::from_secs(300);

/// High-level facade coordinating identity, mutual pairing, HMAC auth,
/// Hybrid PQC session establishment, and ephemeral session tokens.
pub struct CryptoService {
    peer_id: String,
    identity: NodeIdentity,
    trusted_peers: HashMap<String, TrustedPeer>,
    peer_static_keys: HashMap<String, Zeroizing<[u8; 32]>>,
    authenticator: ChallengeAuthenticator,
    tokens: SessionTokenStore,
    authorized_qr_codes: HashMap<String, Instant>,
    store: Option<IdentityStore<Box<dyn SecretStore>>>,
}

/// Parameters for registering a mutually paired trusted peer.
#[derive(Debug, Clone)]
pub struct PeerPairingInfo {
    pub peer_id: String,
    pub computer_name: String,
    pub remote_x25519_pub_hex: String,
    pub remote_mlkem_commit_hex: String,
    pub pairing_code: String,
    pub host_ip: String,
    pub signaling_port: u16,
}

impl CryptoService {
    /// Creates a new service with a freshly generated PQC identity.
    pub fn new(peer_id: impl Into<String>) -> Self {
        Self::from_identity(peer_id, NodeIdentity::generate())
    }

    /// Creates a new service backed by an existing [`NodeIdentity`].
    pub fn from_identity(peer_id: impl Into<String>, identity: NodeIdentity) -> Self {
        Self {
            peer_id: peer_id.into(),
            identity,
            trusted_peers: HashMap::new(),
            peer_static_keys: HashMap::new(),
            authenticator: ChallengeAuthenticator::default(),
            tokens: SessionTokenStore::new(),
            authorized_qr_codes: HashMap::new(),
            store: None,
        }
    }

    /// Opens a persistent [`CryptoService`] backed by an OS or encrypted [`SecretStore`].
    pub fn open_persistent(
        preferred_peer_id: &str,
        store: Box<dyn SecretStore>,
    ) -> Result<Self, CryptoError> {
        let id_store = IdentityStore::new(store);
        let peer_id = id_store.load_or_create_peer_id(preferred_peer_id)?;
        let identity = id_store.load_or_create_identity()?;
        let loaded_peers = id_store.load_trusted_peers()?;

        let mut trusted_peers = HashMap::new();
        let mut peer_static_keys = HashMap::new();
        for peer in loaded_peers {
            let Ok(x25519_pub) =
                decode_hex_32(&peer.x25519_public_key_hex, "x25519_public_key_hex")
            else {
                continue;
            };
            let Ok(mlkem_commit) = decode_hex_32(
                &peer.mlkem768_public_key_hash_hex,
                "mlkem768_public_key_hash_hex",
            ) else {
                continue;
            };
            let Ok(static_key) = identity.derive_static_peer_key(&x25519_pub, &mlkem_commit) else {
                continue;
            };
            let id = peer.peer_id.clone();
            trusted_peers.insert(id.clone(), peer);
            peer_static_keys.insert(id, static_key);
        }

        Ok(Self {
            peer_id,
            identity,
            trusted_peers,
            peer_static_keys,
            authenticator: ChallengeAuthenticator::default(),
            tokens: SessionTokenStore::new(),
            authorized_qr_codes: HashMap::new(),
            store: Some(id_store),
        })
    }

    pub fn peer_id(&self) -> &str {
        &self.peer_id
    }

    pub fn identity(&self) -> &NodeIdentity {
        &self.identity
    }

    pub fn public_keys(&self) -> IdentityPublicKeys {
        self.identity.public_keys()
    }

    /// Creates a compact QR pairing payload and authorizes its OTP code for [`OTP_TTL`].
    pub fn create_qr_pairing_payload(
        &mut self,
        computer_name: impl Into<String>,
        local_ips: Vec<String>,
        signaling_port: u16,
    ) -> QrPairingPayload {
        let now = Instant::now();
        self.authorized_qr_codes.retain(|_, exp| *exp > now);
        let otp = generate_six_digit_otp();
        self.authorized_qr_codes.insert(otp.clone(), now + OTP_TTL);
        QrPairingPayload {
            version: 2,
            peer_id: self.peer_id.clone(),
            computer_name: computer_name.into(),
            local_ips,
            signaling_port,
            x25519_pub_hex: self.identity.x25519_public_hex(),
            mlkem768_pub_hash_hex: self.identity.mlkem768_commitment_hex(),
            otp_token: otp,
        }
    }

    /// Pairs and trusts a remote peer, deriving the static key used for HMAC auth.
    pub fn pair_and_trust_peer(
        &mut self,
        info: PeerPairingInfo,
    ) -> Result<TrustedPeer, CryptoError> {
        let x25519_pub = decode_hex_32(&info.remote_x25519_pub_hex, "remote_x25519_pub_hex")?;
        let mlkem_commit = decode_hex_32(&info.remote_mlkem_commit_hex, "remote_mlkem_commit_hex")?;
        let static_key = self
            .identity
            .derive_static_peer_key(&x25519_pub, &mlkem_commit)?;

        let peer = TrustedPeer {
            peer_id: info.peer_id.clone(),
            computer_name: info.computer_name,
            x25519_public_key_hex: hex::encode(x25519_pub),
            mlkem768_public_key_hash_hex: hex::encode(mlkem_commit),
            fingerprint: compute_peer_fingerprint(&x25519_pub, &mlkem_commit),
            paired_at_iso: Utc::now().to_rfc3339(),
            pairing_code: info.pairing_code,
            host_ip: info.host_ip,
            signaling_port: info.signaling_port,
        };

        self.trusted_peers
            .insert(info.peer_id.clone(), peer.clone());
        self.peer_static_keys.insert(info.peer_id, static_key);
        if let Some(ref store) = self.store {
            let peers_vec: Vec<TrustedPeer> = self.trusted_peers.values().cloned().collect();
            store.save_trusted_peers(&peers_vec)?;
        }
        Ok(peer)
    }

    /// Revokes a trusted peer and removes its cached static auth key.
    pub fn revoke_trusted_peer(&mut self, peer_id: &str) -> bool {
        self.peer_static_keys.remove(peer_id);
        if let Some(removed) = self.trusted_peers.remove(peer_id) {
            if !removed.pairing_code.is_empty() {
                self.authorized_qr_codes.remove(&removed.pairing_code);
            }
            if let Some(ref store) = self.store {
                let peers_vec: Vec<TrustedPeer> = self.trusted_peers.values().cloned().collect();
                let _ = store.save_trusted_peers(&peers_vec);
            }
            true
        } else {
            false
        }
    }

    pub fn is_peer_trusted(&self, peer_id: &str) -> bool {
        self.trusted_peers.contains_key(peer_id)
    }

    pub fn trusted_peers(&self) -> Vec<TrustedPeer> {
        self.trusted_peers.values().cloned().collect()
    }

    pub fn is_qr_code_authorized(&self, otp: &str) -> bool {
        let now = Instant::now();
        self.authorized_qr_codes
            .get(otp.trim())
            .is_some_and(|exp| *exp > now)
    }

    /// Atomically validates and consumes a single-use OTP code, purging expired codes first.
    pub fn consume_qr_code(&mut self, otp: &str) -> bool {
        let now = Instant::now();
        self.authorized_qr_codes.retain(|_, exp| *exp > now);
        self.authorized_qr_codes
            .remove(otp.trim())
            .is_some_and(|exp| exp > now)
    }

    /// Generates a fresh 32-byte challenge nonce.
    pub fn generate_challenge(&self) -> [u8; 32] {
        generate_challenge_nonce()
    }

    /// Signs a challenge nonce using the static shared key with `peer_id`.
    pub fn sign_challenge_for_peer(
        &self,
        peer_id: &str,
        challenge: &[u8; 32],
        context: &str,
    ) -> Result<[u8; 32], CryptoError> {
        let key = self
            .peer_static_keys
            .get(peer_id)
            .ok_or_else(|| CryptoError::UnknownPeer(peer_id.to_string()))?;
        Ok(sign_challenge(key, challenge, &self.peer_id, context))
    }

    /// Verifies a remote peer's HMAC challenge signature with replay protection.
    pub fn verify_peer_challenge(
        &mut self,
        peer_id: &str,
        challenge: &[u8; 32],
        context: &str,
        signature: &[u8; 32],
        track_nonce: bool,
    ) -> Result<(), CryptoError> {
        let key = self
            .peer_static_keys
            .get(peer_id)
            .ok_or_else(|| CryptoError::UnknownPeer(peer_id.to_string()))?;
        self.authenticator
            .verify_response(key, challenge, peer_id, context, signature, track_nonce)
    }

    /// Initiates a Hybrid X25519 + ML-KEM-768 session with a trusted peer.
    pub fn initiate_session(
        &self,
        peer_id: &str,
        remote_mlkem_ek: &[u8],
        context: &[u8],
    ) -> Result<(HybridHandshakeInit, SessionKeys), CryptoError> {
        let peer = self
            .trusted_peers
            .get(peer_id)
            .ok_or_else(|| CryptoError::UnknownPeer(peer_id.to_string()))?;
        let remote_x25519 = decode_hex_32(&peer.x25519_public_key_hex, "x25519_public_key_hex")?;
        let expected_commit = decode_hex_32(
            &peer.mlkem768_public_key_hash_hex,
            "mlkem768_public_key_hash_hex",
        )?;
        initiate_hybrid_handshake(
            &remote_x25519,
            remote_mlkem_ek,
            Some(&expected_commit),
            context,
        )
    }

    /// Accepts a Hybrid X25519 + ML-KEM-768 session from a trusted peer.
    pub fn accept_session(
        &self,
        peer_id: &str,
        init: &HybridHandshakeInit,
        context: &[u8],
    ) -> Result<SessionKeys, CryptoError> {
        if !self.is_peer_trusted(peer_id) {
            return Err(CryptoError::UnknownPeer(peer_id.to_string()));
        }
        self.identity.complete_hybrid_handshake(init, context)
    }

    /// Computes the symmetric 6-digit SAS code for a trusted peer.
    pub fn compute_sas_for_peer(&self, peer_id: &str) -> Result<String, CryptoError> {
        let peer = self
            .trusted_peers
            .get(peer_id)
            .ok_or_else(|| CryptoError::UnknownPeer(peer_id.to_string()))?;
        let remote_x25519 = decode_hex_32(&peer.x25519_public_key_hex, "x25519_public_key_hex")?;
        let remote_commit = decode_hex_32(
            &peer.mlkem768_public_key_hash_hex,
            "mlkem768_public_key_hash_hex",
        )?;
        Ok(compute_six_digit_sas(
            &self.peer_id,
            &peer.peer_id,
            &self.identity.x25519_public_bytes(),
            &remote_x25519,
            &self.identity.mlkem768_commitment(),
            &remote_commit,
        ))
    }

    pub fn issue_session_token(
        &mut self,
        peer_id: impl Into<String>,
        mode: SecurityMode,
        ttl: Duration,
    ) -> String {
        self.tokens.issue(peer_id, mode, ttl)
    }

    pub fn validate_session_token(&self, token: &str) -> bool {
        self.tokens.validate(token).is_some()
    }

    pub fn revoke_session_token(&mut self, token: &str) -> bool {
        self.tokens.revoke(token)
    }
}

fn compute_peer_fingerprint(x25519_pub: &[u8; 32], mlkem_commit: &[u8; 32]) -> String {
    use sha2::{Digest, Sha256};
    let mut hasher = Sha256::new();
    hasher.update(x25519_pub);
    hasher.update(mlkem_commit);
    let digest = hasher.finalize();
    digest[..8]
        .iter()
        .map(|b| format!("{b:02X}"))
        .collect::<Vec<_>>()
        .join(":")
}

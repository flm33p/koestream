use std::collections::{HashMap, HashSet, VecDeque};
use std::time::{Duration, Instant};

use hmac::{Hmac, Mac};
use rand::rngs::OsRng;
use rand::RngCore;
use sha2::Sha256;

use crate::error::CryptoError;
use crate::types::SecurityMode;

type HmacSha256 = Hmac<Sha256>;

/// Default bounded replay-nonce cache size.
pub const MAX_TRACKED_NONCES: usize = 1024;

/// Generates a fresh 32-byte cryptographic challenge nonce.
pub fn generate_challenge_nonce() -> [u8; 32] {
    let mut nonce = [0u8; 32];
    OsRng.fill_bytes(&mut nonce);
    nonce
}

/// Computes an HMAC-SHA256 challenge signature bound to peer ID and context.
pub fn sign_challenge(
    key: &[u8; 32],
    challenge: &[u8; 32],
    peer_id: &str,
    context: &str,
) -> [u8; 32] {
    let mut mac = HmacSha256::new_from_slice(key).expect("HMAC-SHA256 accepts any key length");
    mac.update(b"koestream-auth-v1|");
    mac.update(peer_id.as_bytes());
    mac.update(b"|");
    mac.update(context.as_bytes());
    mac.update(b"|");
    mac.update(challenge);
    mac.finalize().into_bytes().into()
}

/// HMAC-SHA256 challenge-response verifier with a bounded FIFO replay cache.
#[derive(Debug)]
pub struct ChallengeAuthenticator {
    order: VecDeque<[u8; 32]>,
    seen: HashSet<[u8; 32]>,
    capacity: usize,
}

impl Default for ChallengeAuthenticator {
    fn default() -> Self {
        Self::new(MAX_TRACKED_NONCES)
    }
}

impl ChallengeAuthenticator {
    /// Creates a new authenticator tracking up to `capacity` nonces.
    pub fn new(capacity: usize) -> Self {
        Self {
            order: VecDeque::with_capacity(capacity),
            seen: HashSet::with_capacity(capacity),
            capacity: capacity.max(1),
        }
    }

    /// Number of currently tracked challenge nonces.
    pub fn tracked_count(&self) -> usize {
        self.seen.len()
    }

    /// Verifies a peer's HMAC challenge signature in constant time.
    ///
    /// When `track_nonce` is `true`, replays of previously accepted nonces fail
    /// with [`CryptoError::ReplayDetected`].
    pub fn verify_response(
        &mut self,
        key: &[u8; 32],
        challenge: &[u8; 32],
        peer_id: &str,
        context: &str,
        signature: &[u8; 32],
        track_nonce: bool,
    ) -> Result<(), CryptoError> {
        if track_nonce && self.seen.contains(challenge) {
            return Err(CryptoError::ReplayDetected);
        }

        let mut mac = HmacSha256::new_from_slice(key).expect("HMAC-SHA256 accepts any key length");
        mac.update(b"koestream-auth-v1|");
        mac.update(peer_id.as_bytes());
        mac.update(b"|");
        mac.update(context.as_bytes());
        mac.update(b"|");
        mac.update(challenge);

        mac.verify_slice(signature)
            .map_err(|_| CryptoError::AuthenticationFailed)?;

        if track_nonce {
            if self.order.len() >= self.capacity {
                if let Some(evicted) = self.order.pop_front() {
                    self.seen.remove(&evicted);
                }
            }
            self.order.push_back(*challenge);
            self.seen.insert(*challenge);
        }

        Ok(())
    }
}

/// Metadata attached to an issued ephemeral session token.
#[derive(Debug, Clone)]
pub struct SessionTokenEntry {
    pub peer_id: String,
    pub mode: SecurityMode,
    pub issued_at: Instant,
    pub ttl: Duration,
}

impl SessionTokenEntry {
    /// Returns `true` if the token has exceeded its TTL.
    pub fn is_expired(&self) -> bool {
        self.issued_at.elapsed() >= self.ttl
    }
}

/// In-memory store for ephemeral session tokens issued after peer authentication.
#[derive(Debug, Default)]
pub struct SessionTokenStore {
    tokens: HashMap<String, SessionTokenEntry>,
}

impl SessionTokenStore {
    /// Creates an empty token store.
    pub fn new() -> Self {
        Self::default()
    }

    /// Issues a new 32-byte random hex token valid for `ttl`.
    pub fn issue(
        &mut self,
        peer_id: impl Into<String>,
        mode: SecurityMode,
        ttl: Duration,
    ) -> String {
        let bytes = generate_challenge_nonce();
        let token = hex::encode(bytes);
        self.tokens.insert(
            token.clone(),
            SessionTokenEntry {
                peer_id: peer_id.into(),
                mode,
                issued_at: Instant::now(),
                ttl,
            },
        );
        token
    }

    /// Validates a token, returning its metadata if present and unexpired.
    pub fn validate(&self, token: &str) -> Option<&SessionTokenEntry> {
        let entry = self.tokens.get(token.trim())?;
        if entry.is_expired() {
            None
        } else {
            Some(entry)
        }
    }

    /// Revokes a token immediately.
    pub fn revoke(&mut self, token: &str) -> bool {
        self.tokens.remove(token.trim()).is_some()
    }

    /// Removes all expired tokens from the store.
    pub fn purge_expired(&mut self) -> usize {
        let before = self.tokens.len();
        self.tokens.retain(|_, entry| !entry.is_expired());
        before - self.tokens.len()
    }
}

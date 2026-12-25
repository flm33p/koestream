use std::sync::Arc;

use rcgen::{CertificateParams, DistinguishedName, DnType, KeyPair, PKCS_ECDSA_P256_SHA256};
use rustls::client::danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier};
use rustls::crypto::{aws_lc_rs, verify_tls13_signature, CryptoProvider};
use rustls::pki_types::{CertificateDer, PrivateKeyDer, PrivatePkcs8KeyDer, ServerName, UnixTime};
use rustls::{
    ClientConfig, DigitallySignedStruct, Error as RustlsError, NamedGroup, ServerConfig,
    SignatureScheme,
};
use subtle::ConstantTimeEq;
use zeroize::Zeroizing;

use crate::error::CryptoError;
use crate::hybrid_pqc::sha256_bytes;

/// Self-signed X.509 certificate and private key for LAN TLS 1.3 PQC channels.
pub struct PeerCertificate {
    pub cert_der: Vec<u8>,
    pub key_der: Zeroizing<Vec<u8>>,
    pub cert_sha256: [u8; 32],
    pub cert_pem: String,
}

impl std::fmt::Debug for PeerCertificate {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("PeerCertificate")
            .field("cert_sha256", &hex::encode(self.cert_sha256))
            .finish_non_exhaustive()
    }
}

/// Generates a self-signed ECDSA P-256 certificate for the given peer ID and SANs.
pub fn generate_self_signed_peer_cert(
    peer_id: &str,
    san_hosts: &[String],
) -> Result<PeerCertificate, CryptoError> {
    let mut hosts = Vec::with_capacity(san_hosts.len() + 2);
    hosts.push("localhost".to_string());
    hosts.push("127.0.0.1".to_string());
    for host in san_hosts {
        let clean = host.trim();
        if !clean.is_empty() && !hosts.iter().any(|h| h == clean) {
            hosts.push(clean.to_string());
        }
    }

    let mut params = CertificateParams::new(hosts)
        .map_err(|e| CryptoError::TlsError(format!("invalid certificate SANs: {e}")))?;
    let mut dn = DistinguishedName::new();
    dn.push(DnType::CommonName, peer_id);
    params.distinguished_name = dn;

    let key_pair = KeyPair::generate_for(&PKCS_ECDSA_P256_SHA256)
        .map_err(|e| CryptoError::TlsError(format!("failed to generate TLS keypair: {e}")))?;
    let cert = params
        .self_signed(&key_pair)
        .map_err(|e| CryptoError::TlsError(format!("failed to self-sign certificate: {e}")))?;

    let cert_der = cert.der().to_vec();
    let cert_sha256 = sha256_bytes(&cert_der);
    let cert_pem = cert.pem();
    let key_der = Zeroizing::new(key_pair.serialize_der());

    Ok(PeerCertificate {
        cert_der,
        key_der,
        cert_sha256,
        cert_pem,
    })
}

/// Returns a `rustls` `CryptoProvider` prioritizing post-quantum `X25519MLKEM768`.
pub fn pqc_crypto_provider() -> Result<Arc<CryptoProvider>, CryptoError> {
    let mut provider = aws_lc_rs::default_provider();
    let pqc_pos = provider
        .kx_groups
        .iter()
        .position(|g| g.name() == NamedGroup::X25519MLKEM768)
        .ok_or_else(|| {
            CryptoError::TlsError("aws-lc-rs provider missing X25519MLKEM768 group".into())
        })?;
    if pqc_pos != 0 {
        let pqc_group = provider.kx_groups.remove(pqc_pos);
        provider.kx_groups.insert(0, pqc_group);
    }
    Ok(Arc::new(provider))
}

/// Builds a TLS 1.3-only `rustls::ServerConfig` with `X25519MLKEM768` preferred.
pub fn build_pqc_server_config(
    cert_der: Vec<u8>,
    key_der: Vec<u8>,
) -> Result<Arc<ServerConfig>, CryptoError> {
    let provider = pqc_crypto_provider()?;
    let cert = CertificateDer::from(cert_der);
    let key = PrivateKeyDer::Pkcs8(PrivatePkcs8KeyDer::from(key_der));

    let config = ServerConfig::builder_with_provider(provider)
        .with_protocol_versions(&[&rustls::version::TLS13])
        .map_err(|e| CryptoError::TlsError(e.to_string()))?
        .with_no_client_auth()
        .with_single_cert(vec![cert], key)
        .map_err(|e| CryptoError::TlsError(e.to_string()))?;

    Ok(Arc::new(config))
}

/// Builds a TLS 1.3-only `rustls::ClientConfig` with `X25519MLKEM768` preferred.
///
/// When `expected_cert_sha256` is `Some`, the server certificate's SHA-256 digest
/// must match in constant time. When `None` (initial TOFU/pairing handshake),
/// the caller must authenticate the peer via the in-band PQC + HMAC handshake.
pub fn build_pqc_client_config(
    expected_cert_sha256: Option<[u8; 32]>,
) -> Result<Arc<ClientConfig>, CryptoError> {
    let provider = pqc_crypto_provider()?;
    let verifier = Arc::new(PinnedPeerCertVerifier::new(
        expected_cert_sha256,
        provider.clone(),
    ));

    let config = ClientConfig::builder_with_provider(provider)
        .with_protocol_versions(&[&rustls::version::TLS13])
        .map_err(|e| CryptoError::TlsError(e.to_string()))?
        .dangerous()
        .with_custom_certificate_verifier(verifier)
        .with_no_client_auth();

    Ok(Arc::new(config))
}

/// Custom TLS 1.3 verifier that enforces optional SHA-256 certificate pinning
/// while always performing full cryptographic TLS handshake signature verification.
#[derive(Debug)]
struct PinnedPeerCertVerifier {
    expected_sha256: Option<[u8; 32]>,
    provider: Arc<CryptoProvider>,
}

impl PinnedPeerCertVerifier {
    fn new(expected_sha256: Option<[u8; 32]>, provider: Arc<CryptoProvider>) -> Self {
        Self {
            expected_sha256,
            provider,
        }
    }
}

impl ServerCertVerifier for PinnedPeerCertVerifier {
    fn verify_server_cert(
        &self,
        end_entity: &CertificateDer<'_>,
        _intermediates: &[CertificateDer<'_>],
        _server_name: &ServerName<'_>,
        _ocsp_response: &[u8],
        _now: UnixTime,
    ) -> Result<ServerCertVerified, RustlsError> {
        if let Some(expected) = &self.expected_sha256 {
            let actual = sha256_bytes(end_entity.as_ref());
            if actual.ct_ne(expected).into() {
                return Err(RustlsError::General(
                    "peer TLS certificate SHA-256 pin mismatch".into(),
                ));
            }
        }
        Ok(ServerCertVerified::assertion())
    }

    fn verify_tls12_signature(
        &self,
        _message: &[u8],
        _cert: &CertificateDer<'_>,
        _dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, RustlsError> {
        Err(RustlsError::PeerIncompatible(
            rustls::PeerIncompatible::Tls12NotOffered,
        ))
    }

    fn verify_tls13_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, RustlsError> {
        verify_tls13_signature(
            message,
            cert,
            dss,
            &self.provider.signature_verification_algorithms,
        )
    }

    fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
        self.provider
            .signature_verification_algorithms
            .supported_schemes()
    }
}

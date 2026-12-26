# ADR-004: Zero-Trust X25519 Mutual Pairing & ChaCha20-Poly1305 Media Encryption

- **Status**: Superseded by [ADR-005](ADR-005-rust-core-pqc-native-pipelines.md)
- **Date**: 2026-10-22

## Context
Opening a media server on a mobile device connected to a shared LAN (office, university, café) exposes the camera and microphone if unauthenticated peers can connect or sniff traffic.

## Decision
Enforce mutual cryptographic pairing (`X25519 ECDH` + `HKDF-SHA256`) via out-of-band QR scan or 6-digit SAS verification, authenticate sessions via `HMAC-SHA256` challenge-response, and encrypt media frames using `ChaCha20-Poly1305` AEAD, `DTLS-SRTP` (WebRTC), or `AES-256` (SRT).

## Evolution
Extended to hybrid post-quantum cryptography (`X25519 + ML-KEM-768` + `TLS 1.3 X25519MLKEM768`) inside `rust/crates/koestream-crypto/` with a bounded 1,024-nonce replay cache and OS keystore persistence. See [ADR-005](ADR-005-rust-core-pqc-native-pipelines.md).

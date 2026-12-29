# ADR-004: Zero-Trust X25519 Mutual Pairing & ChaCha20-Poly1305 Media Encryption

- **Status**: Accepted
- **Date**: 2026-10-22

## Context
Opening a media server on a mobile device connected to a shared LAN (office, university, café) exposes the camera and microphone if unauthenticated peers can connect or sniff traffic.

## Decision
Enforce **Mutual Cryptographic Pairing (`X25519 ECDH` + `HKDF-SHA256`)** via out-of-band PC QR scan or 6-digit SAS verification, authenticate every session via **HMAC-SHA256 Challenge-Response**, and encrypt media frames using **ChaCha20-Poly1305 AEAD** (`<0.3 ms` latency), `DTLS-SRTP` (WebRTC), or `AES-256` (SRT).

## Consequences
- **Positive**: Unauthorized devices on the same WiFi receive `403 Forbidden`; passive packet sniffers cannot decode video or audio frames; ARM NEON acceleration keeps battery impact negligible.

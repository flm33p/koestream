# KoeStream — Zero-Trust Security & Post-Quantum Cryptography (v1.0.0)

🌐 **Language:** [**🇬🇧 English**](SECURITY_AND_CRYPTO.md) | [**🇪🇸 Español**](../es/SECURITY_AND_CRYPTO.md)

## 1. Threat Model & Dual Security Modes

Opening a camera and microphone server on a shared WiFi network exposes the device to unauthorized scanning and passive packet interception. KoeStream's cryptographic engine (`rust/crates/koestream-crypto/`) enforces two explicit, mutually exclusive media modes while keeping control, pairing, and file/clipboard transfer **always protected**:

1. **Open / External-Compatible Mode (`SecurityMode::Open`)**:
   - Allows third-party clients (OBS Studio, VLC, FFmpeg, WebRTC browsers via WHEP) to connect using standard URIs (`rtsp://`, `srt://`, `http://<IP>:8768/whep`).
   - WebRTC continues using mandatory `DTLS-SRTP` per RFC 8827; SRT optionally supports an AES-256 passphrase.
   - Switching media to Open mode **never downgrades** port `:8765` / `:8767` control or file/clipboard E2EE.
2. **Zero-Trust Post-Quantum Mode (`SecurityMode::ZeroTrustPqc`)**:
   - Strictly KoeStream Android ↔ KoeStream Desktop; unauthenticated third-party clients are rejected (`403 Forbidden`).

---

## 2. Hybrid Post-Quantum Key Agreement (`X25519 + ML-KEM-768`)

Implemented in `rust/crates/koestream-crypto/src/hybrid_pqc.rs` and `tls.rs`:

- **Control & Transport TLS**: `rustls` (`0.23`) backed by `aws-lc-rs` with `prefer-post-quantum` enabled negotiates **TLS 1.3 `X25519MLKEM768`**.
- **Application-Layer Hybrid KEM**: Combines classical `X25519` (`x25519-dalek`) with NIST FIPS 203 **`ML-KEM-768`** (`ml-kem`) and derives the 256-bit session key via `HKDF-SHA256`:
  `master_key = HKDF-SHA256(ikm = x25519_ss || mlkem768_ss, salt = "koestream-pqc-v1-salt", info = transcript_hash)`.
- **Compact QR Pairing**: Because a full `ML-KEM-768` public key is 1,184 bytes (too dense for fast mobile camera scanning), the QR payload (`koestream://pair?data=<base64url>`) embeds the 32-byte `X25519` public key plus a **32-byte SHA-256 commitment** of the `ML-KEM-768` public key. During the first handshake message, the full key is transmitted and verified against the commitment before encapsulation.
- **In-Band SAS Verification**: Manual pairing computes a deterministic 6-digit Short Authentication String (`SHA-256(sort(id_A, id_B)) mod 10^6`) shown on both screens.

---

## 3. Challenge-Response Access Control & Replay Defense

Implemented in `rust/crates/koestream-crypto/src/auth.rs`:

- Every `/api/connect` and control connection performs an **`HMAC-SHA256` challenge-response** using a fresh 32-byte cryptographic nonce.
- Verification uses constant-time comparison (`subtle`).
- A bounded replay cache tracks the last **1,024 nonces**; replayed or unknown-peer requests are rejected immediately with `403 Forbidden`.

---

## 4. Media Encryption & Control-to-Media Key Binding

Implemented in `rust/crates/koestream-crypto/src/aead.rs` and `rust/crates/koestream-transport/src/`:

- **`rtsps://` (TCP Interleaved `$`)**: RTSP control and interleaved RTP frames travel directly inside TLS 1.3 (`X25519MLKEM768`) on port `:8554`.
- **`rtsps://` (UDP Unicast)**: Control runs over TLS 1.3; UDP RTP payloads are encrypted with **`ChaCha20-Poly1305` AEAD (RFC 8439)** using the PQC-derived session key.
- **`koestream+webrtc://`**: Signaling runs over `:8765` TLS 1.3 PQC; `str0m` runs `DTLS-SRTP` plus an optional SFrame-style `ChaCha20-Poly1305` payload layer.
- **`koestream+srt://`**: Authenticates callers via PQC-derived ephemeral `streamid` / passphrase and encrypts SRT payloads with `ChaCha20-Poly1305` AEAD.
- **AEAD Nonce Layout (12 bytes, also authenticated as AAD)**: `[frame_type(1B), flags(1B), key_epoch(2B), monotonic_seq(8B)]`, rotating epochs every `2^24` packets or 1 hour.
- **USB ADB Tunnel Policy**: Loopback `127.0.0.1` over `adb forward` selects RTSP TCP Interleaved automatically and supports 1-click plug-and-play or optional *"Require Zero-Trust PQC over USB"*.

---

## 5. Secure Key Persistence (`keystore.rs`)

- **Android**: Identity keys and trusted peers wrapped with **Android Keystore** (`AES/GCM/NoPadding`).
- **Windows**: Protected via **Windows DPAPI** (`CryptProtectData` / `CryptUnprotectData` via `windows-sys`).
- **Linux**: Stored via **Secret Service (`keyring` crate)** with an encrypted local keystore fallback for headless/minimal environments.
- Sensitive in-memory key material implements `Zeroize`.

---

## 6. Measured Cryptographic Overhead (`koestream-bench`)

Source: [`docs/benchmarks/latest.md`](../benchmarks/latest.md) (`windows/x86_64`, 16 logical CPUs, UTC `2026-12-26T12:08:36Z`):

| Operation | Iterations | Mean (µs) | Ops/s | Throughput (MB/s) |
| :--- | :---: | :---: | :---: | :---: |
| `handshake/x25519_only` | 500 | `63.97` | `15,633` | — |
| `handshake/hybrid_x25519_mlkem768` | 300 | `129.18` | `7,741` | — |
| `tls/tls13_pqc_x25519mlkem768_handshake` | 100 | `341.31` | `2,930` | — |
| `auth/hmac_sha256_challenge_sign_verify` | 2,000 | `0.39` | `2,586,318` | — |
| `aead/chacha20poly1305_720p_15kb` | 1,000 | `22.47` | `44,498` | `651.8` |
| `aead/chacha20poly1305_1080p_50kb` | 1,000 | `72.80` | `13,736` | `670.7` |

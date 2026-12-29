# KoeStream — Zero-Trust Security & Cryptography Specification

🌐 **Language:** [**🇬🇧 English**](SECURITY_AND_CRYPTO.md) | [**🇪🇸 Español**](../es/SECURITY_AND_CRYPTO.md)

## 1. Threat Model

When an Android phone opens a camera and microphone server on a local WiFi network (e.g., university campus, shared apartment, office, or hotel), any host on the same subnet can scan open ports. Without mutual authentication and stream encryption:
1. An unauthorized computer could connect to the phone's port and silently view the camera or listen to the microphone.
2. A passive attacker on the WiFi network could sniff unencrypted RTP/TCP packets and reconstruct the video/audio feed.

**KoeStream** mitigates both threats with a **Zero-Trust Mutual Pairing & End-to-End Encryption (E2EE)** architecture implemented in [`lib/protocol/crypto_pairing_service.dart`](../../lib/protocol/crypto_pairing_service.dart).

---

## 2. Mutual Pairing Handshake (`X25519 ECDH` + `HKDF-SHA256`)

1. **Identity Generation**:
   - Both the Android Server and the Desktop Client generate a persistent **X25519** keypair upon first launch.
2. **Out-of-Band QR Pairing (Recommended)**:
   - The Desktop Client displays a QR code (`koestream://pair?data=<base64url>`) containing its `pcPeerId`, LAN IPs, `X25519` public key, and a 128-bit one-time token (`otpToken`).
   - Scanning the QR code with the Android camera performs an immediate **X25519 ECDH** key agreement and derives a 256-bit shared key using **HKDF-SHA256** (`salt: "koestream-v2-e2ee-salt"`, `info: "koestream-peer-auth-and-media"`).
3. **In-Band Network Pairing with 6-Digit SAS Verification**:
   - When connecting from the discovered device list for the first time without a QR scan, both devices compute a deterministic 6-digit **Short Authentication String (SAS)** (`SHA-256(sort(pubA, pubB)) mod 10^6`, formatted as `849-201`) so the user can approve and persist the computer in the **Trusted Computers** store.

---

## 3. Connection Access Control (`HMAC-SHA256` Challenge-Response)

On every subsequent connection attempt:
1. The Android Server issues a 256-bit cryptographically random nonce (`challengeHex`).
2. The Desktop Client computes `signature = HMAC-SHA256(sharedKey, challengeHex)`.
3. The Android Server verifies `signature` in constant time. Any unknown device or invalid MAC is immediately rejected (`403 Forbidden`) before the camera or microphone hardware is ever streamed to that peer.

---

## 4. Real-Time Media Frame Encryption (`ChaCha20-Poly1305` AEAD)

For encrypted KoeStream media frames, each media packet is encrypted and authenticated using **ChaCha20-Poly1305 (RFC 8439)**:

```
+---------------+---------------+------------------+-------------------------------+------------------+
| FrameType (1B)| E2EE Flag (1B)| Reserved (2B)    | Monotonic Sequence Number (8B)|                  |
+---------------+---------------+------------------+-------------------------------+------------------+
| <--------------------- 12-Byte Nonce & Authenticated Header (AAD) -------------> |                  |
+----------------------------------------------------------------------------------+------------------+
|                            ChaCha20 Ciphertext (N Bytes)                         | Poly1305 MAC(16B)|
+----------------------------------------------------------------------------------+------------------+
```

- **Why ChaCha20-Poly1305?** It achieves multi-GB/s throughput in software and leverages SIMD/NEON instructions on mobile ARM processors without battery penalty (`<0.3 ms` per 1080p frame).
- **Replay & Tamper Protection**: The 12-byte header (containing the 64-bit monotonic sequence number) serves simultaneously as the AEAD nonce and Additional Authenticated Data (`AAD`).

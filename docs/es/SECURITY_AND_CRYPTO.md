# KoeStream — Seguridad Zero-Trust y Criptografía Post-Cuántica (v1.0.0)

🌐 **Idioma:** [**🇪🇸 Español**](SECURITY_AND_CRYPTO.md) | [**🇬🇧 English**](../en/SECURITY_AND_CRYPTO.md)

## 1. Modelo de Amenazas y Dos Modos de Seguridad

Abrir un servidor de cámara y micrófono en una red WiFi compartida expone el dispositivo a escaneos no autorizados e interceptación pasiva de paquetes. El motor criptográfico de KoeStream (`rust/crates/koestream-crypto/`) define dos modos explícitos y mutuamente excluyentes para medios, manteniendo el plano de control, el pairing y la transferencia de archivos/portapapeles **siempre protegidos**:

1. **Modo Abierto / Compatible Externo (`SecurityMode::Open`)**:
   - Permite que clientes de terceros (OBS Studio, VLC, FFmpeg, navegadores WebRTC vía WHEP) se conecten mediante URIs estándar (`rtsp://`, `srt://`, `http://<IP>:8768/whep`).
   - WebRTC mantiene `DTLS-SRTP` obligatorio según RFC 8827; SRT admite opcionalmente contraseña AES-256.
   - Cambiar los medios a modo Abierto **nunca degrada** el control ni el cifrado E2EE de archivos/portapapeles en los puertos `:8765` / `:8767`.
2. **Modo Zero-Trust Post-Cuántico (`SecurityMode::ZeroTrustPqc`)**:
   - Exclusivamente KoeStream Android ↔ KoeStream Desktop; cualquier cliente externo no autenticado recibe `403 Forbidden`.

---

## 2. Acuerdo de Claves Híbrido Post-Cuántico (`X25519 + ML-KEM-768`)

Implementado en `rust/crates/koestream-crypto/src/hybrid_pqc.rs` y `tls.rs`:

- **TLS de control y transporte**: `rustls` (`0.23`) sobre `aws-lc-rs` con `prefer-post-quantum` negocia **TLS 1.3 `X25519MLKEM768`**.
- **KEM híbrido de aplicación**: Combina `X25519` clásico (`x25519-dalek`) con **`ML-KEM-768`** (NIST FIPS 203, crate `ml-kem`) y deriva la clave de sesión de 256 bits con `HKDF-SHA256`:
  `master_key = HKDF-SHA256(ikm = x25519_ss || mlkem768_ss, salt = "koestream-pqc-v1-salt", info = transcript_hash)`.
- **QR compacto de vinculación**: Como una clave pública `ML-KEM-768` ocupa 1.184 bytes (demasiado densa para escaneo rápido desde cámara móvil), el QR (`koestream://pair?data=<base64url>`) incrusta la clave `X25519` de 32 bytes y un **compromiso SHA-256 de 32 bytes** de la clave `ML-KEM-768`. En el primer mensaje del handshake se envía la clave completa y se verifica contra el compromiso antes de encapsular.
- **Verificación SAS en banda**: La vinculación manual calcula un Short Authentication String determinista de 6 dígitos (`SHA-256(sort(id_A, id_B)) mod 10^6`) mostrado en ambas pantallas.

---

## 3. Control de Acceso Desafío-Respuesta y Protección Anti-Replay

Implementado en `rust/crates/koestream-crypto/src/auth.rs`:

- Cada `/api/connect` y conexión de control ejecuta un desafío-respuesta **`HMAC-SHA256`** con un nonce aleatorio de 32 bytes.
- La verificación se realiza en tiempo constante (`subtle`).
- Una caché acotada almacena los últimos **1.024 nonces**; cualquier repetición o peer desconocido se rechaza inmediatamente con `403 Forbidden`.

---

## 4. Cifrado de Medios y Enlace de Claves Control → Transporte

Implementado en `rust/crates/koestream-crypto/src/aead.rs` y `rust/crates/koestream-transport/src/`:

- **`rtsps://` (TCP Interleaved `$`)**: El control RTSP y los frames RTP intercalados viajan directamente dentro de TLS 1.3 (`X25519MLKEM768`) en `:8554`.
- **`rtsps://` (UDP Unicast)**: El control usa TLS 1.3; los payloads RTP UDP se cifran con **`ChaCha20-Poly1305` AEAD (RFC 8439)** usando la clave derivada por PQC.
- **`koestream+webrtc://`**: Señalización sobre TLS 1.3 PQC en `:8765`; `str0m` ejecuta `DTLS-SRTP` más una capa opcional `ChaCha20-Poly1305` estilo SFrame.
- **`koestream+srt://`**: Autentica al caller mediante `streamid` / passphrase efímeros derivados por PQC y cifra el payload SRT con `ChaCha20-Poly1305` AEAD.
- **Estructura del Nonce AEAD (12 bytes, también autenticado como AAD)**: `[frame_type(1B), flags(1B), key_epoch(2B), monotonic_seq(8B)]`, con rotación cada `2^24` paquetes o 1 hora.
- **Política de túnel USB ADB**: El loopback `127.0.0.1` sobre `adb forward` selecciona RTSP TCP Interleaved automáticamente y ofrece conexión en 1 clic o el toggle opcional *"Requerir Zero-Trust PQC por USB"*.

---

## 5. Persistencia Segura de Claves (`keystore.rs`)

- **Android**: Identidad y peers de confianza protegidos con **Android Keystore** (`AES/GCM/NoPadding`).
- **Windows**: Protección mediante **Windows DPAPI** (`CryptProtectData` / `CryptUnprotectData` vía `windows-sys`).
- **Linux**: Almacenamiento mediante **Secret Service (crate `keyring`)** con fallback local cifrado en entornos minimalistas/headless.
- Todo material sensible en memoria implementa `Zeroize`.

---

## 6. Coste Criptográfico Medido (`koestream-bench`)

Fuente: [`docs/benchmarks/latest.md`](../benchmarks/latest.md) (`windows/x86_64`, 16 CPUs lógicas, UTC `2026-12-26T12:08:36Z`):

| Operación | Iteraciones | Media (µs) | Ops/s | Rendimiento (MB/s) |
| :--- | :---: | :---: | :---: | :---: |
| `handshake/x25519_only` | 500 | `63.97` | `15,633` | — |
| `handshake/hybrid_x25519_mlkem768` | 300 | `129.18` | `7,741` | — |
| `tls/tls13_pqc_x25519mlkem768_handshake` | 100 | `341.31` | `2,930` | — |
| `auth/hmac_sha256_challenge_sign_verify` | 2,000 | `0.39` | `2,586,318` | — |
| `aead/chacha20poly1305_720p_15kb` | 1,000 | `22.47` | `44,498` | `651.8` |
| `aead/chacha20poly1305_1080p_50kb` | 1,000 | `72.80` | `13,736` | `670.7` |

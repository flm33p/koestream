# ADR-004: Vinculación Mutua Zero-Trust X25519 y Cifrado Multimedia ChaCha20-Poly1305

- **Estado**: Sustituido por [ADR-005](ADR-005-rust-core-pqc-native-pipelines.md)
- **Fecha**: 2026-10-22

## Contexto
Abrir un servidor multimedia en un dispositivo móvil conectado a una LAN compartida (oficina, universidad, cafetería) expone la cámara y el micrófono si peers no autenticados pueden conectarse o interceptar el tráfico.

## Decisión
Exigir vinculación criptográfica mutua (`X25519 ECDH` + `HKDF-SHA256`) mediante QR fuera de banda o verificación SAS de 6 dígitos, autenticar sesiones con desafío-respuesta `HMAC-SHA256` y cifrar medios con AEAD `ChaCha20-Poly1305`, `DTLS-SRTP` (WebRTC) o `AES-256` (SRT).

## Evolución
Ampliado a criptografía híbrida post-cuántica (`X25519 + ML-KEM-768` + `TLS 1.3 X25519MLKEM768`) dentro de `rust/crates/koestream-crypto/` con caché anti-replay de 1.024 nonces y persistencia en almacén seguro del SO. Ver [ADR-005](ADR-005-rust-core-pqc-native-pipelines.md).

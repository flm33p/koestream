# ADR-004: Vinculación Mutua Zero-Trust X25519 y Cifrado Multimedia ChaCha20-Poly1305

- **Estado**: Aceptado
- **Fecha**: 2026-10-22

## Contexto
Abrir un servidor de cámara y micrófono en un móvil conectado a una red WiFi compartida (universidad, oficina, cafetería) expone la privacidad del usuario si cualquier equipo en la subred puede conectarse o interceptar paquetes.

## Decisión
Exigir **Vinculación Criptográfica Mutua (`X25519 ECDH` + `HKDF-SHA256`)** mediante escaneo de QR del PC o código SAS de 6 dígitos, autenticar cada sesión con **Challenge-Response HMAC-SHA256**, y cifrar las tramas multimedia con **ChaCha20-Poly1305 AEAD** (`<0.3 ms` de sobrecarga), `DTLS-SRTP` (WebRTC) o `AES-256` (SRT).

## Consecuencias
- **Positivas**: Los dispositivos no vinculados en la misma WiFi son rechazados con `403 Forbidden`; el tráfico capturado con Wireshark es indescifrable; la aceleración SIMD/NEON en procesadores ARM mantiene un impacto de batería mínimo.

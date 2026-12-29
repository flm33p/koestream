# KoeStream — Especificación de Seguridad Zero-Trust y Criptografía

🌐 **Idioma:** [**🇪🇸 Español**](SECURITY_AND_CRYPTO.md) | [**🇬🇧 English**](../en/SECURITY_AND_CRYPTO.md)

## 1. Modelo de Amenazas

Cuando un teléfono Android abre un servidor de cámara y micrófono en una red WiFi compartida (universidad, oficina, piso compartido), cualquier equipo en la misma subred puede escanear los puertos abiertos. Sin autenticación mutua ni cifrado:
1. Un ordenador no autorizado podría conectarse al puerto del móvil y espiar la cámara o el micrófono.
2. Un atacante pasivo en la red WiFi podría capturar paquetes RTP/TCP sin cifrar y reconstruir el vídeo y el audio.

**KoeStream** elimina ambos riesgos mediante una arquitectura **Zero-Trust de Vinculación Mutua y Cifrado Punto a Punto (E2EE)** implementada en [`lib/protocol/crypto_pairing_service.dart`](../../lib/protocol/crypto_pairing_service.dart).

---

## 2. Vinculación Inicial (`X25519 ECDH` + `HKDF-SHA256`)

1. **Identidad Criptográfica**:
   - Tanto el servidor Android como el cliente de PC generan un par de claves **X25519** al iniciarse por primera vez.
2. **Vinculación por Código QR (Fuera de Banda — 100% Automática)**:
   - El PC muestra un código QR (`koestream://pair?data=<base64url>`) con su `pcPeerId`, IPs locales, su clave pública `X25519` y un token de un solo uso (`otpToken`).
   - Al escanearlo desde la app Android, ambos ejecutan el intercambio **ECDH X25519** y derivan una clave compartida de 256 bits mediante **HKDF-SHA256**, guardando al PC en la lista de **Ordenadores de Confianza**.
3. **Vinculación por Red con Código SAS de 6 Dígitos**:
   - Si se conecta por primera vez desde la lista de red sin usar QR, ambos calculan un código de verificación de 6 dígitos (`849-201`) a partir del hash `SHA-256` de ambas claves públicas para que el usuario autorice explícitamente al PC en la pantalla del móvil.

---

## 3. Control de Acceso (`Challenge-Response HMAC-SHA256`)

En cada conexión posterior:
1. El móvil envía un reto aleatorio de 256 bits (`challengeHex`).
2. El PC responde con `firma = HMAC-SHA256(claveCompartida, challengeHex)`.
3. El móvil verifica la firma en tiempo constante. Cualquier dispositivo no vinculado recibe `403 Forbidden` sin poder acceder al flujo de cámara ni micrófono.

---

## 4. Cifrado de Fotogramas en Tiempo Real (`ChaCha20-Poly1305` AEAD)

Para tramas multimedia cifradas de KoeStream, cada paquete de vídeo o audio se cifra con **ChaCha20-Poly1305 (RFC 8439)**:

```
+---------------+---------------+------------------+-------------------------------+------------------+
| TipoFrame (1B)| Flag E2EE (1B)| Reservado (2B)   | Número de Secuencia (8 Bytes) |                  |
+---------------+---------------+------------------+-------------------------------+------------------+
| <--------------------- Nonce de 12 Bytes y Cabecera Autenticada (AAD) ---------> |                  |
+----------------------------------------------------------------------------------+------------------+
|                            Texto Cifrado ChaCha20 (N Bytes)                      | MAC Poly1305(16B)|
+----------------------------------------------------------------------------------+------------------+
```

- **Rendimiento en móviles ARM**: `ChaCha20-Poly1305` aprovecha instrucciones vectoriales NEON en procesadores Android añadiendo menos de `0.3 ms` de latencia por fotograma 1080p.

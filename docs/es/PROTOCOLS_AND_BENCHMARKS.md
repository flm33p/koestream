# KoeStream — Comparativa de Protocolos, Códecs RTP y Benchmarks

🌐 **Idioma:** [**🇪🇸 Español**](PROTOCOLS_AND_BENCHMARKS.md) | [**🇬🇧 English**](../en/PROTOCOLS_AND_BENCHMARKS.md)

## 1. Matriz de Ingeniería Multi-Protocolo (Implementación Nativa por RFCs)

**KoeStream** enfoca su capa de transporte en **3 protocolos modernos y seguros** diseñados para redes locales (LAN) y producción en vivo, implementados mediante una arquitectura **Orientada a Objetos (Herencia y Polimorfismo)** sin librerías externas:

| Protocolo | Especificación IETF | Latencia Real (Glass-to-Glass) | Resiliencia ante Pérdida (5%) | Cifrado / Seguridad | Escenario Ideal |
| :--- | :---: | :---: | :---: | :---: | :--- |
| **WebRTC** *(RTP/UDP + DataChannel)* | `RFC 8825` + `RFC 8866` | **35 – 70 ms** | **Excelente** (Control GCC + NACK/PLI) | `DTLS-SRTP` obligatorio (`AES-128-GCM`) | **Modo WiFi General** y Videollamadas (Discord, Zoom, Teams). |
| **RTSP 2.0** *(Interleaved TCP / RTP LAN)* | `RFC 7826` + `RFC 3550` | **25 – 65 ms** | **Alta en LAN** (Pipelining + Interleaved `$`) | Sesión Autenticada + Token Zero-Trust | **Streaming Local LAN Directo** (VLC, NVR, clientes RTSP 2.0 y túnel USB). |
| **SRT** *(Secure Reliable Transport sobre UDP)* | `draft-sharabayko-srt` | **50 – 120 ms** (ajustable) | **Sobresaliente** (Recuperación ARQ NAK) | `AES-128 / AES-256` nativo | **Ingesta Directa en OBS Studio** (`srt://IP:8765`) y calidad Broadcast. |

---

## 2. Jerarquía POO de Códecs de Vídeo y Audio sobre RTP (Zero-Libraries)

Cada protocolo delega el empaquetado de medios de forma polimórfica en la familia de clases `RtpPayloadPacketizer` (`lib/protocol/rtp/rtp_payload_packetizer.dart`), implementada bit a bit desde cero siguiendo los estándares IETF:

| Códec | Clase Polimórfica | Estándar RFC | Ahorro de Bitrate (vs H.264) | Modos de Fragmentación Implementados |
| :--- | :--- | :---: | :---: | :--- |
| **H.264 (AVC)** | `H264RtpPacketizer` | **RFC 6184** | Base (`1.0x`) | `Single NAL Unit` (1–23), Agregación `STAP-A` (24) y Fragmentación `FU-A` (28). |
| **H.265 (HEVC)** | `H265RtpPacketizer` | **RFC 7798** | **~30% menos bitrate** (`0.70x`) | Cabecera HEVC de 2 bytes, `Single NALU`, `AP` (Type 48) y `FU` (Type 49). |
| **AV1** | `Av1RtpPacketizer` | **IETF AV1-RTP** | **~40% menos bitrate** (`0.60x`) | `AV1 Aggregation Header` (`Z`, `Y`, `W`, `N`) + fragmentación OBU con `leb128`. |
| **Opus Audio** | `OpusRtpPacketizer` | **RFC 7587** | Audio Fullband `48 kHz` | Tramas Opus con `minptime=10;useinbandfec=1`. |

---

## 3. Protocolos Descartados por Auditoría de Seguridad y Rendimiento

Durante el diseño de **KoeStream v2**, se descartaron explícitamente tres protocolos tradicionales:
1. ❌ **Raw TCP sin encapsulado estándar**: Al ser flujo crudo carece de negociación de sesión estándar y expone el tráfico en texto plano a menos que se monte TLS/AEAD propietario. Fue sustituido por **RTSP 2.0 (`RFC 7826`)** con entramado binario intercalado (`0x24 '$'`) para entornos LAN/USB.
2. ❌ **RTMP**: Protocolo legado de la era Flash basado en TCP con latencias de `400–1200 ms` (inviable para cámaras interactivas) y sin soporte nativo limpio para Opus/AV1. Reemplazado por **SRT**.
3. ❌ **HTTP MJPEG**: Sin compresión inter-frame (consume entre 5x y 10x más ancho de banda y batería que H.264/H.265/AV1) y sin sincronización nativa de audio RTP.

---

## 4. Comparativa Arquitectónica: Versión Legacy v1 vs. KoeStream v2

| Aspecto | Legacy v1 (`scrcpy` + ADB WiFi) | **KoeStream v2** (Flutter + RFCs Nativos + FFI) |
| :--- | :--- | :--- |
| **Conexión WiFi** | Opciones de desarrollador + emparejamiento ADB | 1 clic en *Abrir Servidor* + QR / SAS |
| **Cámara Virtual** | Captura `PrintWindow` + NumPy + Pillow | Inyección directa C++ FFI en memoria compartida |
| **Eco al iniciar micro** | Reproducción temporal antes de parchear el Registro | Vinculación directa a endpoint WASAPI `CABLE Input` |
| **Microcortes WiFi** | Congelación de ADB / caída de `scrcpy` | WebRTC/SRT/RTSP 2.0 + Keep-Alive a 30 FPS |
| **Compatibilidad con Linux** | Nula (Win32 GDI y `winreg`) | Nativa (`v4l2loopback` + PipeWire `pactl` Null-Sink) |

# Caso de Estudio de Ingeniería — KoeStream v1.0.0

🌐 **Idioma:** [**🇪🇸 Español**](PORTFOLIO_CASE_STUDY.md) | [**🇬🇧 English**](../en/PORTFOLIO_CASE_STUDY.md)

> **Resumen del Proyecto**: Diseño e implementación de una suite multiplataforma de streaming de cámara y micrófono de baja latencia para **Windows, Linux y Android**, impulsada por un **workspace Rust de 5 crates**, **criptografía híbrida post-cuántica (`X25519 + ML-KEM-768`)**, **tres protocolos reales** y **pipelines multimedia 100% nativos**, con benchmarks reproducibles y CI/CD en GitHub.

---

## 1. Situación y Problema de Ingeniería

Las soluciones previas de móvil-a-PC como webcam sufrían cuatro cuellos de botella estructurales:
1. **Alta fricción y red frágil**: Dependencia de ADB inalámbrico o wrappers propios sin recuperación real de pérdidas (`NACK/RTX`, `ARQ`).
2. **Sobrecoste del runtime gestionado en el hot path**: Pasar NALUs de vídeo y buffers PCM de 48 kHz por el heap/GC de Dart y convertir NV12→RGBA en CPU escalar incrementa latencia y uso de CPU.
3. **Brechas de seguridad en WiFi compartida**: Identidades sin desafío-respuesta real, tráfico sin cifrado efectivo o DLLs binarias de terceros versionadas en Git.
4. **Falta de evidencia medible**: Sin benchmarks reproducibles, las afirmaciones sobre latencia o sobrecoste criptográfico no resisten una revisión técnica senior.

---

## 2. Objetivos de Diseño

Entregar **KoeStream v1.0.0** como proyecto MIT completamente auditable en código fuente con cinco restricciones estrictas:
- **Hot path libre de GC de Dart** desde `Camera2`/`MediaCodec` en Android hasta las cámaras y micrófonos virtuales de Windows y Linux.
- **Tres motores de protocolo reales** tras un trait compartido (`WebRTC`, `RTSP 1.0/2.0`, `SRT`), tanto en modo Abierto (OBS/VLC/FFmpeg/navegadores) como en modo Zero-Trust PQC.
- **Criptografía híbrida post-cuántica** (`X25519 + ML-KEM-768`, `TLS 1.3 X25519MLKEM768`, desafío-respuesta `HMAC-SHA256` anti-replay y AEAD `ChaCha20-Poly1305`) con almacén seguro del SO.
- **Higiene total del repositorio**: Cero DLLs binarias de terceros en Git (filtro DirectShow MIT compilado desde C++ con CMake), UI Flutter modular (`lib/features/*`), `clippy -D warnings` y `flutter analyze` limpios.
- **Benchmarks reproducibles y automatización GitHub**: Un harness CLI (`koestream-bench`) que genera JSON/Markdown consumido directamente por GitHub Pages (`site/engineering.html`).

---

## 3. Arquitectura y Acciones Ejecutadas

1. **Workspace Rust de 5 Crates (`rust/crates/*`)**:
   - Separación modular en `koestream-crypto`, `koestream-media`, `koestream-transport`, `koestream-ffi` (`flutter_rust_bridge` v2) y `koestream-bench`, con `unsafe_code = "deny"` a nivel de workspace (permitido únicamente en `koestream-ffi` para los límites FFI/JNI).
2. **Motor Multi-Protocolo Real**:
   - **WebRTC** sobre `str0m` (sans-I/O ICE + DTLS-SRTP + NACK/RTX), **RTSP 1.0/2.0** (máquina de estados RFC 2326 / RFC 7826 + SDP + UDP/TCP interleaved + `rtsps://`) y **SRT** sobre `srt-tokio` con mux/demux MPEG-TS ISO/IEC 13818-1 propio.
3. **Seguridad Híbrida Post-Cuántica**:
   - Pairing QR compacto (clave `X25519` de 32 B + compromiso SHA-256 de 32 B de la clave `ML-KEM-768` de 1.184 B), `TLS 1.3 X25519MLKEM768` vía `rustls` + `aws-lc-rs`, caché de 1.024 nonces y aislamiento TLS 1.3 PQC siempre activo para control y transferencia de archivos/portapapeles (`:8765` / `:8767`).
4. **Paridad Nativa Multiplataforma**:
   - **Android**: Entrada directa JNI `DirectByteBuffer` desde `Camera2`/`MediaCodec`/`AudioRecord` hacia Rust.
   - **Windows**: Decodificador Media Foundation C++17, salida WASAPI y filtro DirectShow MIT (`native/virtual_cam/filter/`) registrado en `HKEY_CURRENT_USER` (sin permisos de administrador).
   - **Linux**: `libavcodec`/`libswscale` cargado dinámicamente en runtime (VA-API/CPU), `v4l2loopback` y micrófono virtual PipeWire/PulseAudio.
5. **Telemetría Reproducible y CI/CD en GitHub**:
   - Workflows `.github/workflows/ci.yml` (matriz Rust Ubuntu + Windows y Flutter analyze/test), `.github/workflows/pages.yml` (`site/` + `docs/benchmarks/latest.json`) y orquestador de releases en Python stdlib (`scripts/release.py`) para GitHub Releases.

---

## 4. Resultados Medidos (`docs/benchmarks/latest.json`)

Medido en `windows/x86_64` (16 CPUs lógicas, 120 fotogramas/escenario @ 30 FPS, `15.360 B`/fotograma, UTC `2026-12-26T12:08:36Z`):

- **SIMD NV12 → RGBA (1080p)**: `155.11 µs` (`50,996.5 MB/s`) frente a `3,553.92 µs` escalar — **`22.91×` más rápido**.
- **Handshake híbrido `X25519 + ML-KEM-768`**: `129.18 µs` (`7,741 ops/s`), ~2× frente a `X25519` solo (`63.97 µs`).
- **Handshake completo TLS 1.3 `X25519MLKEM768`**: `341.31 µs` (`2,930 ops/s`).
- **AEAD `ChaCha20-Poly1305`**: `670.7 MB/s` (`72.80 µs` por fotograma 1080p de 50 KB) y `651.8 MB/s` (`22.47 µs` por fotograma 720p de 15 KB).
- **Transporte en loopback Zero-Trust PQC**:
  - **0% pérdida**: `RTSP-TCP` `0.18 ms` p50 / `0.30 ms` p99 (`100%`), `WebRTC` `0.32 ms` p50 (`100%`), `RTSP-UDP` `0.22 ms` p50 (`100%`), `SRT` (`40 ms` TSBPD) `46.80 ms` p50 (`100%`).
  - **5% pérdida**: `SRT` mantuvo `99.2%` de entrega en `44.98 ms` p50 / `59.41 ms` p99; `WebRTC` recuperó `99.2%` vía NACK/RTX (cola `452.39 ms` p99); `RTSP-TCP` entregó `100.0%` en `7.04 ms` p50 / `26.79 ms` p99 (modelo de retención HoL); `RTSP-UDP` cayó a `48.3%` sin ARQ.

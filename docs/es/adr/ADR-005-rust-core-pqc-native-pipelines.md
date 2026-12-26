# ADR-005: Core en Rust de 5 Crates, Criptografía Híbrida Post-Cuántica y Pipelines Nativos

- **Estado**: Aceptado (Sustituye a ADR-002 y ADR-004)
- **Fecha**: 2026-12-26

## Contexto
La arquitectura anterior mantenía la red, el empaquetado y la criptografía en Dart, movía los fotogramas por el heap con GC de Flutter, dependía únicamente de `X25519` clásico, incluía una DLL binaria precompilada de cámara virtual en Git y carecía de un pipeline multimedia nativo compilado en Linux.

## Decisión
1. **Workspace Modular de 5 Crates en Rust (`rust/crates/*`)**: Migrar criptografía (`koestream-crypto`), empaquetado/códecs/SIMD (`koestream-media`), red/descubrimiento/archivos (`koestream-transport`), FFI/JNI (`koestream-ffi` vía `flutter_rust_bridge` v2) y benchmarks (`koestream-bench`) a Rust con `unsafe_code = "deny"` a nivel de workspace.
2. **Criptografía Híbrida Post-Cuántica**: Actualizar pairing y TLS a `X25519 + ML-KEM-768` (NIST FIPS 203) con compromiso QR compacto SHA-256 de 32 bytes, `TLS 1.3 X25519MLKEM768` (`rustls` + `aws-lc-rs`), desafío-respuesta `HMAC-SHA256` en tiempo constante con caché de 1.024 nonces, AEAD `ChaCha20-Poly1305` y persistencia en almacenes seguros del SO (Android Keystore, Windows DPAPI, Linux Secret Service).
3. **Motores Multi-Protocolo Reales**: Implementar WebRTC (`str0m` sans-I/O + WHEP), RTSP 1.0/2.0 (UDP unicast / TCP interleaved / `rtsps://`) y SRT (`srt-tokio` + MPEG-TS ISO 13818-1) tras un trait compartido `MediaTransport`.
4. **Plano de Datos Nativo Sin GC de Dart**:
   - **Android**: `Camera2`/`MediaCodec`/`AudioRecord` → JNI `DirectByteBuffer` → Rust.
   - **Windows**: Decodificador WMF C++17, SIMD NV12→RGBA con `yuvutils-rs` (`22.91×` frente a escalar), micrófono virtual WASAPI y filtro DirectShow MIT compilado desde fuente (`native/virtual_cam/filter/`, `HKEY_CURRENT_USER`).
   - **Linux**: `libavcodec`/`libswscale` cargado dinámicamente (VA-API/CPU), `v4l2loopback` y micrófono virtual PipeWire/PulseAudio.
   - **UI Flutter**: Módulos `lib/features/*` que reciben únicamente RPCs de control, telemetría a 4 Hz y preview limitado cuando la pestaña es visible.

## Consecuencias
- **Positivas**: Cero intervención del GC de Dart en el hot path, coste PQC medido y acotado (`129.18 µs` KEM híbrido, `341.31 µs` handshake TLS 1.3 PQC, `670.7 MB/s` AEAD 1080p), repositorio 100% auditable en código fuente sin DLLs binarias y benchmarks reproducibles publicados en GitHub Pages.
- **Compromiso**: Mayor configuración inicial de compilación (Cargo + FRB v2 + CMake/C++17 + Gradle/JNI), compensada por límites claros entre crates y pruebas automatizadas en CI para Linux y Windows.

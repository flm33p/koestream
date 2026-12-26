# ADR-005: Rust 5-Crate Core, Hybrid Post-Quantum Cryptography & Native OS Pipelines

- **Status**: Accepted (Supersedes ADR-002 and ADR-004)
- **Date**: 2026-12-26

## Context
The earlier architecture kept networking, framing, and cryptography inside Dart, routed media frames through Flutter's garbage-collected heap, relied on classical-only `X25519` pairing, committed a prebuilt Windows virtual camera DLL, and lacked a compiled Linux hardware-accelerated media pipeline.

## Decision
1. **Modular 5-Crate Rust Workspace (`rust/crates/*`)**: Move cryptography (`koestream-crypto`), media framing/codecs/SIMD (`koestream-media`), networking/discovery/file transfer (`koestream-transport`), FFI/JNI (`koestream-ffi` via `flutter_rust_bridge` v2), and reproducible benchmarking (`koestream-bench`) into Rust with `unsafe_code = "deny"` at the workspace level.
2. **Hybrid Post-Quantum Cryptography**: Upgrade pairing and TLS to `X25519 + ML-KEM-768` (NIST FIPS 203) with a compact 32-byte SHA-256 QR commitment, `TLS 1.3 X25519MLKEM768` (`rustls` + `aws-lc-rs`), constant-time `HMAC-SHA256` challenge-response with a 1,024-nonce replay cache, `ChaCha20-Poly1305` AEAD, and OS-native keystore persistence (Android Keystore, Windows DPAPI, Linux Secret Service).
3. **Real Multi-Protocol Engines**: Implement WebRTC (`str0m` sans-I/O + WHEP), RTSP 1.0/2.0 (UDP unicast / TCP interleaved / `rtsps://`), and SRT (`srt-tokio` + ISO 13818-1 MPEG-TS) behind a shared `MediaTransport` trait.
4. **Zero-Dart-GC Native Data-Plane**:
   - **Android**: `Camera2`/`MediaCodec`/`AudioRecord` → JNI `DirectByteBuffer` → Rust.
   - **Windows**: C++17 WMF decoder, `yuvutils-rs` SIMD NV12→RGBA (`22.91×` vs scalar), WASAPI virtual mic, and source-compiled MIT DirectShow capture filter (`native/virtual_cam/filter/`, `HKEY_CURRENT_USER`).
   - **Linux**: Dynamically loaded `libavcodec`/`libswscale` (VA-API/CPU fallback), `v4l2loopback`, and PipeWire/PulseAudio virtual mic.
   - **Flutter UI**: Modular feature directories (`lib/features/*`) receiving only control RPCs, 4 Hz telemetry, and throttled preview frames when visible.

## Consequences
- **Positive**: Zero Dart GC involvement in the streaming hot path, verified PQC overhead (`129.18 µs` hybrid KEM, `341.31 µs` TLS 1.3 PQC handshake, `670.7 MB/s` AEAD 1080p), 100% source-auditable builds without committed binary DLLs, and reproducible benchmarks published directly to GitHub Pages.
- **Trade-off**: Slightly more build wiring (Cargo + FRB v2 + CMake/C++17 + Gradle/JNI), offset by clear crate boundaries and isolated unit/integration tests across Linux and Windows CI.

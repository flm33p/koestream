# Engineering Portfolio Case Study — KoeStream v1.0.0

🌐 **Language:** [**🇬🇧 English**](PORTFOLIO_CASE_STUDY.md) | [**🇪🇸 Español**](../es/PORTFOLIO_CASE_STUDY.md)

> **Project Summary**: Designing and shipping a cross-platform, low-latency camera and microphone streaming suite for **Windows, Linux, and Android** powered by a **5-crate Rust workspace**, **hybrid post-quantum cryptography (`X25519 + ML-KEM-768`)**, **three real streaming protocols**, and **100% native OS media pipelines** — with reproducible benchmarks and automated GitHub CI/CD & Pages.

---

## 1. Situation & Engineering Problem

Early mobile-to-desktop webcam setups suffered from four structural systems bottlenecks:
1. **High-friction setup & fragile networking**: Requiring wireless ADB pairing or custom framing wrappers that lacked real packet-loss recovery (`NACK/RTX`, `ARQ`).
2. **Managed-runtime overhead in the media hot path**: Passing raw video NALUs and 48 kHz PCM buffers through a UI runtime (Dart isolate copies / GC pressure) and scalar CPU NV12→RGBA conversion wastes latency and CPU budget.
3. **Security gaps on shared WiFi**: Trusting unverified peer IDs, leaving media unencrypted, or relying on binary third-party virtual camera DLLs committed directly into Git.
4. **Lack of measurable evidence**: Protocol and cryptography claims mean little in a senior engineering review without reproducible benchmarks.

---

## 2. Task & Design Goals

Deliver **KoeStream v1.0.0** as a source-auditable, MIT-licensed engineering suite meeting five strict constraints:
- **Zero-Dart-GC hot path** from Android `Camera2`/`MediaCodec` to Windows/Linux virtual cameras and microphones.
- **Three real protocol engines** behind a shared trait (`WebRTC`, `RTSP 1.0/2.0`, `SRT`) supporting both Open (OBS/VLC/FFmpeg/browser compatible) and Zero-Trust PQC modes.
- **Hybrid post-quantum cryptography** (`X25519 + ML-KEM-768`, `TLS 1.3 X25519MLKEM768`, `HMAC-SHA256` replay-safe auth, `ChaCha20-Poly1305` AEAD) with OS-native keystore persistence.
- **Full source cleanliness**: No committed third-party binary DLLs (compile the MIT DirectShow filter from C++ source via CMake), modular Flutter UI (`lib/features/*`), and clean `clippy -D warnings` + `flutter analyze`.
- **Reproducible benchmarks & GitHub automation**: A CLI harness (`koestream-bench`) generating machine-readable JSON/Markdown consumed directly by the GitHub Pages site (`site/engineering.html`).

---

## 3. Architecture & Actions Taken

1. **5-Crate Rust Workspace (`rust/crates/*`)**:
   - Separated concerns cleanly into `koestream-crypto`, `koestream-media`, `koestream-transport`, `koestream-ffi` (`flutter_rust_bridge` v2), and `koestream-bench`, with `unsafe_code = "deny"` at the workspace level (overridden only in `koestream-ffi` for FFI/JNI boundaries).
2. **Real Multi-Protocol Engine**:
   - Built **WebRTC** on `str0m` (sans-I/O ICE + DTLS-SRTP + NACK/RTX), **RTSP 1.0/2.0** (RFC 2326 / RFC 7826 state machine + SDP + UDP/TCP interleaved + `rtsps://`), and **SRT** on `srt-tokio` with a custom ISO/IEC 13818-1 MPEG-TS mux/demux.
3. **Hybrid Post-Quantum Security**:
   - Implemented compact QR pairing (32-byte `X25519` key + 32-byte SHA-256 commitment to the 1,184-byte `ML-KEM-768` encapsulation key), `TLS 1.3 X25519MLKEM768` via `rustls` + `aws-lc-rs`, a 1,024-nonce replay cache, and always-on TLS 1.3 PQC isolation for control and chunked file/clipboard transfer (`:8765` / `:8767`).
4. **Native Cross-Platform Media Parity**:
   - **Android**: Direct JNI `DirectByteBuffer` ingress from `Camera2`/`MediaCodec`/`AudioRecord` into Rust.
   - **Windows**: C++17 Media Foundation decoder, WASAPI output, and clean-room MIT DirectShow capture filter (`native/virtual_cam/filter/`) registered under `HKEY_CURRENT_USER` (no admin required).
   - **Linux**: Runtime-loaded `libavcodec`/`libswscale` (VA-API/CPU fallback), `v4l2loopback`, and PipeWire/PulseAudio virtual microphone.
5. **Reproducible Telemetry & GitHub CI/CD**:
   - Built `.github/workflows/ci.yml` (Ubuntu + Windows Rust matrix + Flutter analyze/test), `.github/workflows/pages.yml` (publishing `site/` + `docs/benchmarks/latest.json`), and a stdlib Python release orchestrator (`scripts/release.py`) targeting GitHub Releases.

---

## 4. Measured Results (`docs/benchmarks/latest.json`)

Measured on `windows/x86_64` (16 logical CPUs, 120 frames/scenario @ 30 FPS, `15,360 B`/frame, UTC `2026-12-26T12:08:36Z`):

- **SIMD NV12 → RGBA (1080p)**: `155.11 µs` (`50,996.5 MB/s`) vs. `3,553.92 µs` scalar — **`22.91×` faster**.
- **Hybrid `X25519 + ML-KEM-768` handshake**: `129.18 µs` (`7,741 ops/s`), only ~2× `X25519`-only (`63.97 µs`).
- **Full TLS 1.3 `X25519MLKEM768` handshake**: `341.31 µs` (`2,930 ops/s`).
- **`ChaCha20-Poly1305` AEAD**: `670.7 MB/s` (`72.80 µs` per 50 KB 1080p frame) and `651.8 MB/s` (`22.47 µs` per 15 KB 720p frame).
- **Zero-Trust PQC loopback transport**:
  - At **0% loss**: `RTSP-TCP` `0.18 ms` p50 / `0.30 ms` p99 (`100%`), `WebRTC` `0.32 ms` p50 (`100%`), `RTSP-UDP` `0.22 ms` p50 (`100%`), `SRT` (`40 ms` TSBPD) `46.80 ms` p50 (`100%`).
  - At **5% packet loss**: `SRT` maintained `99.2%` delivery at `44.98 ms` p50 / `59.41 ms` p99; `WebRTC` recovered `99.2%` via NACK/RTX (tail `452.39 ms` p99); `RTSP-TCP` delivered `100.0%` at `7.04 ms` p50 / `26.79 ms` p99 (inline HoL stall model); `RTSP-UDP` dropped to `48.3%` without ARQ.

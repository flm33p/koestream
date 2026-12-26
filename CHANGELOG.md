# Changelog — KoeStream

All notable changes to **KoeStream** are documented in this file in both English and Spanish, adhering to [Semantic Versioning](https://semver.org/) and [Conventional Commits](https://www.conventionalcommits.org/).

## [v1.0.0] — 2026-12-26

### 🇬🇧 English Release Notes / 🇪🇸 Notas de la Versión

#### ✨ Highlights / Novedades Principales
- **Rust 5-Crate Core Workspace (`rust/crates/*`)**: `koestream-crypto`, `koestream-media`, `koestream-transport`, `koestream-ffi` (`flutter_rust_bridge` v2), and `koestream-bench`.
- **Hybrid Post-Quantum Cryptography (Zero-Trust)**: `X25519 + ML-KEM-768` (NIST FIPS 203) key agreement, `TLS 1.3 X25519MLKEM768` (`rustls` + `aws-lc-rs`), `HMAC-SHA256` challenge-response with bounded replay cache, `ChaCha20-Poly1305` AEAD, compact QR commitment + 6-digit SAS pairing, and OS keystore persistence (Android Keystore, Windows DPAPI, Linux Secret Service).
- **Real 3-Protocol Transport Engine**: Pull-server architecture on Android supporting **WebRTC** (`str0m` sans-I/O, WHEP in Open mode, PQC + SFrame AEAD in Zero-Trust mode), **RTSP 1.0/2.0** (UDP unicast / TCP interleaved `$` / `rtsps://`), and **SRT** (`srt-tokio` + ISO 13818-1 MPEG-TS mux/demux).
- **100% Native Data-Plane (Zero Dart GC Hot Path)**: Android `Camera2`/`MediaCodec`/`AudioRecord` via JNI `DirectByteBuffer` → Rust → Windows WMF + SIMD NV12→RGBA (`22.91×` vs scalar) + source-compiled MIT DirectShow filter + WASAPI, and Linux `libavcodec` (VA-API/CPU fallback) + `v4l2loopback` + PipeWire/PulseAudio.
- **Discovery, USB ADB Tunnel & Always-On E2EE File/Clipboard Transfer**: mDNS (`_koestream._tcp.local`), UDP broadcast beacons, bounded subnet scanner, `adb forward` manager, and chunked SHA-256-verified TLS 1.3 PQC file/clipboard transfer.
- **Modular Flutter UI (`lib/features/*`)**: Clean feature modules (`devices`, `av_monitor`, `file_share`, `settings`, `mobile_server`) with hot-swappable EN/ES localization, system tray, custom hotkeys, and OLED Black Curtain.
- **Reproducible Benchmarks (`koestream-bench`)**: Microbenchmarks and 24-scenario loopback E2E matrix published in [`docs/benchmarks/latest.md`](docs/benchmarks/latest.md) and [`docs/benchmarks/latest.json`](docs/benchmarks/latest.json).
- **GitHub CI/CD & Pages**: MIT `LICENSE`, `THIRD_PARTY_LICENSES.md`, `.github/workflows/ci.yml` (Ubuntu + Windows Rust & Flutter), `.github/workflows/pages.yml` (`site/`), and GitHub Releases orchestrator (`scripts/release.py`).

# KoeStream

🌐 **Language / Idioma:** [**🇬🇧 English**](README.md) | [**🇪🇸 Español**](README.es.md)

[![CI](https://github.com/flm33p/koestream/actions/workflows/ci.yml/badge.svg)](https://github.com/flm33p/koestream/actions/workflows/ci.yml)
[![Pages](https://github.com/flm33p/koestream/actions/workflows/pages.yml/badge.svg)](https://flm33p.github.io/koestream/)
[![License: MIT](https://img.shields.io/badge/license-MIT-e4f222?style=flat-square&labelColor=0f1011)](LICENSE)
![Version](https://img.shields.io/badge/version-1.0.0-d0d6e0?style=flat-square&labelColor=0f1011)
![Platforms](https://img.shields.io/badge/platforms-Windows%20%7C%20Linux%20%7C%20Android-27a644?style=flat-square&labelColor=0f1011)

**KoeStream** turns an Android phone into a studio-grade wireless or USB virtual camera and microphone for **Windows** and **Linux** — engineered around a **5-crate Rust core**, **hybrid post-quantum cryptography (`X25519 + ML-KEM-768`)**, a **100% native media data-plane** (zero Dart GC in the hot path), and **three real streaming protocols** (WebRTC, RTSP 1.0/2.0, SRT).

- **Live Website:** [flm33p.github.io/koestream](https://flm33p.github.io/koestream/)
- **Interactive Architecture & Benchmarks:** [flm33p.github.io/koestream/engineering.html](https://flm33p.github.io/koestream/engineering.html)
- **Releases:** [github.com/flm33p/koestream/releases](https://github.com/flm33p/koestream/releases)

---

## ✨ Engineering Highlights

- **Rust 5-Crate Core (`rust/crates/*`)**: `koestream-crypto`, `koestream-media`, `koestream-transport`, `koestream-ffi` (`flutter_rust_bridge` v2), and `koestream-bench`.
- **Zero-Dart-GC Native Data-Plane**:
  - **Android**: `Camera2` + `MediaCodec` (H.264/H.265/AV1) + `AudioRecord` (48 kHz) push frames over JNI `DirectByteBuffer` straight into Rust.
  - **Windows**: Media Foundation decoder + SIMD NV12→RGBA (`yuvutils-rs`) + source-compiled MIT DirectShow virtual camera filter (`native/virtual_cam/filter/`, `HKEY_CURRENT_USER` registration, no admin required) + WASAPI virtual microphone routing.
  - **Linux**: `libavcodec`/`libswscale` (VA-API/CPU fallback via runtime `libloading`) + `v4l2loopback` (`/dev/videoX`) + PipeWire/PulseAudio virtual microphone.
- **Hybrid Post-Quantum Zero-Trust Security (`koestream-crypto`)**:
  - **Key Agreement**: `X25519 + ML-KEM-768` (NIST FIPS 203) combined via `HKDF-SHA256`, plus **TLS 1.3 `X25519MLKEM768`** (`rustls` + `aws-lc-rs`).
  - **Mutual Pairing & Replay Defense**: Compact QR pairing (32-byte `X25519` key + 32-byte SHA-256 commitment to the 1,184-byte `ML-KEM-768` key) or 6-digit SAS verification, enforced by `HMAC-SHA256` challenge-response with a 1,024-nonce replay cache.
  - **Media & File Encryption**: `ChaCha20-Poly1305` AEAD (RFC 8439) for media frames, and **always-on TLS 1.3 PQC** for control/pairing/chunked file & clipboard transfer on port `:8765` (isolated from Open-mode media streaming).
  - **OS Keystore Persistence**: Android Keystore, Windows DPAPI, and Linux Secret Service (`keyring`).
- **Real 3-Protocol Engine (`koestream-transport`)**:
  - **WebRTC** (`str0m` sans-I/O, ICE + DTLS-SRTP, NACK/RTX, WHEP pull server in Open mode, PQC + SFrame-style AEAD in Zero-Trust mode).
  - **RTSP 1.0 / 2.0** (RFC 2326 / RFC 7826, UDP unicast, TCP interleaved `$`, `rtsps://` over TLS 1.3 PQC, automatic USB ADB tunnel transport).
  - **SRT** (`srt-tokio` listener + ISO/IEC 13818-1 MPEG-TS mux/demux, TSBPD + ARQ NAK + `TLPKTDROP`).
- **Triple-Layer Discovery, Auto-Connect & Modular Flutter UI**:
  - mDNS (`_koestream._tcp.local`), UDP broadcast beacons (`:8766`), bounded async subnet port scanner (`:8765`), and USB `adb forward` manager.
  - Auto-connect for paired phones with automatic recovery on brief Wi-Fi micro-drops (manual disconnect suppresses auto-reconnect until the phone restarts).
  - Always-on PQC bidirectional file, folder, and clipboard transfer with default manual incoming confirmation, Windows Drag & Drop, Android Share Sheet integration, and Android `Downloads/KoeStream` export.
  - Real Windows DirectShow Virtual Camera registry verification (`HKCU`/`HKLM`) with 1-click **Register / Repair Virtual Camera** button, plus guided Virtual Audio setup (official VB-CABLE link and user-confirmed VoiceMeeter install via `winget`).
  - Persistent JSON preferences, up to 400% microphone gain boost, custom mobile quality profiles, 10-second live Mobile→PC benchmark recorder, EN/ES i18n, system tray, custom hotkeys, and OLED Black Curtain.

---

## 📐 System Architecture

```mermaid
flowchart LR
    subgraph Android ["Android Sender (Kotlin + JNI)"]
        Cam["Camera2 + MediaCodec\nH.264 / H.265 / AV1"]
        Mic["AudioRecord 48 kHz\nNS / AEC"]
    end

    subgraph Rust ["Rust 5-Crate Workspace (rust/crates/*)"]
        Media["koestream-media\nOpus · PCM · RTP · MPEG-TS · SIMD"]
        Crypto["koestream-crypto\nX25519 + ML-KEM-768 · TLS 1.3 PQC · AEAD"]
        Trans["koestream-transport\nWebRTC (str0m) · RTSP 1.0/2.0 · SRT"]
        Ffi["koestream-ffi\nFRB v2 (Control + 4 Hz Telemetry)"]
    end

    subgraph Desktop ["Desktop Receiver (Windows & Linux)"]
        Win["Windows: WMF + DirectShow Filter\n(HKCU, MIT) + WASAPI"]
        Lin["Linux: libavcodec (VA-API/CPU)\nv4l2loopback + PipeWire/PulseAudio"]
    end

    Cam -->|"JNI DirectByteBuffer"| Media
    Mic -->|"JNI DirectByteBuffer"| Media
    Media --> Crypto --> Trans
    Trans --> Win
    Trans --> Lin
    Ffi -.->|"Control / Preview only"| Desktop
```

---

## 📊 Measured Benchmark Highlights

Source: [`docs/benchmarks/latest.md`](docs/benchmarks/latest.md) | [`docs/benchmarks/latest.json`](docs/benchmarks/latest.json) (`windows/x86_64`, 16 logical CPUs, 120 frames/scenario @ 30 FPS, `15,360 B`/frame, UTC `2026-12-26T12:08:36Z`).

### Microbenchmarks

| Benchmark | Mean (µs) | Throughput | Notes |
| :--- | :---: | :---: | :--- |
| `color/nv12_to_rgba_1080p_simd` | `155.11` | `50,996.5 MB/s` | **22.91× faster** than scalar (`3,553.92 µs`) |
| `handshake/hybrid_x25519_mlkem768` | `129.18` | `7,741 ops/s` | `X25519`-only baseline: `63.97 µs` |
| `tls/tls13_pqc_x25519mlkem768_handshake` | `341.31` | `2,930 ops/s` | Full TLS 1.3 PQC handshake |
| `aead/chacha20poly1305_1080p_50kb` | `72.80` | `670.7 MB/s` | 720p (15 KB): `22.47 µs` (`651.8 MB/s`) |
| `auth/hmac_sha256_challenge_sign_verify` | `0.39` | `2,586,318 ops/s` | Constant-time challenge verification |
| `opus/encode_decode_20ms_48khz` | `55.50` | `18,019 ops/s` | Pure-Rust MIT `opus-pure` |

### Loopback E2E Snapshot (Zero-Trust PQC Mode)

| Protocol | 0% Loss (p50 / Delivery) | 2% Loss (p50 / Delivery) | 5% Loss (p50 / p99 / Delivery) |
| :--- | :---: | :---: | :---: |
| **RTSP-TCP** | `0.18 ms` / `100.0%` | `3.51 ms` / `100.0%` | `7.04 ms` / `26.79 ms` / `100.0%` |
| **RTSP-UDP** | `0.22 ms` / `100.0%` | `3.46 ms` / `75.0%` | `6.79 ms` / `7.06 ms` / `48.3%` |
| **WebRTC** | `0.32 ms` / `100.0%` | `3.60 ms` / `100.0%` | `156.94 ms` / `452.39 ms` / `99.2%` |
| **SRT** (`40 ms` TSBPD) | `46.80 ms` / `100.0%` | `46.19 ms` / `100.0%` | `44.98 ms` / `59.41 ms` / `99.2%` |

### Real-Device Wi-Fi LAN Snapshot (Android → Windows, Zero-Trust PQC)

Measured directly via **A/V Monitor → Measure 10s (Benchmark)** (`2026-12-28`, 2 s warm-up + 10 s @ 4 Hz per scenario, 24/24 scenarios passed with `0.0%` loss).

| Protocol (`1920×1080@30`) | Connect | RTT p50 / p99 | Jitter (mean) | FPS (avg / min) | Bitrate |
| :--- | :---: | :---: | :---: | :---: | :---: |
| **WebRTC** | `61 ms` | `18.20` / `28.46 ms` | `6.75 ms` | `29.6` / `28.0` | `4.68 Mbps` |
| **RTSP-TCP** | `421 ms` | `16.07` / `25.88 ms` | `6.11 ms` | `30.0` / `29.0` | `5.05 Mbps` |
| **RTSP-UDP** | `145 ms` | `19.97` / `28.17 ms` | `5.71 ms` | `30.0` / `29.0` | `5.05 Mbps` |
| **SRT** | `65 ms` | `16.51` / `21.25 ms` | `6.66 ms` | `30.0` / `29.0` | `5.40 Mbps` |

> Note: `koestream-bench` E2E results measure real sender/receiver transport overhead over `127.0.0.1` loopback (without Camera2/MediaCodec capture or Wi-Fi radio delay). Real phone-to-PC telemetry can be captured directly from Desktop **A/V Monitor → Measure 10s (Benchmark)**. Full 24-scenario matrix (Open vs. Zero-Trust PQC) and impairment methodology: [**docs/en/PROTOCOLS_AND_BENCHMARKS.md**](docs/en/PROTOCOLS_AND_BENCHMARKS.md).

---

## 📚 Documentation

| Document | 🇬🇧 English | 🇪🇸 Español |
| :--- | :---: | :---: |
| **System Architecture** | [docs/en/ARCHITECTURE.md](docs/en/ARCHITECTURE.md) | [docs/es/ARCHITECTURE.md](docs/es/ARCHITECTURE.md) |
| **Zero-Trust Security & PQC** | [docs/en/SECURITY_AND_CRYPTO.md](docs/en/SECURITY_AND_CRYPTO.md) | [docs/es/SECURITY_AND_CRYPTO.md](docs/es/SECURITY_AND_CRYPTO.md) |
| **Protocols & Benchmarks** | [docs/en/PROTOCOLS_AND_BENCHMARKS.md](docs/en/PROTOCOLS_AND_BENCHMARKS.md) | [docs/es/PROTOCOLS_AND_BENCHMARKS.md](docs/es/PROTOCOLS_AND_BENCHMARKS.md) |
| **Portfolio Case Study (STAR)** | [docs/en/PORTFOLIO_CASE_STUDY.md](docs/en/PORTFOLIO_CASE_STUDY.md) | [docs/es/PORTFOLIO_CASE_STUDY.md](docs/es/PORTFOLIO_CASE_STUDY.md) |
| **Architecture Decision Records** | [docs/en/adr/](docs/en/adr/README.md) | [docs/es/adr/](docs/es/adr/README.md) |

---

## 🚀 Quick Start

```bash
# 1. Verify Rust 5-crate workspace
cargo fmt --manifest-path rust/Cargo.toml --all -- --check
cargo clippy --manifest-path rust/Cargo.toml --workspace --all-targets -- -D warnings
cargo test --manifest-path rust/Cargo.toml --workspace

# 2. Verify Flutter UI & run tests
flutter pub get
flutter analyze
flutter test

# 3. Run in development mode
flutter run -d windows    # Windows Desktop Client
flutter run -d linux      # Linux Desktop Client
flutter run -d android    # Android Streaming Server

# 4. Reproduce benchmarks (generates JSON + Markdown tables)
cargo run --release --manifest-path rust/Cargo.toml -p koestream-bench -- --all

# 5. Build & package releases (Windows / Linux / Android)
python scripts/release.py --only-build --platform windows
python scripts/release.py --only-build --platform android
python scripts/release.py --only-build --platform linux

# 6. Publish a GitHub Release (uses GITHUB_TOKEN REST API, or falls back to `gh` CLI)
python scripts/release.py --dry-run --bump minor
python scripts/release.py --bump minor
```

---

## ⚖️ License

Released under the [MIT License](LICENSE) (`Copyright (c) 2026 flm33p`).
Third-party crate, package, and protocol-compatibility attributions (including the clean-room MIT DirectShow filter compatibility notice for UnityCapture) are documented in [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md).

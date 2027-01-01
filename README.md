<div align="center">

# KoeStream

**Connect your Android phone to your PC over Wi-Fi or USB cable and use it as a webcam for video calls and/or as a microphone for your apps on Windows and Linux. No accounts, no cloud, end-to-end post-quantum encrypted with minimal latency. Plus, you can share files.**

🇬🇧 **English** | 🇪🇸 [Leer en Español](README.es.md)

[![CI](https://github.com/flm33p/koestream/actions/workflows/ci.yml/badge.svg)](https://github.com/flm33p/koestream/actions/workflows/ci.yml)
[![Pages](https://github.com/flm33p/koestream/actions/workflows/pages.yml/badge.svg)](https://koestream.flm33p.com/)
![Rust Core](https://img.shields.io/badge/Rust-5--crate%20core-d0d6e0?style=flat-square&labelColor=0f1011)
![Flutter](https://img.shields.io/badge/Flutter-UI%20Control%20Plane-02569B?style=flat-square&labelColor=0f1011)
![PQC](https://img.shields.io/badge/Security-X25519%20%2B%20ML--KEM--768-27a644?style=flat-square&labelColor=0f1011)
[![License: MIT](https://img.shields.io/badge/license-MIT-e4f222?style=flat-square&labelColor=0f1011)](LICENSE)

[Website](https://koestream.flm33p.com/) · [Architecture & Benchmarks](https://koestream.flm33p.com/engineering.html) · [Releases](https://github.com/flm33p/koestream/releases) · [Security](docs/en/SECURITY_AND_CRYPTO.md) · [ADRs](docs/en/adr/README.md)

</div>

---

## Why I Built This

I started KoeStream with two goals:

1. **A practical, private daily tool**: I wanted to reuse my Android phone as a clean webcam and mic for Discord, Zoom, Meet, and OBS over Wi-Fi or USB — with no subscriptions, no accounts, and no video ever leaving my local network.
2. **A hands-on systems engineering lab**: building a real-time media pipeline end-to-end let me go deep into a **5-crate Rust core**, **native C++/OS integrations** (DirectShow virtual camera, Media Foundation, WASAPI, `v4l2loopback`, `libavcodec`, PipeWire/PulseAudio), **Android `Camera2` + `MediaCodec` over JNI `DirectByteBuffer`**, and **hybrid post-quantum cryptography** (`X25519 + ML-KEM-768`, NIST FIPS 203).

The architecture follows one simple rule: **keep raw video and audio out of Dart**. Flutter handles UI, configuration, and 4 Hz telemetry, while every media frame stays strictly in Kotlin/JNI → Rust → native OS drivers.

---

## Architecture & Project Structure

```mermaid
flowchart LR
    subgraph Android ["Android Sender (Kotlin + JNI)"]
        Cam["Camera2 + MediaCodec\nH.264 / H.265 / AV1"]
        Mic["AudioRecord 48 kHz\nNS / AEC"]
    end

    subgraph Rust ["Rust 5-Crate Core (rust/crates/*)"]
        Media["koestream-media\nOpus · PCM · RTP · MPEG-TS · SIMD"]
        Crypto["koestream-crypto\nX25519 + ML-KEM-768 · TLS 1.3 · AEAD"]
        Trans["koestream-transport\nWebRTC · RTSP 1.0/2.0 · SRT"]
        Ffi["koestream-ffi\nFRB v2 (Control + 4 Hz Telemetry)"]
    end

    subgraph Desktop ["Desktop Receiver (Windows & Linux)"]
        Win["Windows: WMF + DirectShow\n(HKCU, MIT) + WASAPI"]
        Lin["Linux: libavcodec + v4l2loopback\n+ PipeWire / PulseAudio"]
    end

    Cam -->|"JNI DirectByteBuffer"| Media
    Mic -->|"JNI DirectByteBuffer"| Media
    Media --> Crypto --> Trans
    Trans --> Win
    Trans --> Lin
    Ffi -.->|"Control / Preview only"| Desktop
```

| Module | Stack | Role |
| :--- | :--- | :--- |
| [`rust/crates/koestream-crypto`](rust/crates/koestream-crypto) | Rust, `ml-kem`, `x25519-dalek`, `rustls` | Hybrid PQC (`X25519 + ML-KEM-768`), TLS 1.3, single-use OTP pairing, `ChaCha20-Poly1305`, OS keystore persistence |
| [`rust/crates/koestream-media`](rust/crates/koestream-media) | Rust, `opus-pure`, `yuvutils-rs`, `libloading` | RTP/MPEG-TS packetizers, SIMD NV12→RGBA, throttled preview buffer, Windows/Linux media backends |
| [`rust/crates/koestream-transport`](rust/crates/koestream-transport) | Rust, `str0m`, `srt-tokio`, `mdns-sd` | WebRTC/WHEP, RTSP 1.0/2.0, SRT, LAN discovery, USB ADB tunnels, E2EE file & clipboard transfer |
| [`rust/crates/koestream-ffi`](rust/crates/koestream-ffi) | Rust, `flutter_rust_bridge` v2, `jni` | Typed control API, 4 Hz telemetry, Android JNI entrypoints, runtime orchestration |
| [`rust/crates/koestream-bench`](rust/crates/koestream-bench) | Rust, `criterion` | Reproducible microbenchmarks and 24-scenario loopback E2E latency/loss matrix |
| [`lib/`](lib/) | Flutter / Dart | Modular desktop & mobile UI (`devices`, `av_monitor`, `file_share`, `settings`, `mobile_server`), EN/ES i18n |
| [`native/`](native/) & [`android/`](android/) | C++17, Kotlin, Android SDK | Source-compiled MIT DirectShow filter (`HKCU`), WMF/WASAPI wrappers, `Camera2`/`MediaCodec`/Keystore |

---

## Protocols & Measured Performance

All three protocols work in both **Open mode** (direct compatibility with OBS, VLC, FFmpeg, browsers) and **Zero-Trust PQC mode**:

| Protocol (`1920×1080@30` Wi-Fi LAN) | Best For | Trade-off | RTT p50 / p99 | FPS (avg) |
| :--- | :--- | :--- | :---: | :---: |
| **WebRTC** | Default for Discord, Zoom, Meet & browsers | Handles packet loss (NACK/RTX); slightly more setup | `18.2 / 28.5 ms` | `29.6` |
| **RTSP-TCP / UDP** | USB cable, OBS Studio, VLC & FFmpeg | Lowest overhead on clean LAN/USB; UDP drops frames on loss | `16.1 / 25.9 ms` | `30.0` |
| **SRT** | Unstable Wi-Fi & live streaming | Fixed 40 ms jitter buffer trades a tiny delay for stability | `16.5 / 21.3 ms` | `30.0` |

**Rust core microbenchmark highlights** (`windows/x86_64`, [`docs/benchmarks/latest.json`](docs/benchmarks/latest.json)):
- **NV12 → RGBA 1080p (SIMD):** `155.1 µs` (`22.91×` faster than scalar `3,553.9 µs`).
- **Hybrid `X25519 + ML-KEM-768` handshake:** `129.2 µs` (`7,741 ops/s`); full TLS 1.3 PQC handshake: `341.3 µs`.
- **`ChaCha20-Poly1305` 1080p (50 KB):** `72.8 µs` (`670.7 MB/s`).

> Full 24-scenario loopback matrix (0% / 2% / 5% loss) and live real-device charts are available on the [Engineering page](https://koestream.flm33p.com/engineering.html) and in [docs/en/PROTOCOLS_AND_BENCHMARKS.md](docs/en/PROTOCOLS_AND_BENCHMARKS.md).

---

## Key Features

- **Zero-Dart-GC hot path** — hardware H.264/H.265/AV1 encoding on Android straight into Rust and native OS drivers.
- **Zero-Trust PQC security** — `X25519 + ML-KEM-768` pairing via QR or 6-digit single-use PIN (TTL + rate-limit), persistent keys in Windows DPAPI, Linux Secret Service, and Android Keystore.
- **Always-on E2EE file & clipboard transfer** — send files, folders, or clipboard text directly between phone and PC over TLS 1.3 PQC with incoming confirmation.
- **Auto-discovery & USB ADB tunnel** — mDNS, UDP beacons, subnet scan, and plug-and-play USB forwarding with brief Wi-Fi micro-drop auto-reconnect.
- **Guided virtual drivers** — 1-click HKCU DirectShow virtual camera registration on Windows (no admin needed), `v4l2loopback` auto-discovery on Linux, and virtual audio setup helpers.
- **Optional offline local dictation (Desktop)** — on-demand dynamic ONNX Runtime + MIT Moonshine Streaming Tiny (ES/EN, ~50 MB) verified with SHA-256, typing directly at the cursor with a customizable shortcut and zero VB-CABLE setup.
- **In-app SHA-256 verified updates** — daily non-blocking release check against GitHub Releases with verified 1-click installation on Windows and Android, plus peer version mismatch awareness.
- **Built for long calls** — foreground service with wake/Wi-Fi locks, OLED Black Curtain power-saver, up to 400% mic gain boost, custom hotkeys, system tray, and EN/ES UI.

---

## Quick Start

### Use Prebuilt Releases
Download the latest artifacts from [GitHub Releases](https://github.com/flm33p/koestream/releases):
- **Android:** [`koestream-android.apk`](https://github.com/flm33p/koestream/releases/latest/download/koestream-android.apk) (`arm64-v8a`)
- **Windows:** [`koestream-windows-x64-setup.exe`](https://github.com/flm33p/koestream/releases/latest/download/koestream-windows-x64-setup.exe) (1-click installer, registers DirectShow virtual camera without admin) or [`koestream-windows-x64.zip`](https://github.com/flm33p/koestream/releases/latest/download/koestream-windows-x64.zip) (portable)
- **Linux:** [`koestream-linux-x64.tar.gz`](https://github.com/flm33p/koestream/releases/latest/download/koestream-linux-x64.tar.gz) (portable, uses system `libavcodec`, `v4l2loopback`, and PipeWire/PulseAudio)

### Build & Verify Locally
```bash
# 1. Verify Rust workspace
cargo fmt --manifest-path rust/Cargo.toml --all -- --check
cargo clippy --manifest-path rust/Cargo.toml --workspace --all-targets -- -D warnings
cargo test --manifest-path rust/Cargo.toml --workspace

# 2. Verify Flutter UI
flutter pub get
flutter analyze
flutter test

# 3. Run in development mode
flutter run -d windows    # or -d linux / -d android

# 4. Build portable release packages
python scripts/release.py --only-build --platform windows
python scripts/release.py --only-build --platform android
python scripts/release.py --only-build --platform linux
```

---

## Documentation

* **[System Architecture](docs/en/ARCHITECTURE.md)** — End-to-end pipeline, threading, and OS boundaries.
* **[Security & Post-Quantum Crypto](docs/en/SECURITY_AND_CRYPTO.md)** — Hybrid KEM, pairing, replay protection, and keystores.
* **[Protocols & Benchmarks](docs/en/PROTOCOLS_AND_BENCHMARKS.md)** — Full 24-scenario matrix, methodology, and real-device results.
* **[Portfolio Case Study (STAR)](docs/en/PORTFOLIO_CASE_STUDY.md)** — Problem, trade-offs, and engineering outcomes.
* **[Architecture Decision Records (ADRs)](docs/en/adr/README.md)** · **[Third-Party Licenses](THIRD_PARTY_LICENSES.md)** · **[Changelog](CHANGELOG.md)**

---

## License

Released under the [MIT License](LICENSE) (`Copyright (c) 2026 flm33p`).
Third-party crate and compatibility notices (including the clean-room MIT DirectShow filter compatibility notice for UnityCapture) are listed in [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md).

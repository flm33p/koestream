# Third-Party Licenses & Attributions — KoeStream

KoeStream itself is released under the [MIT License](LICENSE) (`Copyright (c) 2026 flm33p`).
This file documents the key open-source dependencies, platform libraries, and protocol-compatible attributions used across the Rust workspace, Flutter/Dart UI, Android client/server, Windows native layer, and Linux native layer.

> Note: Exact transitive versions are pinned in `rust/Cargo.lock` and `pubspec.lock`.

---

## 1. Rust Workspace Crates (`rust/Cargo.toml`)

| Crate | License | Role in KoeStream |
| :--- | :--- | :--- |
| `ml-kem` | Apache-2.0 OR MIT | NIST FIPS 203 ML-KEM-768 post-quantum KEM |
| `x25519-dalek` | BSD-3-Clause | X25519 Diffie-Hellman key agreement |
| `chacha20poly1305` | Apache-2.0 OR MIT | RFC 8439 ChaCha20-Poly1305 AEAD |
| `hkdf`, `hmac`, `sha2` | MIT OR Apache-2.0 | Key derivation, HMAC-SHA256 challenge-response, SHA-256 |
| `rand` | MIT OR Apache-2.0 | Cryptographically secure RNG |
| `zeroize` | Apache-2.0 OR MIT | Zeroing sensitive key material in memory |
| `subtle` | BSD-3-Clause | Constant-time equality comparisons |
| `rustls`, `tokio-rustls`, `rustls-pki-types` | Apache-2.0 OR ISC OR MIT | TLS 1.3 with post-quantum `X25519MLKEM768` |
| `aws-lc-rs` (via `rustls` / `str0m` / `rcgen`) | ISC AND (Apache-2.0 OR ISC) | Cryptographic backend supporting hybrid PQC TLS 1.3 |
| `rcgen` | MIT OR Apache-2.0 | Self-signed LAN X.509 certificate generation |
| `tokio` | MIT | Async runtime |
| `str0m` | MIT OR Apache-2.0 | Sans-I/O WebRTC (ICE, DTLS-SRTP, NACK/RTX, BWE) |
| `srt-tokio`, `srt-protocol` | Apache-2.0 | SRT listener/caller transport (TSBPD, ARQ NAK) |
| `mdns-sd` | Apache-2.0 OR MIT | mDNS / Zeroconf LAN discovery (`_koestream._tcp.local`) |
| `if-addrs` | MIT OR BSD-3-Clause | Local network interface enumeration |
| `opus-pure` | MIT | Pure-Rust Opus encoder/decoder (48 kHz, FEC) |
| `yuvutils-rs` | BSD-3-Clause OR Apache-2.0 | SIMD-accelerated NV12 → RGBA conversion |
| `flutter_rust_bridge` | MIT | Type-safe Rust ↔ Dart FFI codegen and async bridge (v2) |
| `keyring` (Linux) | MIT OR Apache-2.0 | OS Secret Service credential storage |
| `windows-sys` (Windows) | MIT OR Apache-2.0 | Win32 DPAPI bindings (`CryptProtectData` / `CryptUnprotectData`) |
| `jni` (Android) | MIT OR Apache-2.0 | Zero-copy `DirectByteBuffer` JNI bridge |
| `libloading` (Linux) | ISC | Dynamic runtime loading of FFmpeg (`libavcodec`/`libswscale`) |
| `libc` (Linux) | MIT OR Apache-2.0 | POSIX / `v4l2loopback` `ioctl` bindings |
| `cc` (Windows build-dep) | MIT OR Apache-2.0 | Compiling `native/` C++17 sources from `build.rs` |
| `serde`, `serde_json` | MIT OR Apache-2.0 | Serialization for control/telemetry/benchmark artifacts |
| `thiserror`, `tracing`, `chrono`, `bytes`, `socket2`, `futures-util`, `async-trait`, `base64`, `hex` | MIT OR Apache-2.0 | Error types, logging, timestamps, buffers, sockets, utilities |
| `criterion`, `tempfile` (dev) | MIT OR Apache-2.0 | Microbenchmark harness and temporary test directories |

---

## 2. Flutter / Dart Packages (`pubspec.yaml`)

| Package | License | Role in KoeStream |
| :--- | :--- | :--- |
| `flutter`, `flutter_localizations`, `flutter_test` | BSD-3-Clause | Cross-platform UI framework and localization |
| `flutter_rust_bridge` | MIT | Dart side of FRB v2 FFI bindings |
| `qr_flutter` | BSD-3-Clause | QR code rendering for Zero-Trust pairing |
| `window_manager` | MIT | Desktop window lifecycle and management |
| `tray_manager` | MIT | Desktop system tray integration |
| `flutter_lints` (dev) | BSD-3-Clause | Static analysis lint rules |

---

## 3. Android & Native OS Dependencies

| Component | License | Usage & Linking Model |
| :--- | :--- | :--- |
| `com.google.zxing:core` (`3.5.3`) | Apache-2.0 | Android Y-plane QR code decoding for pairing |
| Android SDK (`Camera2`, `MediaCodec`, `AudioRecord`, `Keystore`) | Apache-2.0 (platform) | Hardware video/audio capture, encoding, and keystore |
| Android SDK Platform-Tools (`adb`, `AdbWinApi.dll`, `AdbWinUsbApi.dll`) | Apache-2.0 | USB ADB tunnel tool downloaded and bundled **only** into release archives by `scripts/release.py` (never committed to Git) |
| Windows SDK (`DirectShow`, `Media Foundation`, `WASAPI`, `DPAPI`) | Microsoft Windows SDK | Hardware decoding, virtual audio routing, key protection, DirectShow filter |
| `libavcodec` / `libswscale` (FFmpeg, Linux runtime optional) | LGPL-2.1+ (or GPL depending on distro build) | Dynamically loaded at runtime via `libloading` (not statically linked or vendored) |
| `v4l2loopback` (Linux external kernel module) | GPL-2.0 | External OS kernel device (`/dev/videoX`) opened via standard POSIX `ioctl` |
| PipeWire / PulseAudio (`pactl`, Linux runtime) | MIT / LGPL-2.1+ | External system audio server used for virtual microphone routing |

---

## 4. Windows Virtual Camera DirectShow Filter (`native/virtual_cam/filter/`) — MIT Attribution

The directory `native/virtual_cam/filter/` contains KoeStream's clean-room MIT-licensed DirectShow Capture Source Filter (`koestream_vcam_filter.dll`), compiled from source via CMake with zero binary DLLs committed to Git.

Its shared-memory IPC layout and kernel object naming (`UnityCapture_Mutx`, `UnityCapture_Want`, `UnityCapture_Sent`, `UnityCapture_Data`) are derived from and kept wire-compatible with [**UnityCapture**](https://github.com/schellingb/UnityCapture) by Bernhard Schelling, released under the MIT License:

```text
MIT License

Copyright (c) 2018-2023 Bernhard Schelling

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

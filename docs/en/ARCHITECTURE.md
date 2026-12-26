# KoeStream — System Architecture (v1.0.0)

🌐 **Language:** [**🇬🇧 English**](ARCHITECTURE.md) | [**🇪🇸 Español**](../es/ARCHITECTURE.md)

## 1. Architectural Vision

**KoeStream v1.0.0** separates presentation from systems engineering:

- **Rust 5-Crate Core (`rust/crates/*`)**: Owns cryptography, media framing/transcoding, multi-protocol networking, LAN/USB discovery, and E2EE file/clipboard transfer.
- **Native OS Media Pipelines**: Kotlin (`Camera2`/`MediaCodec`/`AudioRecord` + JNI) on Android, C++17 (Media Foundation, WASAPI, source-compiled MIT DirectShow virtual camera filter) on Windows, and dynamic `libavcodec`/`libswscale` (VA-API/CPU) + `v4l2loopback` + PipeWire/PulseAudio on Linux.
- **Modular Flutter UI (`lib/features/*`)**: Communicates exclusively with `koestream-ffi` via `flutter_rust_bridge` v2 for control RPCs, 4 Hz telemetry streams, and throttled preview frames — **raw video NALUs and 48 kHz PCM audio never cross Dart's heap/GC**.

---

## 2. Rust Workspace Layout (`rust/crates/*`)

| Crate | Path | Responsibility |
| :--- | :--- | :--- |
| **`koestream-crypto`** | `rust/crates/koestream-crypto/` | Hybrid PQC (`X25519 + ML-KEM-768`), `TLS 1.3 X25519MLKEM768` (`rustls` + `aws-lc-rs`), `HMAC-SHA256` challenge-response + replay cache, `ChaCha20-Poly1305` AEAD, compact QR pairing + 6-digit SAS, OS keystore persistence (DPAPI / Secret Service / Android Keystore bridge). |
| **`koestream-media`** | `rust/crates/koestream-media/` | RFC 6184 H.264 / RFC 7798 H.265 / AV1-RTP packetizers & stateful `RtpVideoAssembler`, ISO 13818-1 MPEG-TS mux/demux, pure-Rust MIT `opus-pure` + uncompressed 48 kHz PCM, SIMD NV12→RGBA (`yuvutils-rs`), preview ring-buffer, and native platform bridges (`platform/windows.rs`, `platform/linux.rs`, `ingress.rs`). |
| **`koestream-transport`** | `rust/crates/koestream-transport/` | Shared `MediaTransport` trait over **WebRTC** (`str0m` sans-I/O + WHEP), **RTSP 1.0/2.0** (UDP unicast, TCP interleaved `$`, `rtsps://`), and **SRT** (`srt-tokio` + MPEG-TS). Also owns triple-layer discovery (`discovery.rs`), USB ADB tunnel manager (`usb_adb.rs`), TLS 1.3 PQC control server (`control.rs`), and always-on E2EE file/clipboard transfer (`file_transfer.rs`). |
| **`koestream-ffi`** | `rust/crates/koestream-ffi/` | `flutter_rust_bridge` v2 control/telemetry/preview API (`api.rs`, `models.rs`, `runtime.rs`) compiled as `cdylib` + `rlib`, plus Android JNI entrypoints. |
| **`koestream-bench`** | `rust/crates/koestream-bench/` | Reproducible crypto/media microbenchmarks and 24-scenario loopback E2E transport harness with deterministic packet-loss/delay injection. |

---

## 3. Native Data-Plane Flow (Zero Dart GC)

```mermaid
flowchart LR
    subgraph Android ["Android Sender"]
        Cam["Camera2 + MediaCodec\n(H.264 / H.265 / AV1)"]
        Aud["AudioRecord 48 kHz\n(NS / AEC)"]
    end

    subgraph Core ["Rust Core (koestream-*)"]
        Ing["koestream-media\nOpus / PCM + RTP / MPEG-TS"]
        Cry["koestream-crypto\nOptional PQC AEAD / TLS 1.3"]
        Trp["koestream-transport\nWebRTC | RTSP 1.0/2.0 | SRT"]
    end

    subgraph Desktop ["Desktop Receiver"]
        Win["Windows (C++17 via build.rs)\nWMF -> SIMD NV12->RGBA\nDirectShow Filter (HKCU) + WASAPI"]
        Lin["Linux (libloading + ioctl)\nlibavcodec (VA-API/CPU)\nv4l2loopback + PipeWire/PulseAudio"]
        Ui["Flutter UI (lib/features/*)\nControl + 4 Hz Telemetry + Throttled Preview"]
    end

    Cam -->|"JNI DirectByteBuffer"| Ing
    Aud -->|"JNI DirectByteBuffer"| Ing
    Ing --> Cry --> Trp
    Trp --> Win
    Trp --> Lin
    Win -.->|"Preview ring-buffer (when visible)"| Ui
    Lin -.->|"Preview ring-buffer (when visible)"| Ui
```

---

## 4. Dedicated Port Topology

| Port | Protocol / Binding | Purpose | Security Mode |
| :---: | :--- | :--- | :--- |
| **`8765`** | TCP / TLS 1.3 PQC | Android control plane, pairing, `/api/connect`, & file/clipboard transfer | **Always Zero-Trust PQC** (`X25519MLKEM768`) |
| **`8766`** | UDP Broadcast | LAN discovery beacons | Local LAN metadata only |
| **`8767`** | TCP / TLS 1.3 PQC | Desktop receiver control / incoming file & clipboard transfer | **Always Zero-Trust PQC** |
| **`8768`** | HTTP (started only in Open WebRTC mode) | Standard WHEP signaling for external WebRTC browsers/clients | Open (`DTLS-SRTP` media per RFC 8827) |
| **`8554`** | TCP/UDP (RTSP / RTSPS) | RTSP 1.0/2.0 (`rtsp://` Open, `rtsps://` PQC) & USB ADB tunnel | Mode-dependent |
| **`9000`** | UDP (SRT) | SRT listener (`srt://` Open/AES-256, `koestream+srt://` PQC) | Mode-dependent |

---

## 5. Modular Flutter UI Structure (`lib/`)

- `lib/core/bridge/`: Generated `flutter_rust_bridge` v2 bindings (`api.dart`, `frb_generated*.dart`), typed models, and `ChangeNotifier` controllers (`desktop_controller.dart`, `mobile_controller.dart`).
- `lib/core/i18n/`: Hot-swappable JSON localization (`en.json`, `es.json`).
- `lib/core/theme/`: `koestream_theme.dart` implementing the *Midnight Precision Instrument* design tokens.
- `lib/features/devices/`: Desktop shell, discovered device list, USB ADB tunnel card, QR pairing modal, manual connect dialog.
- `lib/features/av_monitor/`: Live throttled preview surface and audio VU/gain controls.
- `lib/features/file_share/`: Shared Desktop/Mobile E2EE file & clipboard transfer UI and progress banner.
- `lib/features/settings/`: System tray, customizable hotkeys, virtual driver checks, theme & language settings.
- `lib/features/mobile_server/`: Android server screen, protocol-specific configuration panel & URI card, PQC security panel, trusted peers sheet, native ZXing QR scanner, and OLED Black Curtain overlay.

# KoeStream — Rust Core Migration & Native Pipeline Design Specification

**Date:** 2026-12-23
**Status:** Approved — Ready for Phase 1
**License:** MIT

---

## 1. Intent & Why

KoeStream is being evolved in-place within this monorepo to become a flagship **GitHub engineering portfolio project**. The current codebase already demonstrates strong native Windows C++ (WMF, WASAPI, shared-memory Virtual Camera) and Android Kotlin (`Camera2`, `MediaCodec`, `AudioRecord`, `ForegroundService`) engineering, but suffers from three issues that undermine a senior-level technical review:

1. **Gap between documented claims and actual runtime behavior:** media frames travel unencrypted over WebSocket TCP (`ws://`) despite `ChaCha20-Poly1305` existing in `CryptoPairingService`; `/api/connect` trusts peer IDs without HMAC challenge-response; WebRTC (`DTLS-SRTP`) and SRT (`UDP/MPEG-TS`) are only framing wrappers rather than real protocol stacks; and Linux lacks a compiled native media pipeline.
2. **Latency & architecture bottlenecks:** video/audio frames pass through Flutter's Dart isolate (`EventChannel`, `Uint8List` copies), audio is sent as raw PCM rather than Opus, Windows NV12→RGBA conversion is scalar CPU-bound, and UI files (`desktop_shell.dart` at 3,717 lines; `mobile_server_screen.dart` at 2,913 lines) mix presentation with networking and state management.
3. **Repository hygiene:** binary third-party DLL (`UnityCaptureFilter64.dll`) committed to Git, legacy Python bridge (`koestream_vcam_bridge.py`), `.github/` workflows instead of GitHub Actions, missing `LICENSE`, and leftover dead code.

**Goal:** Migrate the entire networking, cryptography, media framing, discovery, and file/clipboard transfer layer into a modular **Rust workspace (`rust/crates/*`)**, wire a **100% native data-plane** across **Windows, Linux, and Android**, implement **all 3 protocols for real** (WebRTC, RTSP 1.0/2.0, SRT) with **Open/External** and **Zero-Trust Post-Quantum Encrypted** modes, build **reproducible latency/throughput benchmarks**, refactor Flutter into a clean modular UI, and eliminate **100% of dead/legacy code**.

---

## 2. Goals, Non-Goals & Anti-Goals

### Goals
- **Full platform parity:** Windows 10/11 (x64), Linux (x64), and Android (API 24–35, `arm64-v8a`, `armeabi-v7a`, `x86_64`) all work end-to-end with native video decoding/encoding, virtual camera, and virtual audio.
- **Real 3-protocol transport engine in Rust (Pull-server architecture on Android):**
  - **WebRTC** via `str0m` (sans-I/O, real ICE/DTLS-SRTP; **WHEP** pull server in Open mode, PQC-gated + SFrame-style AEAD option in KoeStream mode).
  - **RTSP 1.0 + 2.0** (RFC 2326 + RFC 7826) supporting UDP unicast and TCP interleaved (`$`) in Open mode (compatible with VLC, FFmpeg, OBS) and `rtsps://` over TLS 1.3 PQC (`X25519MLKEM768`) in Encrypted mode. Also serves as the automatic zero-jitter transport over USB ADB TCP tunnels.
  - **SRT** via `srt-tokio` (Android as **Listener**) with real **MPEG-TS** muxing/demuxing for direct OBS Studio / VLC ingest (`srt://`) in Open mode and AES-256 passphrase mode, plus KoeStream Zero-Trust PQC mode.
- **Hybrid Post-Quantum Cryptography (PQC):** `X25519 + ML-KEM-768` (NIST FIPS 203) hybrid key agreement + `HKDF-SHA256` + `HMAC-SHA256` challenge-response (with replay-nonce tracking) + `ChaCha20-Poly1305` AEAD, plus `rustls` (`X25519MLKEM768`) TLS 1.3. Persistent identity & trusted peers stored via OS-native secure storage.
- **Minimum glass-to-glass latency:** 100% native media data-plane (video/audio frames never traverse Dart), real **Opus** audio encoding/decoding (configurable `10 ms` / `20 ms` frames, `64–256 kbps`, in-band FEC) plus **uncompressed 48 kHz PCM** option for USB/LAN ultra-low latency (100% MIT-clean, no patent/non-MIT AAC encoder), SIMD NV12→RGBA conversion, and throttled UI preview only when the preview tab is visible.
- **Protocol-aware UX & feature parity:** preserve every existing Desktop and Mobile feature (Devices, A/V Test Monitor, File/Clipboard E2EE + Android Share Intent, Settings, System Tray, customizable hotkeys, USB ADB tunnel, OLED Black Curtain, QR/PIN pairing, presets, i18n EN/ES, Dark/Light + Accent) while dynamically showing exact active URIs and meaningful protocol-specific options.
- **Reproducible benchmarks:** `criterion` microbenchmarks + `koestream-bench` CLI E2E harness measuring real p50/p95/p99 latency, jitter, and throughput across all 3 protocols (Open vs. PQC, 0%/2%/5% simulated packet loss) and generating real tables for `docs/`.
- **Zero dead code & 100% source-auditable GitHub repo:** delete `lib/protocol/`, `scripts/koestream_vcam_bridge.py`, `.github/`, and `tools/vcam/UnityCaptureFilter64.dll`; compile the Windows DirectShow virtual camera filter from C++ source via CMake; ship MIT `LICENSE`, `THIRD_PARTY_LICENSES.md`, and GitHub Actions CI.

### Non-Goals
- **iOS or macOS support** in this scope (architecture stays portable, but only Windows, Linux, and Android are built, tested, and documented).
- **Cloud relay / TURN / internet NAT traversal servers:** KoeStream targets LAN WiFi and USB tunnels (`host` ICE candidates only, zero external cloud dependencies).
- **Outbound push streaming from Android (WHIP client / SRT Caller):** Android operates strictly as a Pull Server (WHEP server, RTSP server, SRT Listener) so Desktop, OBS, and VLC connect to the phone's URI with zero extra target-dialing complexity.
- **AAC-LC encoding:** Excluded to preserve 100% MIT license cleanliness and a single ultra-low-latency audio path (`Opus` with in-band FEC + `PCM 48 kHz` uncompressed); OBS Studio, FFmpeg, and VLC 3+ natively support Opus in MPEG-TS.
- **Multi-phone simultaneous compositing:** single active streaming phone session at a time (matching current behavior; discovery still lists all LAN/USB devices).
- **Rewriting `NativeMediaEngine.kt` (Android Camera2/MediaCodec) or Windows COM/WMF/WASAPI C++ drivers into Rust:** keep Kotlin for Android SDK APIs and C++ for Win32/WMF/WASAPI/DirectShow, linked directly to Rust via JNI/C-ABI.

### Anti-Goals (Failure Conditions Even If Code Compiles)
- Any claim in `README.md` or `docs/` not backed by real, executed runtime code and verifiable tests.
- Unencrypted media or unauthenticated `/api/connect` when Zero-Trust Encrypted mode is active.
- Video/audio frames crossing Dart's heap/GC in the streaming hot path.
- Any committed third-party binary `.dll` in Git or any leftover unused Dart protocol/Python files.
- UI screen files exceeding ~500 lines (no return to monolithic God files).

---

## 3. Global Constraints & Toolchain Floors

- **Rust:** Stable toolchain MSRV `>= 1.85` (2024 edition or 2021 edition — builder's choice; `cargo clippy --workspace --all-targets -- -D warnings` must pass with zero warnings).
- **Flutter / Dart:** Dart `>= 3.3.0 <4.0.0`, Flutter `>= 3.24.0`, `flutter analyze` zero issues.
- **Android:** `minSdk = 24`, `compileSdk = 35`, Java/Kotlin JVM 17, Rust cross-compilation via `cargo-ndk` (`arm64-v8a`, `armeabi-v7a`, `x86_64`).
- **Windows:** x64 MSVC toolchain, CMake `>= 3.14`, Windows 10/11 portable without admin privileges (`HKEY_CURRENT_USER` DirectShow COM registration).
- **Linux:** x64 GCC/Clang, GTK3, `libavcodec`/`libswscale` (FFmpeg dev libs with VA-API/VDPAU hardware decode + CPU fallback), `v4l2loopback` kernel device injection, PipeWire/PulseAudio (`libpulse` or `pactl` virtual sink/source).
- **License:** MIT (`LICENSE` at repo root) + `THIRD_PARTY_LICENSES.md` for all vendored/source-derived components (DirectShow filter based on MIT UnityCapture).

---

## 4. Approaches Considered

| Approach | Summary | Trade-offs | Decision |
| :--- | :--- | :--- | :--- |
| **A. Modular Cargo Workspace + FRB v2 + Direct JNI/C-ABI Hot Path** | 5-crate Cargo workspace (`crypto`, `media`, `transport`, `ffi`, `bench`). `flutter_rust_bridge` v2 handles safe async control/telemetry/preview; hot-path video/audio bypasses Dart entirely via JNI (Android) and direct C-ABI (Windows C++ / Linux native). | Slightly more Cargo/CMake/Gradle wiring upfront, but cleanest crate boundaries, isolated unit testing, zero manual `unsafe` marshalling for UI state, and true minimum latency. | **Selected** |
| **B. Monolithic Single Crate + Manual C-ABI (`cbindgen` + `ffigen`)** | Single Rust crate exposing manual `extern "C"` functions to Dart. | Avoids FRB codegen, but forces manual `unsafe` pointer/string/stream marshalling for complex UI models, device lists, file transfers, and settings. | Rejected |
| **C. Multi-Crate Workspace + Separate Desktop Daemon (`koestreamd`)** | Rust runs as a separate OS process communicating with Flutter over IPC on Desktop, while still embedded via JNI on Android. | Isolates decoder crashes on Desktop, but adds IPC latency for preview, complicates System Tray lifecycle/orphan processes on Windows, and breaks Desktop/Android architectural symmetry. | Rejected |

---

## 5. System Architecture

### 5.1 Repository Layout (Target State)

```text
koestream/
├── LICENSE
├── THIRD_PARTY_LICENSES.md
├── README.md / README.es.md
├── .github/workflows/ci.yml
├── rust/
│   ├── Cargo.toml
│   └── crates/
│       ├── koestream-crypto/     # Hybrid PQC (X25519+ML-KEM-768), AEAD, TLS 1.3 PQC, Keystore
│       ├── koestream-media/      # RTP packetizers, MPEG-TS mux/demux, Opus/AAC, NV12 SIMD, OS sinks
│       ├── koestream-transport/  # WebRTC (str0m), RTSP 1.0/2.0, SRT (srt-tokio), Discovery, File Transfer
│       ├── koestream-ffi/        # flutter_rust_bridge v2 API + Android JNI entrypoints
│       └── koestream-bench/      # criterion microbenches + E2E latency/loss CLI benchmark harness
├── native/
│   ├── audio/koestream_audio.cpp           # Windows WASAPI output (upgraded to std::mutex)
│   ├── video/koestream_video_decoder.cpp   # Windows Media Foundation decoder (upgraded to std::mutex + SIMD)
│   └── virtual_cam/
│       ├── koestream_vcam.cpp              # Shared-memory writer (KoeStream DirectShow + OBS fallback)
│       └── filter/                         # C++ source for koestream_vcam_filter.dll (built via CMake)
├── android/app/src/main/kotlin/com/koestream/
│   ├── MainActivity.kt                     # MethodChannel for UI intents + Keystore bridge
│   ├── media/NativeMediaEngine.kt          # Camera2 + MediaCodec + AudioRecord -> direct JNI to Rust
│   └── server/StreamingForegroundService.kt
├── lib/
│   ├── main.dart
│   ├── core/
│   │   ├── i18n/                           # en.json, es.json, app_localizations.dart
│   │   ├── theme/                          # koestream_theme.dart
│   │   └── bridge/                         # Generated FRB v2 bindings
│   └── features/
│       ├── devices/                        # Desktop Devices tab, USB ADB card, Manual connect, QR modal
│       ├── av_monitor/                     # Desktop A/V Test Monitor (preview, rotate/mirror/freeze, VU/gain)
│       ├── file_share/                     # Shared Desktop/Mobile E2EE File & Clipboard UI
│       ├── settings/                       # Desktop Settings (tray, hotkeys, VCam/Audio, theme, diagnostics)
│       └── mobile_server/                  # Mobile Server UI, Protocol Options panel, URI card, OLED Curtain, QR Scanner
├── test/                                   # Modular Flutter widget & integration tests
├── docs/                                   # Honest EN/ES docs, ADRs (incl. ADR-005), real benchmark outputs
└── scripts/                                # Clean cross-platform build & GitHub release scripts
```

**Files explicitly removed during migration (Zero Dead Code):**
- Entire `lib/protocol/` directory (replaced by `rust/crates/*`).
- `scripts/koestream_vcam_bridge.py` (legacy Python fallback).
- `tools/vcam/UnityCaptureFilter64.dll` (replaced by CMake-compiled `koestream_vcam_filter.dll`).
- `.github/` directory (replaced by `.github/workflows/ci.yml`).
- Any legacy/untracked leftovers (`legacy/`, `docs/RFC/`, duplicate `MainActivity.kt`).

---

### 5.2 Native Data-Plane Flow (Zero-Copy / Zero-Dart-GC Hot Path)

```text
[ANDROID SENDER]
Camera2 -> MediaCodec (Hardware H.264/H.265/AV1 Annex-B NALUs) ──┐
AudioRecord (48kHz PCM + Hardware NS/AEC) ───────────────────────┼─> JNI DirectByteBuffer (zero-copy)
                                                                 v
                                                   rust/koestream-media (Opus encode / PCM passthrough + RTP / MPEG-TS)
                                                                 │
                                                   rust/koestream-crypto (Optional PQC ChaCha20-Poly1305 / TLS 1.3)
                                                                 │
                                                   rust/koestream-transport (WebRTC | RTSP 1.0/2.0 | SRT)
                                                                 │
                                                  ═══ WiFi LAN / USB ADB Tunnel ═══
                                                                 │
[DESKTOP RECEIVER]                                               v
                                                   rust/koestream-transport (De-frame + ARQ/NACK/Jitter Buffer)
                                                                 │
                                                   rust/koestream-crypto (Decrypt + Auth verify)
                                                                 │
                           ┌─────────────────────────────────────┴─────────────────────────────────────┐
                           v (Video NALU)                                                              v (Audio Opus/PCM)
             [Windows] C-ABI -> WMF Decoder -> SIMD NV12->RGBA                          [Windows] C-ABI -> WASAPI Output
                       ├─> DirectShow SharedMem (60fps always)                                    (VB-CABLE / Virtual Mic / Monitor)
                       └─> Preview RingBuffer (throttled when UI visible)
             [Linux]   libavcodec (VA-API/CPU) -> SIMD NV12->RGBA                       [Linux]   PipeWire / PulseAudio Virtual Mic
                       ├─> v4l2loopback (/dev/videoX, 60fps always)
                       └─> Preview RingBuffer (throttled when UI visible)
```

- **Flutter UI Isolation:** Dart never touches raw H.264/H.265/AV1 NALUs or 48 kHz PCM audio buffers. Flutter only receives:
  1. Control/config RPCs (`start_server`, `connect_device`, `update_settings`, `send_files`, etc.).
  2. Telemetry stream (`StreamSink<StreamTelemetry>` at 4 Hz: real FPS, bitrate, RTT, packet loss %, jitter ms, audio VU RMS, active URI, encryption cipher suite).
  3. Preview frames (`StreamSink<PreviewFrame>`), **only emitted while the A/V Test Monitor tab is active**, downscaled/capped to preview resolution & rate (e.g., max 30 FPS) to avoid saturating Flutter UI while Virtual Camera runs unconstrained at up to 60 FPS.

---

### 5.3 Cryptography & Zero-Trust PQC (`koestream-crypto`)

#### Security Modes
Every streaming session runs in one of two explicit, mutually exclusive modes controlled by the user:
1. **Open / External-Compatible Mode (`SecurityMode::Open`):**
   - Allows third-party clients (OBS Studio, VLC, FFmpeg, WebRTC browsers/WHIP clients) to connect via standard protocol URIs.
   - No KoeStream mutual pairing gate required (optional protocol-native auth: RTSP Basic/Digest, SRT AES-256 passphrase).
   - **WebRTC special note (shown explicitly in UI):** per RFC 8827, WebRTC mandates `DTLS-SRTP`; Open mode opens signaling to external WebRTC clients with standard `DTLS-SRTP` and displays a clear badge explaining that WebRTC transport encryption remains active per RFC.
2. **Zero-Trust PQC Encrypted Mode (`SecurityMode::ZeroTrustPqc`):**
   - **External third-party clients are rejected (`403 Forbidden`)** — strictly KoeStream Android ↔ KoeStream Desktop.
   - **Hybrid Key Agreement:** `X25519` (`x25519-dalek`) + `ML-KEM-768` (RustCrypto `ml-kem`, NIST FIPS 203). Shared secret combined via `HKDF-SHA256`:
     `master_key = HKDF-SHA256(ikm = x25519_ss || mlkem768_ss, salt = "koestream-pqc-v1-salt", info = transcript_hash)`.
   - **Mutual Pairing:**
     - **QR Code Pairing:** Desktop displays `koestream://pair?data=<base64url>` containing `peer_id`, LAN IPs, signaling port, `x25519_pub` (32B), `mlkem768_pub_hash` (32B SHA-256 commitment — full 1,184B ML-KEM public key is exchanged and verified against this commitment during TLS/control handshake so the QR code stays compact and fast to scan!), and a 6-digit OTP / 128-bit pairing token.
     - **In-Band SAS Verification:** 6-digit Short Authentication String (`SHA-256(sort(id_A, id_B)) mod 10^6`) displayed on both devices for manual approval.
   - **Connection Access Control (Fixed from legacy bug):** every `/api/connect` and control connection performs a real **HMAC-SHA256 Challenge-Response** with a fresh 32-byte random nonce and bounded replay cache (1,024 nonces) before issuing a session token or starting media. Unknown or failed peers receive `403 Forbidden`.
   - **Port Topology & File-Transfer Isolation (Always-On Zero-Trust):**
     - **Control, Pairing & File/Clipboard Transfer (`:8765` on Android, `:8767` on Desktop):** ALWAYS runs over **TLS 1.3 PQC (`X25519MLKEM768`)** with mandatory mutual peer authentication — switching video/audio streaming to `SecurityMode::Open` NEVER downgrades or disables E2EE File/Clipboard transfer.
     - **Open-Mode WebRTC WHEP Signaling (`:8768` plain HTTP, started only when WebRTC + `SecurityMode::Open` is active):** separated from `:8765` TLS so external browsers/WHIP-WHEP clients never hit self-signed LAN certificate errors or port collisions.
   - **Control-to-Media Key Binding in `ZeroTrustPqc` Mode:**
     - Desktop ALWAYS connects to Android's TLS 1.3 PQC control port (`:8765`) first, runs `X25519 + ML-KEM-768` + `HMAC-SHA256` challenge-response, and derives an ephemeral session key + token before opening the selected media transport:
       - **`koestream+webrtc://`:** signaling runs over the `:8765` TLS 1.3 PQC control channel; `str0m` runs `DTLS-SRTP` with an optional SFrame-style `ChaCha20-Poly1305` payload layer keyed from the PQC session key.
       - **`rtsps://` (TCP Interleaved `$`):** RTSP control and interleaved RTP frames travel directly inside TLS 1.3 (`X25519MLKEM768`) on `:8554` (zero custom framing overhead).
       - **`rtsps://` (UDP Unicast):** RTSP control runs over TLS 1.3 on `:8554`; UDP RTP payloads are encrypted with `ChaCha20-Poly1305` AEAD using the session key derived during the `:8765`/`rtsps://` handshake (12-byte nonce `[frame_type(1B), flags(1B), key_epoch(2B), monotonic_seq(8B)]`, re-keying every $2^{24}$ packets or 1 hour).
       - **`koestream+srt://`:** SRT UDP (`:9000`) authenticates the caller via PQC-derived ephemeral `streamid` + passphrase (unknown callers rejected immediately) and encrypts the SRT payload with `ChaCha20-Poly1305` AEAD.
   - **USB Cable (`adb forward`) Transport & Auth Policy:**
     - Because `adb forward` tunnels TCP only, USB sessions automatically select **RTSP TCP Interleaved (`$`)** (displaying a clear USB badge in UI; zero custom UDP-over-TCP overhead, minimum cable jitter).
     - Physical USB loopback (`127.0.0.1`) allows **1-click plug-and-play connection without prior QR pairing** by default, with an optional toggle (*"Require Zero-Trust PQC over USB"*) that enforces full TLS 1.3 PQC + pairing over the ADB tunnel as well.
   - **Secure Key Persistence:**
     - **Android:** Identity seed & trusted peer store wrapped via **Android Keystore** (`AES/GCM/NoPadding` MasterKey in `MainActivity.kt` / Kotlin security helper bridged to Rust).
     - **Windows:** Protected via **Windows DPAPI** (`CryptProtectData` / `CryptUnprotectData`).
     - **Linux:** Protected via **Secret Service / `keyring`** crate, with an explicit encrypted local keystore file fallback on headless/minimal desktops.

---

### 5.4 Multi-Protocol Engine (`koestream-transport`) & Protocol-Specific UI Options

All three protocols implement a shared Rust trait `MediaTransport` (`start_server`, `connect_client`, `send_video_nalu`, `send_audio_frame`, `active_uri`, `stats`, `shutdown`). Each protocol exposes its **true wire URI** and **only options that genuinely affect that protocol** in the UI:

| Protocol | Rust Stack | Open Mode URI & External Compatibility | Zero-Trust PQC Mode URI | Protocol-Specific Options (Latency vs. Quality) |
| :--- | :--- | :--- | :--- | :--- |
| **WebRTC** *(Pull / WHEP)* | `str0m` (sans-I/O) | `http://<IP>:8768/whep` — standard ICE + `DTLS-SRTP` (browsers, WHEP clients) | `koestream+webrtc://<IP>:8765` — PQC-authenticated signaling + optional SFrame-style `ChaCha20-Poly1305` media layer | • Congestion control: `Adaptive (GCC)` / `Fixed LAN Bitrate`<br>• Loss recovery: `NACK + PLI` toggle<br>• Jitter buffer target: `Ultra-Low (15ms)` / `Balanced (40ms)` / `Smooth (100ms)`<br>• ICE scope: `LAN Host-Only` (default, 0 STUN latency) |
| **RTSP 1.0 / 2.0** *(Pull Server & USB)* | Custom Rust RFC 2326 + RFC 7826 state machine + SDP (`RFC 8866`) | `rtsp://<IP>:8554/live` *(or `/audio`)* — verified with **VLC, FFmpeg, OBS Media Source** | `rtsps://<IP>:8554/live` — TLS 1.3 (`X25519MLKEM768`) + HMAC token | • RTP transport: `UDP Unicast` (min latency) / `TCP Interleaved ($)` (USB tunnel & firewall-safe)<br>• Version negotiation: `Auto (1.0 & 2.0)` / `RTSP 2.0 Only`<br>• Open-mode auth: `None` / `Basic/Digest` |
| **SRT** *(Listener Server)* | `srt-tokio` + Rust **MPEG-TS** muxer/demuxer | `srt://<IP>:9000?mode=caller&latency=<MS>` *(unencrypted)* or `&pbkeylen=32&passphrase=<PASS>` *(OBS AES-256)* — verified with **OBS Studio & VLC 3+** | `koestream+srt://<IP>:9000` — SRT UDP with PQC-derived `streamid`/passphrase + `ChaCha20-Poly1305` payload, external clients rejected | • Latency buffer (`tsbpd`): `20ms` / `40ms` / `80ms` / `120ms`<br>• ARQ Overhead: `10%` / `20%` / `25%`<br>• `TLPKTDROP`: Drop late packets (on = low latency, off = broadcast quality)<br>• SRT External Encryption (Open mode): `None` / `AES-256 Passphrase` |

**Common Global Media Options (apply across all 3 protocols):**
- Resolution (`540p`, `720p`, `1080p`, `4K`), FPS (`15`, `24`, `30`, `60`), Video Codec (`H.264`, `H.265`, `AV1`), Bitrate (`2–16 Mbps`, VBR/CBR), Keyframe Interval / GOP (`0.5s`, `1s`, `2s` — shorter GOP = faster recovery & lower startup latency), Camera Lens (`Back Main`, `Ultrawide`, `Front`), Torch, Mirror, Audio-Only toggle, Microphone toggle, Hardware Noise Suppression.
- **Audio Codec Options (100% MIT-clean):**
  - **`Opus` (Recommended default):** 48 kHz, selectable frame size (`10 ms` ultra-low latency / `20 ms` efficiency), selectable bitrate (`64 / 128 / 192 / 256 kbps`), in-band FEC toggle (packet-loss resilience on WiFi). Supported natively in WebRTC, RTSP (RFC 7587), and SRT/MPEG-TS (OBS Studio, FFmpeg, VLC 3+).
  - **`PCM 48 kHz` (Uncompressed):** `< 2 ms` audio processing overhead, ideal for USB cable or high-bandwidth LAN when absolute minimum audio latency is desired.

---

### 5.5 Native Media & Virtual Devices (`koestream-media` + `native/`)

1. **Android (`NativeMediaEngine.kt` → JNI):**
   - Retains `Camera2` + `MediaCodec` (low-latency Surface mode, `KEY_LATENCY = 1` / `KEY_LOW_LATENCY = 1` on API 30+, configurable GOP) + `AudioRecord` (48 kHz mono/stereo, `NoiseSuppressor`, `AcousticEchoCanceler`) + ZXing Y-plane QR scanner.
   - Replaces `EventChannel` (`Map` + `ByteArray` copy to Dart main thread) with **direct JNI calls** (`nativePushVideoNalu(ByteBuffer, len, ptsUs, isKey, codecId)` and `nativePushAudioPcm(ByteBuffer, len, ptsUs)`) invoked straight from the `MediaCodec` drain thread and `AudioRecord` thread.
2. **Windows (`native/` C++ linked to Rust via C-ABI):**
   - `koestream_video_decoder.cpp`: upgrade `CRITICAL_SECTION` to `std::mutex`; replace scalar `nv12_to_rgba32` with SIMD-accelerated conversion (SSE2/AVX2 intrinsics or Rust `yuvutils-rs`); expose direct C callback/function invoked from `koestream-media`.
   - `koestream_audio.cpp`: upgrade `CRITICAL_SECTION` to `std::mutex`; fix buffer cleanup on `closeOutput()`; remove `msvcrt.dll` manual `malloc`/`free` hacks from Dart completely.
   - `native/virtual_cam/filter/`: **source-compiled DirectShow Virtual Camera filter** (`koestream_vcam_filter.dll`, derived from MIT UnityCapture with proper attribution in `THIRD_PARTY_LICENSES.md`) built by `windows/runner/CMakeLists.txt` alongside `koestream.exe`, registered under `HKEY_CURRENT_USER` (no admin required). Retains 30/60 FPS keep-alive standby frame on disconnect/micro-drop and OBS Virtual Camera shared-memory fallback.
3. **Linux (`koestream-media` Linux backend):**
   - Video decode via `libavcodec` (`ffmpeg-next` / C-FFI wrapper) supporting H.264, H.265, and AV1 with **VA-API/VDPAU hardware acceleration** and automatic software fallback.
   - SIMD NV12→YUYV/RGBA conversion feeding **`v4l2loopback` (`/dev/videoX`)** via `ioctl` (`VIDIOC_S_FMT` + `write()`) with keep-alive standby frame.
   - Audio routed via **PipeWire / PulseAudio** (`libpulse-simple` or dynamic `module-null-sink` + `module-remap-source` named `KoeStream_Virtual_Mic`, zero speaker echo unless Monitor is toggled on).

---

### 5.6 Discovery, USB ADB Tunnel & E2EE File/Clipboard Transfer (`koestream-transport`)

- **Triple-layer Discovery in Rust:**
  1. mDNS (`_koestream._tcp.local` via `mdns-sd` crate).
  2. UDP Broadcast Beacons (port `8766`).
  3. Bounded async Tokio subnet port scanner (port `8765`, configurable) for AP-isolated WiFi networks.
  4. **USB ADB Tunnel manager** (`adb devices` + `adb forward tcp:<port> tcp:<port>`) managed cleanly from Rust with explicit error states.
- **File & Clipboard Transfer E2EE in Rust:**
  - Runs over **TLS 1.3 PQC (`X25519MLKEM768`)** + `HMAC-SHA256` peer authentication + chunked streaming (`64 KB` chunks, streaming SHA-256 verification, zero full-file RAM buffering, cancellation, auto-rename collision handling, optional receiver confirmation prompt).
  - Supports Drag & Drop on Desktop, file/folder picker, E2EE clipboard sync, and Android Share Intent (`MainActivity.kt`).

---

### 5.7 Benchmarking Architecture (`koestream-bench`)

1. **Microbenchmarks (`cargo bench` with `criterion`):**
   - `X25519` vs. `X25519 + ML-KEM-768` hybrid handshake latency (µs).
   - `ChaCha20-Poly1305` AEAD encryption/decryption throughput & per-frame overhead on 720p (15 KB) and 1080p (50 KB) NALUs.
   - RTP packetization/depacketization (H.264 FU-A, H.265 FU, AV1 OBU) & MPEG-TS muxing.
   - NV12→RGBA conversion (scalar baseline vs. SIMD).
2. **End-to-End Transport Harness (`koestream-bench` CLI):**
   - Runs real sender + receiver instances of `koestream-transport` over loopback or LAN (with optional `netem`-style deterministic packet loss injection: `0%`, `2%`, `5%`, and jitter injection) using synthetic H.264 Annex-B frames stamped with monotonic nanosecond clocks.
   - Compares **WebRTC vs. RTSP (UDP & TCP) vs. SRT** in **Open** vs. **Zero-Trust PQC** modes.
   - Outputs machine-readable JSON + formatted Markdown tables (`p50`, `p95`, `p99` latency ms, jitter ms, effective throughput Mbps, recovery rate) directly reproducible via `cargo run --release -p koestream-bench -- --all` and linked in `docs/en/PROTOCOLS_AND_BENCHMARKS.md` & `docs/es/PROTOCOLS_AND_BENCHMARKS.md`.

---

### 5.8 Flutter UI Modularization

Decompose the two monolithic files into focused, testable feature modules (target: `< 400` lines per file, zero `deprecated_member_use` ignores):
- `lib/features/devices/`: `devices_screen.dart`, `usb_tunnel_card.dart`, `discovered_device_tile.dart`, `qr_pairing_modal.dart`, `manual_connect_dialog.dart`.
- `lib/features/av_monitor/`: `av_monitor_screen.dart`, `live_preview_surface.dart`, `audio_vu_controls.dart`.
- `lib/features/file_share/`: `file_share_screen.dart`, `transfer_progress_banner.dart`, `incoming_transfer_dialog.dart`.
- `lib/features/settings/`: `settings_screen.dart`, `shortcuts_editor.dart`, `virtual_drivers_section.dart`.
- `lib/features/mobile_server/`: `mobile_server_screen.dart`, `protocol_config_panel.dart` (dynamic options + live URI copy card), `security_pqc_panel.dart`, `oled_curtain_overlay.dart`, `native_qr_scanner_page.dart`, `trusted_peers_sheet.dart`.
- State management via typed `ChangeNotifier` controllers backed by `koestream-ffi` streams (keeping zero heavy third-party state libraries unless needed).

---

## 6. Sub-System Delivery Order (For Implementation Planning)

Because this spans 6 distinct subsystems, implementation will be decomposed into **independently testable, sequentially deliverable plans**, each ending with passing tests and zero dead code:

1. **Phase 1 — Rust Workspace & `koestream-crypto` (Hybrid PQC + Secure Persistence + Crypto Microbenches)**
2. **Phase 2 — `koestream-media` & Native Platform Pipelines (RTP, MPEG-TS, Opus/PCM, SIMD NV12→RGBA, Windows DirectShow C++ Source Filter + C++ hardening, Linux `libavcodec`/`v4l2loopback`/PipeWire, Android JNI bridge)**
3. **Phase 3 — `koestream-transport` (WebRTC `str0m`, RTSP 1.0/2.0 + `rtsps://`, SRT `srt-tokio`, Discovery + USB ADB, E2EE File/Clipboard Transfer)**
4. **Phase 4 — `koestream-ffi` (`flutter_rust_bridge` v2) & Flutter UI Modularization (Cutover from Dart `lib/protocol/`, Protocol-Specific Options & URI UI, Complete Dead-Code Deletion)**
5. **Phase 5 — `koestream-bench` (E2E Latency/Loss Benchmark Suite + Real Metrics Generation)**
6. **Phase 6 — GitHub Portfolio Polish (`LICENSE`, `THIRD_PARTY_LICENSES.md`, `.github/workflows/ci.yml`, Honest EN/ES Docs & ADR-005, Release Automation, Final Verification)**

---

## 7. Explicit Design Calls & Builder Discretion

### Calls Made in This Design (Please Verify)
- **QR Code compactness with ML-KEM-768:** Because an `ML-KEM-768` public key is 1,184 bytes (too dense for fast phone camera QR scanning), the QR embeds the 32-byte `X25519` public key + a **32-byte SHA-256 commitment** of the `ML-KEM-768` encapsulation key; the full 1,184-byte key is transmitted on the first handshake packet and verified against the commitment before encapsulation.
- **Dedicated Port Topology & Always-On E2EE File Transfer:** Android `:8765` (and Desktop `:8767`) remain strictly **TLS 1.3 PQC** for Control, Pairing, and File/Clipboard Transfer even when media streaming is in Open Mode. Open-mode WebRTC WHEP plain-HTTP signaling uses `:8768` so external browsers never hit self-signed certificate errors; RTSP uses `:8554`; SRT uses `:9000` (all user-configurable).
- **Control-to-Media PQC Key Binding:** In `ZeroTrustPqc` mode, Desktop always completes the `:8765` TLS 1.3 PQC + `HMAC-SHA256` handshake first to derive ephemeral `ChaCha20-Poly1305` media keys. `rtsps://` over TCP Interleaved encrypts natively inside TLS 1.3; `rtsps://` over UDP Unicast encrypts RTP payloads with `ChaCha20-Poly1305`; `koestream+srt://` gates callers via PQC-derived `streamid`/passphrase and encrypts SRT payloads with `ChaCha20-Poly1305`.
- **Android Keystore + Windows DPAPI + Linux Secret Service:** Chosen over custom password-prompt key files so pairing stays seamless 1-click while protecting keys at rest.
- **State management in Flutter:** Standard `ChangeNotifier` / `ListenableBuilder` controllers per feature (matching existing `AppPreferencesController`) instead of adding Riverpod/Bloc, keeping dependencies minimal.

### Left to the Builder
- Exact Cargo crate versions (pinned in `Cargo.lock` to latest stable compatible releases on crates.io).
- Internal Rust module file splitting inside each crate.
- Exact DirectShow C++ class names/COM GUID generation for `koestream_vcam_filter.dll` (preserving `KoeStream Virtual Camera` friendly name and shared-memory contract).
- Exact FFmpeg `libavcodec` crate binding choice on Linux (`ffmpeg-next` vs. thin `bindgen`/`libloading` FFI wrapper so CI/packaging stays smooth).
- Visual polish details of protocol option cards while adhering to `DESIGN.md` ("Midnight Precision Instrument" Linear Design System).

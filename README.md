# KoeStream

🌐 **Language / Idioma:** [**🇬🇧 English**](README.md) | [**🇪🇸 Español**](README.es.md)

![Version](https://img.shields.io/badge/version-2.2.0-00D2FF?style=flat-square)
![Platforms](https://img.shields.io/badge/platforms-Windows%20%7C%20Linux%20%7C%20Android-10B981?style=flat-square)
![Stack](https://img.shields.io/badge/stack-Flutter%20%2B%20Kotlin%20%2B%20C%2B%2B%20FFI-12141C?style=flat-square)
![Security](https://img.shields.io/badge/security-Zero--Trust%20X25519%20%2B%20ChaCha20--Poly1305-10B981?style=flat-square)

**KoeStream** is a cross-platform, ultra-low-latency camera and microphone streaming suite for **Windows, Linux, and Android**. It transforms any Android smartphone into a studio-grade wireless or USB virtual webcam and microphone with **zero ADB dependencies over WiFi**, **mutual cryptographic pairing (Zero-Trust)**, and **multi-protocol transport**.

---

## ✨ Key Engineering Highlights

- **Autonomous Android Streaming Server (Zero WiFi ADB)**: Tap *"Start Server"* on the Android app to broadcast camera and audio using hardware `Camera2` / `MediaCodec` and `AudioRecord` inside a high-priority `ForegroundService` (`PARTIAL_WAKE_LOCK` + `WIFI_MODE_FULL_LOW_LATENCY`).
- **Multi-Protocol Transport Selector**:
  - **WebRTC (`DTLS-SRTP`)**: Adaptive bitrate, packet-loss recovery (`NACK/PLI`), and low latency for unstable WiFi.
  - **RTSP 2.0 (`RFC 7826` + `RFC 3550`)**: Interleaved TCP/RTP streaming for LAN setups, USB tunnels, and compatible RTSP clients.
  - **SRT (`Secure Reliable Transport`)**: Constant-quality broadcast transport with ARQ recovery and direct ingest into **OBS Studio** (`srt://IP:8765`).
- **Zero-Trust Security & End-to-End Encryption (E2EE)**:
  - **Mutual Pairing (`X25519 ECDH` + `HKDF-SHA256`)**: Pair once via **PC QR Code** or **6-digit SAS verification** (`849-201`). Trusted computers are stored in Android Keystore; unknown devices on shared WiFi networks are rejected with `403 Forbidden` via **HMAC-SHA256 Challenge-Response**.
  - **Real-Time Packet Encryption**: Encrypts raw media frames with **`ChaCha20-Poly1305` AEAD** (`<0.3 ms` overhead), `DTLS-SRTP` (WebRTC), or `AES-256` (SRT).
- **Triple-Layer Network Discovery**:
  1. **mDNS / Zeroconf (`_koestream._tcp.local`)**
  2. **UDP Broadcast Beacons (Port `8766`)**
  3. **Asynchronous Subnet Port Scanner (Port `8765`)** — finds active devices in `<1.5s` even when router AP isolation blocks multicast.
- **Direct FFI Virtual Camera & Echo-Free Virtual Audio**:
  - **Video**: C++ FFI shared-memory injection prioritizing existing **OBS Virtual Camera** installations on Windows, **UnityCapture (`KoeStream Camera`)** fallback, and **`v4l2loopback` (`/dev/videoX`)** on Linux. Includes a **30 FPS Keep-Alive Frame** generator so Zoom/Discord/OBS never drop the webcam during micro-cuts.
  - **Audio**: Direct **WASAPI** endpoint routing to `CABLE Input (VB-CABLE)` or `Steam Streaming Microphone` on Windows (zero speaker echo, zero registry hacks), and dynamic **PipeWire/PulseAudio** virtual microphone creation (`KoeStream Virtual Mic`) on Linux.
- **Direct USB Cable Mode**: Connects the **KoeStream Server over USB (`adb forward tcp:8765`)** for ultra-low latency streaming with 0ms WiFi jitter.
- **OLED Black Curtain (`#000000` + `0.01` Brightness)**: Keeps `Camera2` alive on strict Android 12–15 OEMs (Xiaomi HyperOS, Samsung OneUI, Pixel) while consuming `0 mW` of AMOLED display power.

---

## 📐 System Architecture Overview

```mermaid
flowchart LR
    subgraph Android ["📱 KoeStream Android Server"]
        Cam["Camera2 + AudioRecord\n(Hardware MediaCodec)"]
        Oled["OLED Black Curtain\n+ WakeLock / WifiLock"]
        CipherA["Zero-Trust Engine\n(X25519 + ChaCha20-Poly1305)"]
    end

    subgraph Transport ["🌐 Multi-Protocol Transport (WiFi / USB Tunnel)"]
        Proto["WebRTC | RTSP 2.0 | SRT"]
        Disc["mDNS + UDP Beacon + Async Subnet Port Scanner"]
    end

    subgraph Desktop ["💻 KoeStream Desktop Studio (Windows & Linux)"]
        CipherB["Peer Auth & Frame Decryptor\n+ 30 FPS Keep-Alive Buffer"]
        VCam["C++ FFI Shared Memory\n(OBS VirtualCam / UnityCapture / v4l2loopback)"]
        VAudio["Direct Audio Router\n(Windows WASAPI Cable / Linux PipeWire Mic)"]
    end

    Cam --> CipherA --> Proto --> CipherB
    CipherB --> VCam
    CipherB --> VAudio
```

---

## 📚 Technical Documentation & Portfolio Suite

| Document | 🇬🇧 English | 🇪🇸 Español |
| :--- | :---: | :---: |
| **System Architecture & FFI Pipeline** | [docs/en/ARCHITECTURE.md](docs/en/ARCHITECTURE.md) | [docs/es/ARCHITECTURE.md](docs/es/ARCHITECTURE.md) |
| **Zero-Trust Security & Cryptography** | [docs/en/SECURITY_AND_CRYPTO.md](docs/en/SECURITY_AND_CRYPTO.md) | [docs/es/SECURITY_AND_CRYPTO.md](docs/es/SECURITY_AND_CRYPTO.md) |
| **Streaming Protocols & Benchmarks** | [docs/en/PROTOCOLS_AND_BENCHMARKS.md](docs/en/PROTOCOLS_AND_BENCHMARKS.md) | [docs/es/PROTOCOLS_AND_BENCHMARKS.md](docs/es/PROTOCOLS_AND_BENCHMARKS.md) |
| **Engineering Portfolio Case Study (STAR)** | [docs/en/PORTFOLIO_CASE_STUDY.md](docs/en/PORTFOLIO_CASE_STUDY.md) | [docs/es/PORTFOLIO_CASE_STUDY.md](docs/es/PORTFOLIO_CASE_STUDY.md) |
| **Architecture Decision Records (ADRs)** | [docs/en/adr/](docs/en/adr/) | [docs/es/adr/](docs/es/adr/) |

---

## 🚀 Quick Start & Release Automation

```bash
# 1. Install dependencies & run test suite
flutter pub get
flutter test

# 2. Run in development mode (Windows, Linux, or Android)
flutter run -d windows    # Windows Desktop Client
flutter run -d linux      # Linux Desktop Client
flutter run -d android    # Android Streaming Server

# 3. Unified Cross-Platform Build with release.py (Windows, Android, Linux)
# Auto-detect host desktop platform (+ Android APK):
python scripts/release.py --only-build

# Or build for a specific target platform:
python scripts/release.py --only-build --platform windows  # Portable x64 ZIP
python scripts/release.py --only-build --platform android  # Autonomous Server APK
python scripts/release.py --only-build --platform linux    # Portable x64 tar.gz with chmod permissions
python scripts/release.py --only-build --platform all      # All platforms

# 4. Zero-Load GitHub Release Orchestrator (Raspberry Pi Friendly)
# Dry-run simulation:
python scripts/release.py --dry-run --bump minor

# Live release publication (bumps version, bilingual changelog, tags git, uploads assets to GitHub API):
# Windows (PowerShell):
$env:GITHUB_TOKEN = "your_personal_access_token"
python scripts/release.py --bump minor  # or: --bump patch / --version 2.1.0

# Linux (Bash):
export GITHUB_TOKEN="your_personal_access_token"
python3 scripts/release.py --bump minor

# 5. Configure Conventional Commit Git Hooks (optional)
python scripts/setup_git_hooks.py
```

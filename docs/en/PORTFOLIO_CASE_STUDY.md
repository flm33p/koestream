# Engineering Portfolio Case Study — KoeStream

🌐 **Language:** [**🇬🇧 English**](PORTFOLIO_CASE_STUDY.md) | [**🇪🇸 Español**](../es/PORTFOLIO_CASE_STUDY.md)

> **Project Summary**: Designing and engineering a cross-platform, Zero-Trust encrypted camera and microphone streaming suite in **Flutter, Kotlin, and C++ FFI** for Windows, Linux, and Android — replacing a fragile Python/ADB prototype with an autonomous multi-protocol media engine.

---

## 1. Situation & Problem Statement (Why v1 Needed a Complete Rewrite)

The initial prototype was a Windows-only Python (`CustomTkinter`) wrapper around `scrcpy` and `adb`. While it proved the concept, real-world usage exposed four fundamental systems engineering bottlenecks:

1. **High-Friction Wireless Setup (ADB Dependency)**: Wireless streaming required users to enable Android Developer Options, navigate to Wireless Debugging, pair temporary ports, or connect a USB cable first to run `adb tcpip 5555`. Furthermore, ADB over TCP lacks real-time congestion control, causing streams to freeze on minor WiFi fluctuations.
2. **CPU-Intensive Window Capture (`PrintWindow` Hack)**: To feed a virtual webcam on Windows, v1 spawned `scrcpy.exe` off-screen (`--window-x -2500`), captured GDI bitmaps via Win32 `PrintWindow`/`mss`, converted BGRA to RGB in NumPy, and pushed frames to `pyvirtualcam`. This consumed ~18% CPU and was completely non-portable to Linux.
3. **Audio Feedback Loops**: `scrcpy` played microphone audio through the default Windows speakers for 1–2 seconds before a registry script could redirect it to `VB-CABLE`.
4. **Lack of Network Security**: Opening port `5555` on a shared network exposed the phone without end-to-end media encryption or peer-level access control.

---

## 2. Task & Engineering Objectives

Re-architect the project from the ground up as **KoeStream v2** with five strict goals:
- **Zero-ADB Wireless Plug & Play**: Move capture and server logic directly into an autonomous Android app with a single *"Start Server"* button and instant network discovery.
- **Multi-Protocol Transport**: Support **WebRTC**, **RTSP 2.0**, and **SRT** from a unified interface.
- **Zero-Trust Security**: Ensure only explicitly paired computers can connect, with real-time E2EE packet encryption.
- **Native Cross-Platform Desktop (Windows & Linux)**: Eliminate window capture via C++ FFI shared memory and native WASAPI/PipeWire audio routing.
- **Zero-Load CI/Release Automation**: Automate SemVer releases, bilingual changelogs, and binary publishing to a self-hosted **GitHub server running on a Raspberry Pi** without overloading the Pi's ARM CPU or RAM.

---

## 3. Architecture & Technical Actions Taken

1. **Unified Flutter + Native Monorepo**:
   - Built a single codebase targeting **Android**, **Windows**, and **Linux** sharing 100% of the cryptographic pairing engine (`lib/protocol/crypto_pairing_service.dart`), discovery service (`lib/protocol/discovery_service.dart`), and extensible JSON localization engine (`lib/core/i18n/`).
2. **Zero-Trust Cryptography (`X25519` + `ChaCha20-Poly1305`)**:
   - Implemented mutual pairing via QR Code (`koestream://pair?data=...`) or 6-digit SAS verification, deriving shared secrets with `HKDF-SHA256`, enforcing `HMAC-SHA256` challenge-response on connection, and encrypting raw frames with `ChaCha20-Poly1305` AEAD (`<0.3 ms` latency).
3. **Android 12–15 Power & Camera Resilience**:
   - Combined a native Kotlin `ForegroundService` (`PARTIAL_WAKE_LOCK` + `WIFI_MODE_FULL_LOW_LATENCY`) with an **OLED Black Curtain (`#000000` at `0.01` brightness)** to prevent Android OEM `cameraserver` policies from revoking camera access when the screen is locked.
4. **FFI Virtual Camera + 30 FPS Keep-Alive Buffer**:
   - Built a C++ FFI bridge that prioritizes existing **OBS Virtual Camera** installations on Windows (falling back to lightweight **UnityCapture**) and **`v4l2loopback`** on Linux, backed by an automatic 30 FPS Keep-Alive repeater during transient WiFi drops.

---

## 4. Key Outcomes

- **Zero-ADB Wireless Setup**: Replaced manual ADB pairing with an autonomous Android server, QR/SAS pairing, and 3-layer LAN discovery.
- **Direct Desktop Media Pipeline**: Eliminated Win32 GDI window capture in favor of C++ FFI shared memory and direct WASAPI/PipeWire audio routing.
- **Zero-Load Release Automation**: Automated packaging and publishing via `scripts/release.py` against the GitHub REST API without straining the Raspberry Pi host.

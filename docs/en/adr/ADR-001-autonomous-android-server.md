# ADR-001: Autonomous Multi-Protocol Android Server vs. Wireless ADB

- **Status**: Accepted
- **Date**: 2026-10-22

## Context
In v1 (`legacy/`), wireless camera and audio streaming relied on Android Wireless Debugging (`adb tcpip 5555` + `scrcpy --video-source=camera`). Users had to enable Developer Options, pair randomized ports on Android 11+, or connect a USB cable first. Furthermore, ADB over TCP lacks media-aware congestion control, causing stream freezes on WiFi jitter.

## Decision
Replace Wireless ADB with an **Autonomous Multi-Protocol Server inside the KoeStream Android App** (`WebRTC`, `Raw TCP/UDP`, `SRT`, `RTSP`, `MJPEG`, `RTMP`) announced via mDNS, UDP Broadcast, and subnet port scanning, while retaining `adb forward` + optional `scrcpy` as a Hybrid USB mode.

## Consequences
- **Positive**: 100% Plug & Play over WiFi with zero Developer Options required; resilient to packet loss via WebRTC (`NACK/PLI`) and SRT (`ARQ`).
- **Trade-off**: Android 12–15 suspends `Camera2` when the physical lock button is pressed for standard APKs; mitigated via a `ForegroundService` (`WakeLock` + `WifiLock`) combined with an **OLED Black Curtain (`#000000` at `0.01` brightness)**.

# ADR-003: Direct FFI Shared-Memory Virtual Camera & WASAPI/PipeWire Audio vs. Window Capture

- **Status**: Accepted
- **Date**: 2026-10-22

## Context
In v1, virtual webcam output relied on spawning a hidden `scrcpy.exe` window at `x=-2500`, capturing GDI bitmaps via Win32 `PrintWindow`/`mss`, converting BGRA->RGB in Python NumPy, and routing audio by modifying the Windows Registry (`DefaultEndpoint`), which caused 18% CPU usage and initial speaker echo.

## Decision
1. **Video**: Inject decoded frames directly into **OBS Virtual Camera** shared memory (if installed) or **UnityCapture** on Windows, and **`v4l2loopback` (`/dev/videoX`)** on Linux via C++ FFI, backed by a **30 FPS Keep-Alive Frame** buffer.
2. **Audio**: Bind directly to the hardware WASAPI device ID of `CABLE Input (VB-CABLE)` / `Steam Streaming Microphone` on Windows, and dynamically create a `KoeStream Virtual Mic` via PipeWire/PulseAudio (`pactl`) on Linux.

## Consequences
- **Positive**: ~82% reduction in Desktop CPU usage, zero speaker echo on startup, and seamless webcam persistence during WiFi micro-cuts.

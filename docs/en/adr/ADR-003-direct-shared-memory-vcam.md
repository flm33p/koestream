# ADR-003: Direct FFI Shared-Memory Virtual Camera & WASAPI/PipeWire Audio vs. Window Capture

- **Status**: Accepted
- **Date**: 2026-10-22 (Updated 2026-12-26)

## Context
Virtual webcam output based on spawning hidden `scrcpy.exe` windows, capturing GDI bitmaps via Win32 `PrintWindow`/`mss`, converting BGRA→RGB in Python NumPy, and modifying the Windows Registry (`DefaultEndpoint`) caused high CPU usage and startup speaker echo.

## Decision
1. **Video**: Inject decoded frames directly into **OBS Virtual Camera** shared memory (if installed) or KoeStream's **source-compiled MIT DirectShow capture filter** (`native/virtual_cam/filter/`, wire-compatible with the UnityCapture shared-memory protocol and registered under `HKEY_CURRENT_USER`) on Windows, and **`v4l2loopback` (`/dev/videoX`)** on Linux, backed by a keep-alive frame buffer.
2. **Audio**: Bind directly to the hardware WASAPI device ID of `CABLE Input (VB-CABLE)` / `Steam Streaming Microphone` on Windows, and dynamically route a `KoeStream_Virtual_Mic` via PipeWire/PulseAudio on Linux.

## Consequences
- **Positive**: Eliminates GDI window capture and startup speaker echo, keeps zero binary DLLs in Git, and preserves webcam availability during WiFi micro-cuts.

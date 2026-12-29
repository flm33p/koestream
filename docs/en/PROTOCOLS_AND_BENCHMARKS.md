# KoeStream — Protocols, RTP Codecs & Benchmarks

🌐 **Language:** [**🇬🇧 English**](PROTOCOLS_AND_BENCHMARKS.md) | [**🇪🇸 Español**](../es/PROTOCOLS_AND_BENCHMARKS.md)

## 1. Multi-Protocol Engineering Matrix (Native Zero-Library RFC Implementation)

**KoeStream** focuses its transport layer on **3 modern, secure protocols** tailored for Local Area Networks (LAN) and live broadcast production, architected using **Object-Oriented Programming (Inheritance & Polymorphism)** with zero external protocol libraries:

| Protocol | IETF Specification | Real Latency (Glass-to-Glass) | 5% Packet Loss Resilience | Encryption / Security | Ideal Scenario |
| :--- | :---: | :---: | :---: | :---: | :--- |
| **WebRTC** *(RTP/UDP + DataChannel)* | `RFC 8825` + `RFC 8866` | **35 – 70 ms** | **Excellent** (GCC congestion control + NACK/PLI) | Mandatory `DTLS-SRTP` (`AES-128-GCM`) | **Default WiFi Mode** & Video Calls (Discord, Zoom, Teams). |
| **RTSP 2.0** *(Interleaved TCP / RTP LAN)* | `RFC 7826` + `RFC 3550` | **25 – 65 ms** | **High on LAN** (Pipelining + Interleaved `$`) | Authenticated Session + Zero-Trust Token | **Direct Local LAN Streaming** (VLC, NVR, RTSP 2.0 clients & USB tunnel). |
| **SRT** *(Secure Reliable Transport over UDP)* | `draft-sharabayko-srt` | **50 – 120 ms** (tunable) | **Outstanding** (ARQ NAK recovery) | Native `AES-128 / AES-256` | **Direct OBS Studio Ingest** (`srt://IP:8765`) & Broadcast quality. |

---

## 2. OOP Hierarchy for RTP Video & Audio Codecs (Zero-Libraries)

Each transport protocol polymorphically delegates media packetization to the `RtpPayloadPacketizer` class hierarchy (`lib/protocol/rtp/rtp_payload_packetizer.dart`), implemented from scratch following the IETF RFC specifications:

| Codec | Polymorphic Class | RFC Standard | Bitrate Savings (vs H.264) | Implemented Fragmentation Modes |
| :--- | :--- | :---: | :---: | :--- |
| **H.264 (AVC)** | `H264RtpPacketizer` | **RFC 6184** | Baseline (`1.0x`) | `Single NAL Unit` (1–23), `STAP-A` Aggregation (24), and `FU-A` Fragmentation (28). |
| **H.265 (HEVC)** | `H265RtpPacketizer` | **RFC 7798** | **~30% lower bitrate** (`0.70x`) | 2-byte HEVC Payload Header, `Single NALU`, `AP` (Type 48), and `FU` (Type 49). |
| **AV1** | `Av1RtpPacketizer` | **IETF AV1-RTP** | **~40% lower bitrate** (`0.60x`) | 1-byte `AV1 Aggregation Header` (`Z`, `Y`, `W`, `N`) + OBU fragmentation with `leb128`. |
| **Opus Audio** | `OpusRtpPacketizer` | **RFC 7587** | Fullband `48 kHz` Audio | Opus RTP frames with `minptime=10;useinbandfec=1`. |

---

## 3. Protocols Pruned Following Security & Latency Audit

During the engineering design of **KoeStream v2**, three legacy protocols were intentionally removed:
1. ❌ **Unstructured Raw TCP**: Lacks standardized session state negotiation and travels in cleartext unless wrapped in custom TLS/AEAD. Replaced by **RTSP 2.0 (`RFC 7826`)** with binary interleaved RTP framing (`0x24 '$'`) for LAN/USB setups.
2. ❌ **RTMP**: Flash-era legacy TCP protocol suffering from `400–1200 ms` latency (unusable for interactive webcams) and lacking clean native Opus/AV1 support. Replaced by **SRT**.
3. ❌ **HTTP MJPEG**: Lacks inter-frame compression (consuming 5x–10x more bandwidth and battery than H.264/H.265/AV1) and lacks native RTP audio synchronization.

---

## 4. Architectural Comparison: Legacy v1 vs. KoeStream v2

| Aspect | Legacy v1 (`scrcpy` + WiFi ADB) | **KoeStream v2** (Flutter + Native RFCs + FFI) |
| :--- | :--- | :--- |
| **WiFi Connection Setup** | Manual Developer Options + ADB pairing | 1-click *Start Server* + QR / SAS pairing |
| **Virtual Camera Pipeline** | Off-screen `PrintWindow` capture + NumPy + Pillow | Direct C++ FFI shared-memory injection |
| **Echo on Mic Startup** | Temporary speaker playback before registry redirect | Direct WASAPI `CABLE Input` endpoint binding |
| **Micro-Drop Behavior** | ADB freeze / `scrcpy` disconnect | WebRTC/SRT/RTSP 2.0 + 30 FPS Keep-Alive frame |
| **Linux Compatibility** | None (Win32 GDI & `winreg`) | Native (`v4l2loopback` + PipeWire `pactl` Null-Sink) |

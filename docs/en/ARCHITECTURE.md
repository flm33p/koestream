# KoeStream — System Architecture

🌐 **Language:** [**🇬🇧 English**](ARCHITECTURE.md) | [**🇪🇸 Español**](../es/ARCHITECTURE.md)

## 1. Architectural Vision

**KoeStream** uses a unified **Flutter + Native Kotlin/C++ FFI Monorepo** that compiles into two specialized runtime topologies from a single shared protocol and cryptography core (`lib/protocol/` and `lib/core/`):

1. **Android Target (`MobileServerScreen` + `StreamingForegroundService.kt`)**:
   - Captures hardware-encoded video (`Camera2` -> `MediaCodec` H.264, H.265/HEVC, or AV1) and low-latency audio (`AudioRecord` -> Opus).
   - Runs an autonomous multi-protocol server (`WebRTC`, `RTSP 2.0`, `SRT`) and announces its presence via mDNS and UDP Broadcast beacons.
2. **Desktop Target (`DesktopShell` + `native/virtual_cam/koestream_vcam.cpp`)**:
   - Discovers active devices on the LAN (or over USB `adb forward`), verifies mutual Zero-Trust identity, decodes the stream, and injects frames directly into OS virtual camera/microphone drivers.

---

## 2. OOP Protocol & RTP Packetization Architecture (Inheritance & Polymorphism)

The networking core (`lib/protocol/`) applies the **Strategy**, **Template Method**, and **Factory** patterns across two abstract class hierarchies implemented from scratch following the IETF RFC specifications:

1. **`ProtocolTransport` (`lib/protocol/transports/`)**:
   - `WebRtcProtocolTransport`: SDP negotiation (`RFC 8866`), Trickle ICE, and real-time RTP telemetry.
   - `Rtsp2ProtocolTransport`: Pure Dart **RTSP 2.0 (`RFC 7826`)** implementation featuring the `Init` -> `Ready` -> `Playing` state machine, request pipelining, and binary interleaved framing (`0x24 '$'` + channel + length + RTP packet).
   - `SrtProtocolTransport`: Native **SRT (`draft-sharabayko-srt`)** 16-byte UDP Data (`F=0`) and Control (`F=1`: Handshake, Keep-Alive, ACK, NAK) packet framing.
2. **`RtpPayloadPacketizer` (`lib/protocol/rtp/`)**:
   - `H264RtpPacketizer` (**RFC 6184**): Single NALU, `STAP-A`, and `FU-A` fragmentation.
   - `H265RtpPacketizer` (**RFC 7798**): 2-byte HEVC header, `AP` (Type 48), and `FU` (Type 49).
   - `Av1RtpPacketizer` (**IETF AV1-RTP**): 1-byte AV1 Aggregation Header (`Z`, `Y`, `W`, `N`) and OBU fragmentation with `leb128` length encoding.
   - `OpusRtpPacketizer` (**RFC 7587**): `48 kHz` Opus audio with in-band FEC.

```mermaid
classDiagram
    class ProtocolTransport {
        <<abstract>>
        +StreamingProtocol protocol
        +String protocolVersion
        +String rfcSpecification
        +calculateRecommendedBitrate()
        +buildStreamUrl()
        +handleSignalingMessage()
    }
    class WebRtcProtocolTransport
    class Rtsp2ProtocolTransport
    class SrtProtocolTransport

    class RtpPayloadPacketizer {
        <<abstract>>
        +String codecMimeSubtype
        +int defaultPayloadType
        +packetizeFrame()
        +depacketizePackets()
        +buildSdpAttributes()
    }
    class H264RtpPacketizer
    class H265RtpPacketizer
    class Av1RtpPacketizer
    class OpusRtpPacketizer

    ProtocolTransport <|-- WebRtcProtocolTransport
    ProtocolTransport <|-- Rtsp2ProtocolTransport
    ProtocolTransport <|-- SrtProtocolTransport

    RtpPayloadPacketizer <|-- H264RtpPacketizer
    RtpPayloadPacketizer <|-- H265RtpPacketizer
    RtpPayloadPacketizer <|-- Av1RtpPacketizer
    RtpPayloadPacketizer <|-- OpusRtpPacketizer

    ProtocolTransport --> RtpPayloadPacketizer : delegates RTP packetization & SDP
```

---

## 3. OOP Virtual Camera & Audio Hierarchy (`VirtualCamDriver` & `VirtualAudioRouter`)

The desktop virtual device services (`lib/desktop/services/`) use multi-level inheritance, polymorphism, and the **Null-Object** pattern to isolate Windows and Linux native driver implementations without coupled `if/switch` blocks:

1. **`VirtualCamDriver` Hierarchy (`lib/desktop/services/virtual_cam_service.dart`)**:
   - `WindowsBridgeVirtualCamDriver` *(abstract intermediate class)*: Manages the shared-memory bridge process and 12-byte Big-Endian frame header framing (`[len, width, height]`).
     - `ObsSharedMemoryVirtualCamDriver`: Inspects the Windows Registry (`CLSID {A3FCE0F5-3493-419F-958A-ABA1250EC20B}`) to target an existing **OBS Virtual Camera** installation without launching OBS Studio.
     - `UnityCaptureVirtualCamDriver`: Targets the lightweight **UnityCapture (`KoeStream Camera`)** DirectShow filter.
   - `LinuxV4l2LoopbackDriver`: Writes decoded frames directly to `/dev/videoX` managed by `v4l2loopback`.
   - `NoOpVirtualCamDriver`: **Null-Object** pattern implementation for external stream URL mode (`VirtualCamBackend.none`).
2. **`VirtualAudioRouter` Hierarchy (`lib/desktop/services/virtual_audio_service.dart`)**:
   - `WindowsWasapiAudioRouter`: Disables Windows Communications Audio Ducking (`UserDuckingPreference = 3`) and targets `CABLE Input (VB-Audio Virtual Cable)` or `Steam Streaming Microphone` directly by WASAPI hardware ID.
   - `LinuxPipeWireAudioRouter`: Dynamically loads and unloads `KoeStream_Sink` (`module-null-sink`) and `KoeStream_Virtual_Mic` (`module-remap-source`) via `pactl`.

```mermaid
classDiagram
    class VirtualCamDriver {
        <<abstract>>
        +VirtualCamBackend backend
        +isAvailableOnHost()
        +start(int width, int height, int fps)
        +packFramePacket(Uint8List pixelBuffer, int width, int height)
        +pushFrame(Uint8List pixelBuffer, int width, int height)
        +stop()
    }
    class WindowsBridgeVirtualCamDriver {
        <<abstract>>
    }
    class ObsSharedMemoryVirtualCamDriver
    class UnityCaptureVirtualCamDriver
    class LinuxV4l2LoopbackDriver
    class NoOpVirtualCamDriver

    class VirtualAudioRouter {
        <<abstract>>
        +String platformId
        +prepareAudioEnvironment()
        +detectEndpoints()
        +initializeVirtualMic()
        +disposeVirtualMic()
    }
    class WindowsWasapiAudioRouter
    class LinuxPipeWireAudioRouter

    VirtualCamDriver <|-- WindowsBridgeVirtualCamDriver
    WindowsBridgeVirtualCamDriver <|-- ObsSharedMemoryVirtualCamDriver
    WindowsBridgeVirtualCamDriver <|-- UnityCaptureVirtualCamDriver
    VirtualCamDriver <|-- LinuxV4l2LoopbackDriver
    VirtualCamDriver <|-- NoOpVirtualCamDriver

    VirtualAudioRouter <|-- WindowsWasapiAudioRouter
    VirtualAudioRouter <|-- LinuxPipeWireAudioRouter
```

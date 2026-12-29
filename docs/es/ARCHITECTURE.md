# KoeStream — Arquitectura del Sistema

🌐 **Idioma:** [**🇪🇸 Español**](ARCHITECTURE.md) | [**🇬🇧 English**](../en/ARCHITECTURE.md)

## 1. Visión Arquitectónica

**KoeStream** emplea un **Monorepo unificado en Flutter + Módulos Nativos en Kotlin y C++ FFI** que compila dos topologías de ejecución especializadas a partir de un mismo núcleo compartido de protocolos, criptografía e internacionalización (`lib/protocol/` y `lib/core/`):

1. **Destino Android (`MobileServerScreen` + `StreamingForegroundService.kt`)**:
   - Captura vídeo codificado por hardware (`Camera2` -> `MediaCodec` H.264, H.265/HEVC o AV1) y audio de baja latencia (`AudioRecord` -> Opus).
   - Ejecuta un servidor autónomo multi-protocolo (`WebRTC`, `RTSP 2.0`, `SRT`) y anuncia su disponibilidad mediante mDNS y balizas UDP Broadcast.
2. **Destino Escritorio (`DesktopShell` + `native/virtual_cam/koestream_vcam.cpp`)**:
   - Descubre dispositivos activos en la red local (o por túnel USB `adb forward`), verifica la identidad mutua Zero-Trust, decodifica el flujo e inyecta los fotogramas directamente en los drivers de cámara y micrófono virtual del sistema operativo.

---

## 2. Arquitectura POO de Protocolos y Empaquetado RTP (Herencia y Polimorfismo)

El núcleo de red (`lib/protocol/`) aplica los patrones **Strategy**, **Template Method** y **Factory** mediante dos jerarquías de clases abstractas implementadas desde cero siguiendo los RFCs de la IETF:

1. **`ProtocolTransport` (`lib/protocol/transports/`)**:
   - `WebRtcProtocolTransport`: Negociación SDP (`RFC 8866`), Trickle ICE y telemetría RTP en tiempo real.
   - `Rtsp2ProtocolTransport`: Implementación pura de **RTSP 2.0 (`RFC 7826`)** con máquina de estados (`Init`, `Ready`, `Playing`), pipelining y entramado binario intercalado (`0x24 '$'` + canal + longitud + paquete RTP).
   - `SrtProtocolTransport`: Entramado binario UDP de **SRT (`draft-sharabayko-srt`)** con paquetes de Datos (`F=0`) y Control (`F=1`: Handshake, Keep-Alive, ACK, NAK).
2. **`RtpPayloadPacketizer` (`lib/protocol/rtp/`)**:
   - `H264RtpPacketizer` (**RFC 6184**): Single NALU, `STAP-A` y `FU-A`.
   - `H265RtpPacketizer` (**RFC 7798**): Cabecera HEVC de 2 bytes, `AP` (Type 48) y `FU` (Type 49).
   - `Av1RtpPacketizer` (**IETF AV1-RTP**): Cabecera de agregación AV1 (`Z`, `Y`, `W`, `N`) y fragmentación OBU con codificación `leb128`.
   - `OpusRtpPacketizer` (**RFC 7587**): Audio Opus `48 kHz` con corrección de errores in-band FEC.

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

    ProtocolTransport --> RtpPayloadPacketizer : delega empaquetado RTP y SDP
```

---

## 3. Jerarquía POO de Cámara y Audio Virtual (`VirtualCamDriver` & `VirtualAudioRouter`)

Los servicios de dispositivos virtuales de escritorio (`lib/desktop/services/`) utilizan herencia multinivel, polimorfismo y el patrón **Null-Object** para aislar las implementaciones nativas de Windows y Linux sin condicionales `if/switch` acoplados:

1. **Jerarquía `VirtualCamDriver` (`lib/desktop/services/virtual_cam_service.dart`)**:
   - `WindowsBridgeVirtualCamDriver` *(clase abstracta intermedia)*: Gestiona el puente de memoria compartida y el empaquetado de cabeceras de fotograma de 12 bytes (`[len, width, height]`).
     - `ObsSharedMemoryVirtualCamDriver`: Detecta en el Registro (`CLSID {A3FCE0F5-3493-419F-958A-ABA1250EC20B}`) si **OBS Virtual Camera** está instalado e inyecta fotogramas sin abrir OBS Studio.
     - `UnityCaptureVirtualCamDriver`: Inyecta en el filtro DirectShow **UnityCapture (`KoeStream Camera`)**.
   - `LinuxV4l2LoopbackDriver`: Escribe los fotogramas decodificados directamente en `/dev/videoX` a través de `v4l2loopback`.
   - `NoOpVirtualCamDriver`: Implementación del patrón **Null-Object** para el modo solo URL externa (`VirtualCamBackend.none`).
2. **Jerarquía `VirtualAudioRouter` (`lib/desktop/services/virtual_audio_service.dart`)**:
   - `WindowsWasapiAudioRouter`: Desactiva la atenuación de comunicaciones de Windows (`UserDuckingPreference = 3`) y selecciona directamente el ID de hardware de `CABLE Input (VB-Audio Virtual Cable)` o `Steam Streaming Microphone`.
   - `LinuxPipeWireAudioRouter`: Crea y descarga dinámicamente `KoeStream_Sink` (`module-null-sink`) y `KoeStream_Virtual_Mic` (`module-remap-source`) mediante `pactl`.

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

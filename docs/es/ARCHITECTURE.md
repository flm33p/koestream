# KoeStream — Arquitectura del Sistema (v1.0.0)

🌐 **Idioma:** [**🇪🇸 Español**](ARCHITECTURE.md) | [**🇬🇧 English**](../en/ARCHITECTURE.md)

## 1. Visión Arquitectónica

**KoeStream v1.0.0** separa estrictamente la interfaz de usuario de la ingeniería de sistemas:

- **Core en Rust de 5 Crates (`rust/crates/*`)**: Gestiona criptografía, empaquetado/transcodificación multimedia, red multi-protocolo, descubrimiento LAN/USB y transferencia E2EE de archivos y portapapeles.
- **Pipelines Multimedia Nativos**: Kotlin (`Camera2`/`MediaCodec`/`AudioRecord` + JNI) en Android, C++17 (Media Foundation, WASAPI y filtro DirectShow MIT compilado desde fuente) en Windows, y `libavcodec`/`libswscale` dinámico (VA-API/CPU) + `v4l2loopback` + PipeWire/PulseAudio en Linux.
- **UI Flutter Modular (`lib/features/*`)**: Habla únicamente con `koestream-ffi` mediante `flutter_rust_bridge` v2 para RPCs de control, telemetría a 4 Hz y previsualización limitada — **los NALUs de vídeo y el audio PCM a 48 kHz nunca cruzan el heap/GC de Dart**.

---

## 2. Organización del Workspace Rust (`rust/crates/*`)

| Crate | Ruta | Responsabilidad |
| :--- | :--- | :--- |
| **`koestream-crypto`** | `rust/crates/koestream-crypto/` | PQC híbrido (`X25519 + ML-KEM-768`), `TLS 1.3 X25519MLKEM768` (`rustls` + `aws-lc-rs`), desafío-respuesta `HMAC-SHA256` con caché anti-replay, AEAD `ChaCha20-Poly1305`, pairing QR compacto + SAS de 6 dígitos y persistencia en almacén del SO (DPAPI / Secret Service / Android Keystore). |
| **`koestream-media`** | `rust/crates/koestream-media/` | Empaquetadores RTP (H.264 RFC 6184, H.265 RFC 7798, AV1-RTP) y ensamblador `RtpVideoAssembler`, mux/demux MPEG-TS ISO 13818-1, `opus-pure` (Rust puro, MIT) + PCM 48 kHz, SIMD NV12→RGBA (`yuvutils-rs`), ring-buffer de preview y puentes nativos (`platform/windows.rs`, `platform/linux.rs`, `ingress.rs`). |
| **`koestream-transport`** | `rust/crates/koestream-transport/` | Trait `MediaTransport` compartido sobre **WebRTC** (`str0m` sans-I/O + WHEP), **RTSP 1.0/2.0** (UDP unicast, TCP interleaved `$`, `rtsps://`) y **SRT** (`srt-tokio` + MPEG-TS). Incluye descubrimiento triple (`discovery.rs`), gestor USB ADB (`usb_adb.rs`), plano de control TLS 1.3 PQC (`control.rs`) y transferencia E2EE siempre activa (`file_transfer.rs`). |
| **`koestream-ffi`** | `rust/crates/koestream-ffi/` | API de control/telemetría/preview con `flutter_rust_bridge` v2 (`api.rs`, `models.rs`, `runtime.rs`) compilada como `cdylib` + `rlib` y puntos de entrada JNI para Android. |
| **`koestream-bench`** | `rust/crates/koestream-bench/` | Microbenchmarks de cripto/medios y harness E2E de 24 escenarios en loopback con inyección determinista de pérdidas y delay. |

---

## 3. Flujo del Plano de Datos Nativo (Sin GC de Dart)

```mermaid
flowchart LR
    subgraph Android ["Emisor Android"]
        Cam["Camera2 + MediaCodec\n(H.264 / H.265 / AV1)"]
        Aud["AudioRecord 48 kHz\n(NS / AEC)"]
    end

    subgraph Core ["Core Rust (koestream-*)"]
        Ing["koestream-media\nOpus / PCM + RTP / MPEG-TS"]
        Cry["koestream-crypto\nAEAD PQC / TLS 1.3 opcional"]
        Trp["koestream-transport\nWebRTC | RTSP 1.0/2.0 | SRT"]
    end

    subgraph Desktop ["Receptor Desktop"]
        Win["Windows (C++17 vía build.rs)\nWMF -> SIMD NV12->RGBA\nFiltro DirectShow (HKCU) + WASAPI"]
        Lin["Linux (libloading + ioctl)\nlibavcodec (VA-API/CPU)\nv4l2loopback + PipeWire/PulseAudio"]
        Ui["UI Flutter (lib/features/*)\nControl + Telemetría 4 Hz + Preview limitado"]
    end

    Cam -->|"JNI DirectByteBuffer"| Ing
    Aud -->|"JNI DirectByteBuffer"| Ing
    Ing --> Cry --> Trp
    Trp --> Win
    Trp --> Lin
    Win -.->|"Preview ring-buffer (si pestaña visible)"| Ui
    Lin -.->|"Preview ring-buffer (si pestaña visible)"| Ui
```

---

## 4. Topología de Puertos Dedicada

| Puerto | Protocolo | Uso | Modo de Seguridad |
| :---: | :--- | :--- | :--- |
| **`8765`** | TCP / TLS 1.3 PQC | Control Android, pairing, `/api/connect` y transferencia de archivos/portapapeles | **Siempre Zero-Trust PQC** (`X25519MLKEM768`) |
| **`8766`** | UDP Broadcast | Beacons de descubrimiento en LAN | Solo metadatos locales |
| **`8767`** | TCP / TLS 1.3 PQC | Control Desktop / recepción de archivos y portapapeles | **Siempre Zero-Trust PQC** |
| **`8768`** | HTTP (solo WebRTC Abierto) | Señalización WHEP estándar para clientes/navegadores WebRTC externos | Abierto (`DTLS-SRTP` según RFC 8827) |
| **`8554`** | TCP/UDP (RTSP / RTSPS) | RTSP 1.0/2.0 (`rtsp://` Abierto, `rtsps://` PQC) y túnel USB ADB | Según modo |
| **`9000`** | UDP (SRT) | Listener SRT (`srt://` Abierto/AES-256, `koestream+srt://` PQC) | Según modo |

---

## 5. Estructura Modular de la UI Flutter (`lib/`)

- `lib/core/bridge/`: Bindings generados de `flutter_rust_bridge` v2 (`api.dart`, `frb_generated*.dart`), modelos tipados y controladores `ChangeNotifier` (`desktop_controller.dart`, `mobile_controller.dart`).
- `lib/core/i18n/`: Localización JSON intercambiable en caliente (`en.json`, `es.json`).
- `lib/core/theme/`: `koestream_theme.dart` con los tokens de diseño *Midnight Precision Instrument*.
- `lib/features/devices/`: Shell de escritorio, lista de dispositivos descubiertos, tarjeta USB ADB, modal QR y diálogo de conexión manual.
- `lib/features/av_monitor/`: Superficie de previsualización limitada y controles de ganancia/VU.
- `lib/features/file_share/`: Interfaz compartida Desktop/Mobile de archivos y portapapeles E2EE.
- `lib/features/settings/`: System tray, atajos personalizables, verificación de drivers virtuales, tema e idioma.
- `lib/features/mobile_server/`: Pantalla de servidor Android, panel de opciones por protocolo y tarjeta URI, panel PQC, lista de equipos de confianza, escáner QR nativo con ZXing y Cortina Negra OLED.

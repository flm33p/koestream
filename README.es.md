# KoeStream

🌐 **Idioma / Language:** [**🇪🇸 Español**](README.es.md) | [**🇬🇧 English**](README.md)

[![CI](https://github.com/flm33p/koestream/actions/workflows/ci.yml/badge.svg)](https://github.com/flm33p/koestream/actions/workflows/ci.yml)
[![Pages](https://github.com/flm33p/koestream/actions/workflows/pages.yml/badge.svg)](https://flm33p.github.io/koestream/)
[![License: MIT](https://img.shields.io/badge/license-MIT-e4f222?style=flat-square&labelColor=0f1011)](LICENSE)
![Version](https://img.shields.io/badge/version-1.0.0-d0d6e0?style=flat-square&labelColor=0f1011)
![Platforms](https://img.shields.io/badge/platforms-Windows%20%7C%20Linux%20%7C%20Android-27a644?style=flat-square&labelColor=0f1011)

**KoeStream** convierte un teléfono Android en una cámara y micrófono virtual de estudio inalámbrica o por USB para **Windows** y **Linux**, construida sobre un **core en Rust de 5 crates**, **criptografía híbrida post-cuántica (`X25519 + ML-KEM-768`)**, un **plano de datos 100% nativo** (sin GC de Dart en el hot path) y **tres protocolos reales** (WebRTC, RTSP 1.0/2.0 y SRT).

- **Web pública:** [flm33p.github.io/koestream](https://flm33p.github.io/koestream/)
- **Arquitectura y Benchmarks interactivos:** [flm33p.github.io/koestream/engineering.html](https://flm33p.github.io/koestream/engineering.html)
- **Releases:** [github.com/flm33p/koestream/releases](https://github.com/flm33p/koestream/releases)

---

## ✨ Aspectos Clave de Ingeniería

- **Core en Rust de 5 Crates (`rust/crates/*`)**: `koestream-crypto`, `koestream-media`, `koestream-transport`, `koestream-ffi` (`flutter_rust_bridge` v2) y `koestream-bench`.
- **Plano de Datos 100% Nativo (Sin GC de Dart en el hot path)**:
  - **Android**: `Camera2` + `MediaCodec` (H.264/H.265/AV1) + `AudioRecord` (48 kHz) envían frames mediante JNI `DirectByteBuffer` directamente a Rust.
  - **Windows**: Decodificador Media Foundation + conversión SIMD NV12→RGBA (`yuvutils-rs`) + filtro DirectShow compilado desde código fuente bajo MIT (`native/virtual_cam/filter/`, registro en `HKEY_CURRENT_USER` sin permisos de administrador) + enrutamiento de micrófono virtual WASAPI.
  - **Linux**: `libavcodec`/`libswscale` (VA-API/fallback CPU vía `libloading` en runtime) + `v4l2loopback` (`/dev/videoX`) + micrófono virtual PipeWire/PulseAudio.
- **Seguridad Zero-Trust Post-Cuántica (`koestream-crypto`)**:
  - **Acuerdo de claves**: `X25519 + ML-KEM-768` (NIST FIPS 203) combinado con `HKDF-SHA256` y **TLS 1.3 `X25519MLKEM768`** (`rustls` + `aws-lc-rs`).
  - **Vinculación mutua y defensa anti-replay**: QR compacto (clave `X25519` de 32 B + compromiso SHA-256 de 32 B de la clave `ML-KEM-768` de 1.184 B) o verificación SAS de 6 dígitos, validado mediante desafío-respuesta `HMAC-SHA256` con caché de 1.024 nonces.
  - **Cifrado de medios y archivos**: AEAD `ChaCha20-Poly1305` (RFC 8439) para streaming y **TLS 1.3 PQC siempre activo** para control, pairing y transferencia de archivos/portapapeles en el puerto `:8765` (aislado del modo Abierto).
  - **Persistencia en almacén del SO**: Android Keystore, Windows DPAPI y Linux Secret Service (`keyring`).
- **Motor Multi-Protocolo Real (`koestream-transport`)**:
  - **WebRTC** (`str0m` sans-I/O, ICE + DTLS-SRTP, NACK/RTX, servidor WHEP en modo Abierto, PQC + AEAD estilo SFrame en modo Zero-Trust).
  - **RTSP 1.0 / 2.0** (RFC 2326 / RFC 7826, UDP unicast, TCP interleaved `$`, `rtsps://` sobre TLS 1.3 PQC y transporte automático por túnel USB ADB).
  - **SRT** (listener `srt-tokio` + mux/demux MPEG-TS ISO/IEC 13818-1, TSBPD + ARQ NAK + `TLPKTDROP`).
- **Descubrimiento Triple Capa, Autoconexión y UI Flutter Modular**:
  - mDNS (`_koestream._tcp.local`), beacons UDP broadcast (`:8766`), escáner de subred acotado (`:8765`) y gestor USB `adb forward`.
  - Autoconexión automática para móviles vinculados con recuperación tras micro-cortes de Wi-Fi (la desconexión manual evita bucles de reconexión).
  - Transferencia bidireccional de archivos, carpetas y portapapeles siempre cifrada con PQC, confirmación manual por defecto, Drag & Drop en Windows, Android Share Sheet y guardado directo en `Descargas/KoeStream`.
  - Comprobación real en el registro de Windows (`HKCU`/`HKLM`) para la Cámara Virtual DirectShow con botón **Registrar / Reparar Cámara Virtual** en 1 clic, más configuración guiada de audio virtual (enlace oficial de VB-CABLE e instalación confirmada de VoiceMeeter vía `winget`).
  - Preferencias persistentes en JSON, ganancia de micrófono hasta 400%, perfiles rápidos personalizados en móvil, grabador de benchmark real móvil→PC de 10 segundos, i18n EN/ES, system tray, atajos personalizables y Cortina Negra OLED.

---

## 📐 Arquitectura del Sistema

```mermaid
flowchart LR
    subgraph Android ["Emisor Android (Kotlin + JNI)"]
        Cam["Camera2 + MediaCodec\nH.264 / H.265 / AV1"]
        Mic["AudioRecord 48 kHz\nNS / AEC"]
    end

    subgraph Rust ["Workspace Rust 5 Crates (rust/crates/*)"]
        Media["koestream-media\nOpus · PCM · RTP · MPEG-TS · SIMD"]
        Crypto["koestream-crypto\nX25519 + ML-KEM-768 · TLS 1.3 PQC · AEAD"]
        Trans["koestream-transport\nWebRTC (str0m) · RTSP 1.0/2.0 · SRT"]
        Ffi["koestream-ffi\nFRB v2 (Control + Telemetría 4 Hz)"]
    end

    subgraph Desktop ["Receptor Desktop (Windows y Linux)"]
        Win["Windows: WMF + Filtro DirectShow\n(HKCU, MIT) + WASAPI"]
        Lin["Linux: libavcodec (VA-API/CPU)\nv4l2loopback + PipeWire/PulseAudio"]
    end

    Cam -->|"JNI DirectByteBuffer"| Media
    Mic -->|"JNI DirectByteBuffer"| Media
    Media --> Crypto --> Trans
    Trans --> Win
    Trans --> Lin
    Ffi -.->|"Solo control / preview"| Desktop
```

---

## 📊 Resumen de Benchmarks Medidos

Fuente: [`docs/benchmarks/latest.md`](docs/benchmarks/latest.md) | [`docs/benchmarks/latest.json`](docs/benchmarks/latest.json) (`windows/x86_64`, 16 CPUs lógicas, 120 fotogramas/escenario @ 30 FPS, `15.360 B`/fotograma, UTC `2026-12-26T12:08:36Z`).

### Microbenchmarks

| Benchmark | Media (µs) | Rendimiento | Notas |
| :--- | :---: | :---: | :--- |
| `color/nv12_to_rgba_1080p_simd` | `155.11` | `50,996.5 MB/s` | **22.91× más rápido** que escalar (`3,553.92 µs`) |
| `handshake/hybrid_x25519_mlkem768` | `129.18` | `7,741 ops/s` | Línea base solo `X25519`: `63.97 µs` |
| `tls/tls13_pqc_x25519mlkem768_handshake` | `341.31` | `2,930 ops/s` | Handshake TLS 1.3 PQC completo |
| `aead/chacha20poly1305_1080p_50kb` | `72.80` | `670.7 MB/s` | 720p (15 KB): `22.47 µs` (`651.8 MB/s`) |
| `auth/hmac_sha256_challenge_sign_verify` | `0.39` | `2,586,318 ops/s` | Verificación en tiempo constante |
| `opus/encode_decode_20ms_48khz` | `55.50` | `18,019 ops/s` | `opus-pure` (Rust puro, MIT) |

### Resumen E2E en Loopback (Modo Zero-Trust PQC)

| Protocolo | 0% Pérdida (p50 / Entrega) | 2% Pérdida (p50 / Entrega) | 5% Pérdida (p50 / p99 / Entrega) |
| :--- | :---: | :---: | :---: |
| **RTSP-TCP** | `0.18 ms` / `100.0%` | `3.51 ms` / `100.0%` | `7.04 ms` / `26.79 ms` / `100.0%` |
| **RTSP-UDP** | `0.22 ms` / `100.0%` | `3.46 ms` / `75.0%` | `6.79 ms` / `7.06 ms` / `48.3%` |
| **WebRTC** | `0.32 ms` / `100.0%` | `3.60 ms` / `100.0%` | `156.94 ms` / `452.39 ms` / `99.2%` |
| **SRT** (`40 ms` TSBPD) | `46.80 ms` / `100.0%` | `46.19 ms` / `100.0%` | `44.98 ms` / `59.41 ms` / `99.2%` |

### Resumen Real en Wi-Fi LAN (Android → Windows, Zero-Trust PQC)

Medido directamente desde **Monitor A/V → Medir 10s (Benchmark)** (`2026-12-28`, 2 s warm-up + 10 s @ 4 Hz por escenario, 24/24 escenarios OK con `0.0%` de pérdida).

| Protocolo (`1920×1080@30`) | Conexión | RTT p50 / p99 | Jitter (medio) | FPS (medio / mín) | Bitrate |
| :--- | :---: | :---: | :---: | :---: | :---: |
| **WebRTC** | `61 ms` | `18.20` / `28.46 ms` | `6.75 ms` | `29.6` / `28.0` | `4.68 Mbps` |
| **RTSP-TCP** | `421 ms` | `16.07` / `25.88 ms` | `6.11 ms` | `30.0` / `29.0` | `5.05 Mbps` |
| **RTSP-UDP** | `145 ms` | `19.97` / `28.17 ms` | `5.71 ms` | `30.0` / `29.0` | `5.05 Mbps` |
| **SRT** | `65 ms` | `16.51` / `21.25 ms` | `6.66 ms` | `30.0` / `29.0` | `5.40 Mbps` |

> Nota: las pruebas E2E de `koestream-bench` miden el rendimiento real emisor/receptor en loopback `127.0.0.1` (sin captura Camera2/MediaCodec ni latencia de radio Wi-Fi). Puedes capturar telemetría real móvil→PC desde **Monitor A/V → Medir 10s (Benchmark)**. Matriz completa de 24 escenarios (Abierto vs. Zero-Trust PQC) y metodología: [**docs/es/PROTOCOLS_AND_BENCHMARKS.md**](docs/es/PROTOCOLS_AND_BENCHMARKS.md).

---

## 📚 Documentación

| Documento | 🇪🇸 Español | 🇬🇧 English |
| :--- | :---: | :---: |
| **Arquitectura del Sistema** | [docs/es/ARCHITECTURE.md](docs/es/ARCHITECTURE.md) | [docs/en/ARCHITECTURE.md](docs/en/ARCHITECTURE.md) |
| **Seguridad Zero-Trust y PQC** | [docs/es/SECURITY_AND_CRYPTO.md](docs/es/SECURITY_AND_CRYPTO.md) | [docs/en/SECURITY_AND_CRYPTO.md](docs/en/SECURITY_AND_CRYPTO.md) |
| **Protocolos y Benchmarks** | [docs/es/PROTOCOLS_AND_BENCHMARKS.md](docs/es/PROTOCOLS_AND_BENCHMARKS.md) | [docs/en/PROTOCOLS_AND_BENCHMARKS.md](docs/en/PROTOCOLS_AND_BENCHMARKS.md) |
| **Caso de Estudio de Portafolio (STAR)** | [docs/es/PORTFOLIO_CASE_STUDY.md](docs/es/PORTFOLIO_CASE_STUDY.md) | [docs/en/PORTFOLIO_CASE_STUDY.md](docs/en/PORTFOLIO_CASE_STUDY.md) |
| **Decisiones de Arquitectura (ADRs)** | [docs/es/adr/](docs/es/adr/README.md) | [docs/en/adr/](docs/en/adr/README.md) |

---

## 🚀 Inicio Rápido

```bash
# 1. Verificar el workspace de Rust (5 crates)
cargo fmt --manifest-path rust/Cargo.toml --all -- --check
cargo clippy --manifest-path rust/Cargo.toml --workspace --all-targets -- -D warnings
cargo test --manifest-path rust/Cargo.toml --workspace

# 2. Verificar la UI Flutter y ejecutar pruebas
flutter pub get
flutter analyze
flutter test

# 3. Ejecutar en modo desarrollo
flutter run -d windows    # Cliente Desktop Windows
flutter run -d linux      # Cliente Desktop Linux
flutter run -d android    # Servidor de Streaming Android

# 4. Reproducir benchmarks (genera tablas JSON + Markdown)
cargo run --release --manifest-path rust/Cargo.toml -p koestream-bench -- --all

# 5. Compilar y empaquetar artefactos (Windows / Linux / Android)
python scripts/release.py --only-build --platform windows
python scripts/release.py --only-build --platform android
python scripts/release.py --only-build --platform linux

# 6. Publicar un Release en GitHub (API REST con GITHUB_TOKEN o fallback a `gh` CLI)
python scripts/release.py --dry-run --bump minor
python scripts/release.py --bump minor
```

---

## ⚖️ Licencia

Publicado bajo la [Licencia MIT](LICENSE) (`Copyright (c) 2026 flm33p`).
Las atribuciones de crates, paquetes y compatibilidad de protocolo (incluido el aviso MIT para el filtro DirectShow compatible con UnityCapture) están en [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md).

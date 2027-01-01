<div align="center">

# KoeStream

**Conecta tu móvil Android al PC por Wi-Fi o cable USB y úsalo como webcam para videollamadas y/o como micrófono para tus programas en Windows y Linux. Sin cuentas, sin nube, con cifrado post-cuántico de extremo a extremo y mínima latencia. Además, puedes compartir archivos.**

🇪🇸 **Español** | 🇬🇧 [Read in English](README.md)

[![CI](https://github.com/flm33p/koestream/actions/workflows/ci.yml/badge.svg)](https://github.com/flm33p/koestream/actions/workflows/ci.yml)
[![Pages](https://github.com/flm33p/koestream/actions/workflows/pages.yml/badge.svg)](https://koestream.flm33p.com/)
![Rust Core](https://img.shields.io/badge/Rust-5--crate%20core-d0d6e0?style=flat-square&labelColor=0f1011)
![Flutter](https://img.shields.io/badge/Flutter-UI%20Control%20Plane-02569B?style=flat-square&labelColor=0f1011)
![PQC](https://img.shields.io/badge/Security-X25519%20%2B%20ML--KEM--768-27a644?style=flat-square&labelColor=0f1011)
[![License: MIT](https://img.shields.io/badge/licencia-MIT-e4f222?style=flat-square&labelColor=0f1011)](LICENSE)

[Web pública](https://koestream.flm33p.com/) · [Arquitectura y Benchmarks](https://koestream.flm33p.com/engineering.html) · [Releases](https://github.com/flm33p/koestream/releases) · [Seguridad](docs/es/SECURITY_AND_CRYPTO.md) · [ADRs](docs/es/adr/README.md)

</div>

---

## Por Qué Construí Esto

Empecé KoeStream con dos objetivos:

1. **Una herramienta práctica y privada para mi día a día**: quería reutilizar mi móvil Android como cámara y micrófono en Discord, Zoom, Meet y OBS por Wi-Fi o cable USB — sin suscripciones, sin cuentas y sin que el vídeo salga nunca de mi red local.
2. **Un laboratorio real de ingeniería de sistemas**: construir el pipeline de extremo a extremo me permitió profundizar en un **core de Rust de 5 crates**, **integraciones nativas C++/SO** (cámara virtual DirectShow, Media Foundation, WASAPI, `v4l2loopback`, `libavcodec`, PipeWire/PulseAudio), **Android `Camera2` + `MediaCodec` sobre JNI `DirectByteBuffer`** y **criptografía híbrida post-cuántica** (`X25519 + ML-KEM-768`, NIST FIPS 203).

La arquitectura sigue una regla simple: **mantener el vídeo y audio en bruto fuera de Dart**. Flutter gestiona la interfaz, la configuración y la telemetría a 4 Hz, mientras cada fotograma viaja estrictamente por Kotlin/JNI → Rust → drivers nativos del SO.

---

## Arquitectura y Estructura del Proyecto

```mermaid
flowchart LR
    subgraph Android ["Emisor Android (Kotlin + JNI)"]
        Cam["Camera2 + MediaCodec\nH.264 / H.265 / AV1"]
        Mic["AudioRecord 48 kHz\nNS / AEC"]
    end

    subgraph Rust ["Core en Rust de 5 Crates (rust/crates/*)"]
        Media["koestream-media\nOpus · PCM · RTP · MPEG-TS · SIMD"]
        Crypto["koestream-crypto\nX25519 + ML-KEM-768 · TLS 1.3 · AEAD"]
        Trans["koestream-transport\nWebRTC · RTSP 1.0/2.0 · SRT"]
        Ffi["koestream-ffi\nFRB v2 (Control + Telemetría 4 Hz)"]
    end

    subgraph Desktop ["Receptor Desktop (Windows y Linux)"]
        Win["Windows: WMF + DirectShow\n(HKCU, MIT) + WASAPI"]
        Lin["Linux: libavcodec + v4l2loopback\n+ PipeWire / PulseAudio"]
    end

    Cam -->|"JNI DirectByteBuffer"| Media
    Mic -->|"JNI DirectByteBuffer"| Media
    Media --> Crypto --> Trans
    Trans --> Win
    Trans --> Lin
    Ffi -.->|"Solo control / preview"| Desktop
```

| Módulo | Stack | Rol |
| :--- | :--- | :--- |
| [`rust/crates/koestream-crypto`](rust/crates/koestream-crypto) | Rust, `ml-kem`, `x25519-dalek`, `rustls` | PQC híbrido (`X25519 + ML-KEM-768`), TLS 1.3, OTP de un solo uso, `ChaCha20-Poly1305` y persistencia en almacén del SO |
| [`rust/crates/koestream-media`](rust/crates/koestream-media) | Rust, `opus-pure`, `yuvutils-rs`, `libloading` | Empaquetadores RTP/MPEG-TS, SIMD NV12→RGBA, buffer de preview limitado y backends nativos Windows/Linux |
| [`rust/crates/koestream-transport`](rust/crates/koestream-transport) | Rust, `str0m`, `srt-tokio`, `mdns-sd` | WebRTC/WHEP, RTSP 1.0/2.0, SRT, descubrimiento LAN, túnel USB ADB y archivos/portapapeles E2EE |
| [`rust/crates/koestream-ffi`](rust/crates/koestream-ffi) | Rust, `flutter_rust_bridge` v2, `jni` | API de control tipada, telemetría a 4 Hz, entrypoints JNI Android y orquestación del runtime |
| [`rust/crates/koestream-bench`](rust/crates/koestream-bench) | Rust, `criterion` | Microbenchmarks reproducibles y matriz E2E loopback de 24 escenarios (latencia/pérdida) |
| [`lib/`](lib/) | Flutter / Dart | UI modular escritorio y móvil (`devices`, `av_monitor`, `file_share`, `settings`, `mobile_server`), i18n EN/ES |
| [`native/`](native/) y [`android/`](android/) | C++17, Kotlin, Android SDK | Filtro DirectShow MIT compilado desde fuente (`HKCU`), wrappers WMF/WASAPI, `Camera2`/`MediaCodec`/Keystore |

---

## Protocolos y Rendimiento Medido

Los tres protocolos funcionan tanto en **modo Abierto** (compatible con OBS, VLC, FFmpeg y navegador) como en **modo Zero-Trust PQC**:

| Protocolo (`1920×1080@30` Wi-Fi LAN) | Ideal para | Compromiso | RTT p50 / p99 | FPS (medio) |
| :--- | :--- | :--- | :---: | :---: |
| **WebRTC** | Opción por defecto para Discord, Zoom, Meet y navegador | Recupera pérdidas (NACK/RTX); algo más de negociación inicial | `18.2 / 28.5 ms` | `29.6` |
| **RTSP-TCP / UDP** | Cable USB, OBS Studio, VLC y FFmpeg | Mínima sobrecarga en LAN/USB; UDP pierde frames si hay ruido | `16.1 / 25.9 ms` | `30.0` |
| **SRT** | Wi-Fi inestable y directos | Buffer fijo de 40 ms intercambia un poco de retardo por estabilidad | `16.5 / 21.3 ms` | `30.0` |

**Microbenchmarks destacados del core en Rust** (`windows/x86_64`, [`docs/benchmarks/latest.json`](docs/benchmarks/latest.json)):
- **NV12 → RGBA 1080p (SIMD):** `155.1 µs` (**22.91×** más rápido que escalar `3,553.9 µs`).
- **Handshake híbrido `X25519 + ML-KEM-768`:** `129.2 µs` (`7,741 ops/s`); handshake TLS 1.3 PQC completo: `341.3 µs`.
- **`ChaCha20-Poly1305` 1080p (50 KB):** `72.8 µs` (`670.7 MB/s`).

> La matriz completa de 24 escenarios en loopback (0% / 2% / 5% pérdida) y los gráficos reales están en la [página de ingeniería](https://koestream.flm33p.com/engineering.html) y en [docs/es/PROTOCOLS_AND_BENCHMARKS.md](docs/es/PROTOCOLS_AND_BENCHMARKS.md).

---

## Características Principales

- **Hot path sin GC de Dart** — codificación hardware H.264/H.265/AV1 en Android directa hacia Rust y los drivers del SO.
- **Seguridad Zero-Trust PQC** — emparejamiento `X25519 + ML-KEM-768` por QR o PIN de 6 dígitos de un solo uso (TTL + rate-limit), con claves persistidas en Windows DPAPI, Linux Secret Service y Android Keystore.
- **Archivos y portapapeles siempre cifrados** — envío bidireccional de archivos, carpetas o texto copiado por TLS 1.3 PQC con confirmación antes de recibir.
- **Autodescubrimiento y túnel USB ADB** — mDNS, beacons UDP, escaneo de subred y conexión USB plug-and-play con reconexión automática ante micro-cortes Wi-Fi.
- **Drivers virtuales guiados** — registro en 1 clic de la cámara virtual DirectShow en HKCU (sin administrador), autodetección de `v4l2loopback` en Linux y asistentes de audio virtual.
- **Dictado local offline opcional (Desktop)** — descarga bajo demanda de ONNX Runtime dinámico + Moonshine Streaming Tiny MIT (ES/EN, ~50 MB) verificados con SHA-256, escribiendo en el cursor con atajo personalizable y sin VB-CABLE.
- **Actualizaciones integradas verificadas con SHA-256** — comprobación diaria no bloqueante en GitHub Releases con instalación en 1 clic verificada en Windows y Android, y aviso de desfase de versión entre PC y móvil.
- **Pensado para llamadas largas** — servicio en primer plano con wake/Wi-Fi locks, Cortina Negra OLED, ganancia de micro hasta 400%, atajos personalizables, bandeja del sistema e idioma EN/ES.

---

## Inicio Rápido

### Usar Releases Precompiladas
Descarga los binarios desde [GitHub Releases](https://github.com/flm33p/koestream/releases):
- **Android:** [`koestream-android.apk`](https://github.com/flm33p/koestream/releases/latest/download/koestream-android.apk) (`arm64-v8a`)
- **Windows:** [`koestream-windows-x64-setup.exe`](https://github.com/flm33p/koestream/releases/latest/download/koestream-windows-x64-setup.exe) (instalador en 1 clic, registra la cámara virtual DirectShow sin permisos de administrador) o [`koestream-windows-x64.zip`](https://github.com/flm33p/koestream/releases/latest/download/koestream-windows-x64.zip) (portable)
- **Linux:** [`koestream-linux-x64.tar.gz`](https://github.com/flm33p/koestream/releases/latest/download/koestream-linux-x64.tar.gz) (portable, usa `libavcodec`, `v4l2loopback` y PipeWire/PulseAudio del sistema)

### Compilar y Verificar Localmente
```bash
# 1. Verificar el workspace de Rust
cargo fmt --manifest-path rust/Cargo.toml --all -- --check
cargo clippy --manifest-path rust/Cargo.toml --workspace --all-targets -- -D warnings
cargo test --manifest-path rust/Cargo.toml --workspace

# 2. Verificar la UI de Flutter
flutter pub get
flutter analyze
flutter test

# 3. Ejecutar en desarrollo
flutter run -d windows    # o -d linux / -d android

# 4. Empaquetar releases portables
python scripts/release.py --only-build --platform windows
python scripts/release.py --only-build --platform android
python scripts/release.py --only-build --platform linux
```

---

## Documentación

* **[Arquitectura del Sistema](docs/es/ARCHITECTURE.md)** — Pipeline extremo a extremo, concurrencia y límites del SO.
* **[Seguridad y Criptografía Post-Cuántica](docs/es/SECURITY_AND_CRYPTO.md)** — KEM híbrido, vinculación, anti-replay y keystores.
* **[Protocolos y Benchmarks](docs/es/PROTOCOLS_AND_BENCHMARKS.md)** — Matriz completa de 24 escenarios, metodología y pruebas reales.
* **[Caso de Estudio de Portafolio (STAR)](docs/es/PORTFOLIO_CASE_STUDY.md)** — Problema, decisiones y resultados de ingeniería.
* **[Decisiones de Arquitectura (ADRs)](docs/es/adr/README.md)** · **[Licencias de Terceros](THIRD_PARTY_LICENSES.md)** · **[Changelog](CHANGELOG.md)**

---

## Licencia

Publicado bajo la [Licencia MIT](LICENSE) (`Copyright (c) 2026 flm33p`).
Las atribuciones de crates y compatibilidad de protocolo (incluido el aviso MIT para el filtro DirectShow compatible con UnityCapture) están en [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md).

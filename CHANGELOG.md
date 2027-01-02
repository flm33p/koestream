# Changelog — KoeStream

All notable changes to **KoeStream** are documented in this file (English with collapsible Spanish notes), adhering to [Semantic Versioning](https://semver.org/) and [Conventional Commits](https://www.conventionalcommits.org/).

## [v1.1.1] — 2027-01-02

### ✨ Highlights
- **Mobile Idle Standby Mode**: Keeps the Android server open while automatically pausing Camera2 and AudioRecord when no PC is connected (with a 5 s grace period on disconnect). Capture wakes on demand when a client joins, with distinct Stopped / Standby / Live UI states and an optional toggle in Advanced Options (enabled by default).
- **Automated Release Notes**: `.github/workflows/release.yml` now extracts the matching `CHANGELOG.md` section automatically on version tags and appends the Assets table and Full Changelog comparison link.

### 🐛 Fixes
- **RTSP (`rtsp.rs`)**: Replaced cancel-unsafe request reading during playback with a persistent buffer that cleanly drains binary `$`-prefixed interleaved RTCP/RTP packets (preventing disconnects with OBS/VLC/FFmpeg), advertises and answers `GET_PARAMETER` keepalives, cleans up disconnected clients from `active_clients`, and reads server stats live.
- **SRT (`srt.rs`)**: Fixed client leak on disconnect, added idle peer disconnect detection via `sock.try_next()`, graceful client shutdown notification, and live `active_clients` stats.
- **WebRTC (`webrtc.rs`)**: Read `active_clients` and `keyframe_requests` live from `server_state` even when no media frames are being sent during Standby.

<details>
<summary>🇪🇸 Notas en español</summary>

#### ✨ Novedades principales
- **Modo Espera en el móvil (*Idle Standby*)**: mantiene el servidor Android abierto pausando cámara y micrófono automáticamente cuando no hay ningún PC conectado (con 5 s de gracia ante microcortes). La captura se reactiva al instante al conectar un cliente, con estados visuales diferenciados (Detenido / En espera / En directo) e interruptor opcional en Opciones Avanzadas (activado por defecto).
- **Notas de release automatizadas**: `.github/workflows/release.yml` extrae automáticamente la sección correspondiente de `CHANGELOG.md` al publicar un tag y añade la tabla de archivos y el enlace de comparación.

#### 🐛 Correcciones
- **RTSP (`rtsp.rs`)**: corregido el corte en RTSP TCP interleaved al recibir paquetes binarios RTCP (`$...`) de OBS/VLC/FFmpeg, soporte para keepalives `GET_PARAMETER`, limpieza de clientes desconectados y lectura en vivo de `active_clients`.
- **SRT (`srt.rs`)**: corregida la fuga de clientes al desconectar, añadida detección de cierre en reposo (`sock.try_next()`), cierre ordenado y estadísticas en vivo.
- **WebRTC (`webrtc.rs`)**: lectura en vivo de clientes activos y solicitudes de keyframe incluso sin frames salientes durante el modo espera.

</details>

## [v1.1.0] — 2027-01-01

### ✨ Highlights
- **Optional Offline Local Dictation (Desktop — Windows & Linux)**: Extensible Rust `LocalSttEngine` architecture with on-demand dynamic **ONNX Runtime v1.24.4** + MIT **Moonshine Streaming Tiny** (`es` and `en`, ~48–49 MB each), verified with SHA-256. Reads phone PCM directly (no VB-CABLE needed), types at the active cursor (`SendInput` on Windows; `wtype`/`xdotool`/clipboard fallback on Linux), and supports a customizable always-active shortcut (`Ctrl + Alt + D` default).
- **In-App SHA-256 Verified Updater & Peer Version Check**: Daily non-blocking check against GitHub Releases with SHA-256 verified 1-click install on Windows & Android, plus `app_version` / `capabilities` advertisement in `/api/info` to surface peer version mismatches.
- **Universal HTTPS QR Pairing & Auto-Open Modal**: Scannable `https://koestream.flm33p.com/pair#data=...` QR links with Android deep-link support, automatic QR modal opening when connecting to an unpaired PQC phone, and improved sender awaiting-acceptance feedback for file transfers.
- **Desktop & Mobile UX Overhaul**: Dedicated **Video** and **Audio** tabs on Desktop, compact `LayoutBuilder`-safe sidebar animation, streamlined Settings (merged Transfers into System Behavior, paired Theme & Language under **Appearance & Language**, removed redundant Frame Keep-Alive toggle, localized virtual driver chips and `Mute/Unmute`), guided 3-step Windows **VB-CABLE** assistant + zero-download `Win + H` option, and Mobile **Paired Devices** + **Language** inside Configuration.

### 🐛 Fixes
- Request IDR keyframes on connect/PLI (using `str0m` `direct_api().stream_rx_by_mid` in `rtp_mode`) and harden WMF decoder & preview mount on first connect.
- Fit Desktop window safely to monitor work area, disable tray-minimize by default, and enforce single instance on Windows/Linux.
- Serialize `koestream-ffi` integration tests sharing the global runtime singleton.

<details>
<summary>🇪🇸 Notas en español</summary>

#### ✨ Novedades principales
- **Dictado local offline opcional (Windows y Linux)**: motor extensible `LocalSttEngine` en Rust con descarga bajo demanda de **ONNX Runtime v1.24.4** + **Moonshine Streaming Tiny** (`es` y `en`, ~48–49 MB cada uno) verificados con SHA-256. Lee el PCM del móvil directamente (sin VB-CABLE), escribe en el cursor activo y soporta atajo personalizable siempre activo (`Ctrl + Alt + D` por defecto).
- **Actualizador integrado verificado con SHA-256 y detección de desfase**: comprobación diaria contra GitHub Releases con instalación en 1 clic verificada en Windows y Android, más aviso cuando PC y móvil tienen versiones desfasadas.
- **Emparejamiento QR HTTPS universal y apertura automática**: enlaces escaneables `https://koestream.flm33p.com/pair#data=...` con deep-link en Android, apertura automática del QR al conectar a un móvil no vinculado y aviso de espera de aceptación al enviar archivos.
- **Mejoras de interfaz en escritorio y móvil**: pestañas separadas de **Vídeo** y **Audio**, configuración simplificada (Transferencias junto a Comportamiento del sistema, Tema e Idioma en **Apariencia e idioma**), guía de 3 pasos de **VB-CABLE** + opción `Win + H` sin descargas en Windows, y **Dispositivos vinculados** + **Idioma** dentro de Configuración en Android.

#### 🐛 Correcciones
- Solicitud de keyframes IDR al conectar/PLI y mejora del montaje inicial de la vista previa y decodificador WMF.
- Ajuste automático de la ventana de escritorio al área de trabajo, minimizar a bandeja desactivado por defecto e instancia única en Windows/Linux.
- Serialización de los tests de integración FFI sobre el singleton global.

</details>

## [v1.0.1] — 2026-12-30

### 🔧 Engineering & Maintenance
- Stream E2EE files over persistent TLS (`stream_v1`) for higher throughput and lower overhead (`2e21a00`).
- Slim Android APK and desktop release builds (`caa5836`).

<details>
<summary>🇪🇸 Notas en español</summary>

#### 🔧 Ingeniería y mantenimiento
- Transferencia E2EE de archivos en streaming sobre TLS persistente (`stream_v1`) para mayor velocidad y menor consumo (`2e21a00`).
- Optimización del tamaño del APK de Android y los paquetes de escritorio (`caa5836`).

</details>

## [v1.0.0] — 2026-12-26

### ✨ Highlights
- **Rust 5-Crate Core Workspace (`rust/crates/*`)**: `koestream-crypto`, `koestream-media`, `koestream-transport`, `koestream-ffi` (`flutter_rust_bridge` v2), and `koestream-bench`.
- **Hybrid Post-Quantum Cryptography (Zero-Trust)**: `X25519 + ML-KEM-768` (NIST FIPS 203) key agreement, `TLS 1.3 X25519MLKEM768` (`rustls` + `aws-lc-rs`), `HMAC-SHA256` challenge-response with bounded replay cache, `ChaCha20-Poly1305` AEAD, compact QR commitment + 6-digit SAS pairing, and OS keystore persistence (Android Keystore, Windows DPAPI, Linux Secret Service).
- **Real 3-Protocol Transport Engine**: Pull-server architecture on Android supporting **WebRTC** (`str0m` sans-I/O, WHEP in Open mode, PQC + SFrame AEAD in Zero-Trust mode), **RTSP 1.0/2.0** (UDP unicast / TCP interleaved `$` / `rtsps://`), and **SRT** (`srt-tokio` + ISO 13818-1 MPEG-TS mux/demux).
- **100% Native Data-Plane (Zero Dart GC Hot Path)**: Android `Camera2`/`MediaCodec`/`AudioRecord` via JNI `DirectByteBuffer` → Rust → Windows WMF + SIMD NV12→RGBA (`22.91×` vs scalar) + source-compiled MIT DirectShow filter + WASAPI, and Linux `libavcodec` (VA-API/CPU fallback) + `v4l2loopback` + PipeWire/PulseAudio.
- **Discovery, USB ADB Tunnel, Auto-Connect & Always-On E2EE File/Clipboard Transfer**: mDNS (`_koestream._tcp.local`), UDP broadcast beacons, bounded subnet scanner, `adb forward` manager, paired-phone auto-connect with Wi-Fi micro-drop recovery, and bidirectional PQC chunked file/folder/clipboard transfer with default incoming confirmation, Windows Drag & Drop, Android Share Sheet, and Android `Downloads/KoeStream` export.
- **Native Windows Driver Diagnostics & Guided Setup**: Real DirectShow Virtual Camera registry verification (`HKCU`/`HKLM`) with 1-click HKCU registration/repair, WASAPI float32 mix-format fallback (skipping `16ch` collisions), and guided VB-CABLE / VoiceMeeter (`winget`) setup.
- **Modular Flutter UI (`lib/features/*`)**: Borderless hairline studio design across desktop and mobile (`devices`, `av_monitor`, `file_share`, `settings`, `mobile_server`) with persistent JSON preferences, 400% mic gain boost, custom mobile profiles, 10s live Mobile→PC benchmark recorder, A/V Monitor status strip, EN/ES localization, system tray, custom hotkeys, and OLED Black Curtain.
- **Reproducible Benchmarks & Interactive Engineering Site (`koestream-bench`, `site/engineering.html`)**: Microbenchmarks and 24-scenario loopback E2E matrix published in [`docs/benchmarks/latest.md`](docs/benchmarks/latest.md) and [`docs/benchmarks/latest.json`](docs/benchmarks/latest.json), comparative bar charts (latency p50/p99, jitter, delivery), plain-language metrics glossary, and protocol chooser.
- **GitHub CI/CD & Pages**: MIT `LICENSE`, `THIRD_PARTY_LICENSES.md`, `.github/workflows/ci.yml` (Ubuntu + Windows Rust & Flutter), `.github/workflows/pages.yml` (`site/`), and GitHub Releases orchestrator (`scripts/release.py`).

<details>
<summary>🇪🇸 Notas en español</summary>

#### ✨ Novedades principales
- **Núcleo Rust en 5 crates (`rust/crates/*`)**: `koestream-crypto`, `koestream-media`, `koestream-transport`, `koestream-ffi` (`flutter_rust_bridge` v2) y `koestream-bench`.
- **Criptografía poscuántica híbrida (Zero-Trust)**: intercambio `X25519 + ML-KEM-768` (NIST FIPS 203), `TLS 1.3 X25519MLKEM768`, autenticación `HMAC-SHA256` contra repetición, cifrado `ChaCha20-Poly1305` AEAD, emparejamiento QR + código SAS de 6 dígitos y almacén seguro nativo del sistema operativo.
- **Motor multiprotocolo real**: servidor en Android compatible con **WebRTC** (`str0m` WHEP y PQC + SFrame AEAD), **RTSP 1.0/2.0** (UDP / TCP interleaved / `rtsps://`) y **SRT** (`srt-tokio` + MPEG-TS).
- **Plano de datos 100 % nativo**: Android `Camera2`/`MediaCodec`/`AudioRecord` por JNI `DirectByteBuffer` → Rust → Windows WMF + SIMD NV12→RGBA + filtro DirectShow MIT + WASAPI, y Linux `libavcodec` + `v4l2loopback` + PipeWire/PulseAudio.
- **Descubrimiento, túnel USB ADB, reconexión automática y transferencia E2EE**: mDNS, beacons UDP, escáner de subred, `adb forward`, reconexión ante microcortes Wi-Fi y envío bidireccional cifrado de archivos, carpetas y portapapeles.
- **Interfaz Flutter modular, benchmarks reproducibles y CI/CD**: diseño minimalista en escritorio y móvil (EN/ES), bandeja del sistema, atajos personalizables, cortina OLED, web interactiva con benchmarks y flujos automáticos en GitHub Actions.

</details>

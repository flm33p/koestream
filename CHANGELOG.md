# Changelog — KoeStream

## [v2.2.0] — 2026-10-30

### 🇬🇧 English Release Notes / 🇪🇸 Notas de la Versión

#### ✨ Features / Nuevas Funcionalidades
- feat: arquitectura multi-transporte (RTSP 2.0, SRT, WebRTC), decodificador hardware MFT, audio virtual WASAPI y migracion a Gradle KTS (c8c76b4)

## [v2.1.0] — 2026-10-25

### 🇬🇧 English Release Notes / 🇪🇸 Notas de la Versión

#### ✨ Features / Nuevas Funcionalidades
- feat(release): soporte compilación Linux vía WSL y ruta custom de Flutter (d1a7aca)
- feat: soporte cable USB (túnel ADB 0ms), optimizador WebRTC bitrate y unificación de builds multi-plataforma (9632c50)
- feat: Linear Design System ("Midnight Precision Instrument") + runtime theme & accent color support (f467bb8)

#### 🔧 Engineering & Maintenance / Ingeniería y Mantenimiento
- feat: soporte de system tray, window_manager, actualización a Gradle 9 y dependencias (a302f84)

## [v2.0.1] — 2026-10-22

### 🇬🇧 English Release Notes / 🇪🇸 Notas de la Versión

#### ✨ Features / Nuevas Funcionalidades
- feat: general fixes (0a1d395)
- feat: complete rewrite to KoeStream v2.0 (Flutter monorepo + Zero-Trust E2EE) (30ddbdd)
- feat: control puerto 5555 desde Dashboard + aclaracion USB (ff7ffdf)
- feat: indicador puerto 5555 activo en Dashboard y Conexion (87eb2fd)
- feat(frontend): redesign minimal - sidebar lateral + dashboard unico adaptativo + light/dark toggle (5515613)

#### 🔧 Engineering & Maintenance / Ingeniería y Mantenimiento
- chore: snapshot pre-redesign minimal frontend - backup before sidebar/dashboard refactor (e9b337c)

All notable changes to **KoeStream** are documented in this file in both English and Spanish, adhering to [Semantic Versioning](https://semver.org/) and [Conventional Commits](https://www.conventionalcommits.org/).

## [v2.0.0] — 2026-10-22

### 🇬🇧 English Release Notes / 🇪🇸 Notas de la Versión

#### ✨ Features / Nuevas Funcionalidades
- **Complete Architecture Rewrite (`KoeStream v2.0`)**: Migrated from legacy Python CustomTkinter + ADB wrapper to a unified cross-platform **Flutter + Native Kotlin/C++ FFI** monorepo for Windows, Linux, and Android.
- **Autonomous Android Streaming Server**: One-click *"Start Server"* on Android with multi-protocol selection (**WebRTC**, **Raw H.264/Opus TCP**, **SRT**, **RTSP**, **HTTP MJPEG**, **RTMP**) — zero ADB or Developer Options required over WiFi.
- **Zero-Trust Security & E2EE**: Mutual pairing via **X25519 ECDH** (QR Code or 6-digit SAS verification), **HMAC-SHA256** challenge-response access control, and **ChaCha20-Poly1305 / DTLS-SRTP / SRT-AES256** stream encryption.
- **Triple-Layer Network Discovery**: Instant live device list via **mDNS (`_koestream._tcp`)**, **UDP Broadcast Beacons**, and an **Asynchronous Subnet Port Scanner**.
- **Direct FFI Virtual Camera & Echo-Free Virtual Audio**: Shared-memory frame injection (prioritizing existing **OBS Virtual Camera** installations + **UnityCapture** on Windows and **`v4l2loopback`** on Linux) with **Keep-Alive Frame** resilience, plus direct **WASAPI (`VB-CABLE` / `Steam Mic`)** and **Linux `PipeWire/PulseAudio`** virtual microphone routing.
- **OLED Black Curtain & Power Locks**: Prevents Android 12–15 camera suspension while reducing AMOLED display power to 0 mW.
- **Extensible Internationalization (i18n)**: Hot-swappable **English (`en`)** and **Spanish (`es`)** locales across Desktop, Mobile, and Documentation.

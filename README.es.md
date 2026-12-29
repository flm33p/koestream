# KoeStream

🌐 **Idioma / Language:** [**🇪🇸 Español**](README.es.md) | [**🇬🇧 English**](README.md)

![Versión](https://img.shields.io/badge/version-2.2.0-00D2FF?style=flat-square)
![Plataformas](https://img.shields.io/badge/plataformas-Windows%20%7C%20Linux%20%7C%20Android-10B981?style=flat-square)
![Stack](https://img.shields.io/badge/stack-Flutter%20%2B%20Kotlin%20%2B%20C%2B%2B%20FFI-12141C?style=flat-square)
![Seguridad](https://img.shields.io/badge/seguridad-Zero--Trust%20X25519%20%2B%20ChaCha20--Poly1305-10B981?style=flat-square)

**KoeStream** es una plataforma multiplataforma de cámara y micrófono virtual de latencia ultrabaja para **Windows, Linux y Android**. Convierte cualquier teléfono Android en una webcam y micrófono profesional por WiFi o cable USB **sin depender de ADB en modo inalámbrico**, con **vinculación criptográfica previa (Zero-Trust)** y **selector multi-protocolo**.

---

## ✨ Puntos Clave de Ingeniería

- **Servidor Autónomo en Android (Cero ADB en WiFi)**: Pulsa *"Abrir Servidor"* en la app Android para emitir vídeo y audio por hardware (`Camera2`/`MediaCodec` + `AudioRecord`) mediante un `ForegroundService` con `PARTIAL_WAKE_LOCK` y `WIFI_MODE_FULL_LOW_LATENCY`.
- **Selector Multi-Protocolo**:
  - **WebRTC (`DTLS-SRTP`)**: Bitrate adaptativo, recuperación de paquetes (`NACK/PLI`) y baja latencia para WiFi inestable.
  - **RTSP 2.0 (`RFC 7826` + `RFC 3550`)**: Streaming TCP/RTP intercalado para redes LAN, túneles USB y clientes RTSP compatibles.
  - **SRT (`Secure Reliable Transport`)**: Calidad constante nivel broadcast con recuperación ARQ y entrada directa en **OBS Studio** (`srt://IP:8765`).
- **Seguridad Zero-Trust y Cifrado Punto a Punto (E2EE)**:
  - **Vinculación Mutua (`X25519 ECDH` + `HKDF-SHA256`)**: Vincula tu PC una sola vez escaneando el **código QR del PC** o verificando el código SAS de 6 dígitos (`849-201`). Cualquier dispositivo desconocido en la misma WiFi es rechazado automáticamente (`403 Forbidden`) mediante retos **HMAC-SHA256**.
  - **Cifrado en Tiempo Real**: Cifra los fotogramas y el audio con **`ChaCha20-Poly1305` AEAD** (`<0.3 ms` de sobrecarga), `DTLS-SRTP` (WebRTC) o `AES-256` (SRT).
- **Descubrimiento de Red en 3 Capas**:
  1. **mDNS / Zeroconf (`_koestream._tcp.local`)**
  2. **Latidos UDP Broadcast (Puerto `8766`)**
  3. **Escáner Asíncrono de Subred por Puerto (Puerto `8765`)** — actualiza en vivo la lista de dispositivos en `<1.5s` incluso cuando el router bloquea tráfico multicast.
- **Cámara Virtual por FFI Directo y Audio Virtual sin Eco**:
  - **Vídeo**: Inyección directa en memoria compartida C++ FFI priorizando instalaciones existentes de **OBS Virtual Camera** en Windows, **UnityCapture (`KoeStream Camera`)** como alternativa ligera y **`v4l2loopback` (`/dev/videoX`)** en Linux. Incluye **Frame Keep-Alive a 30 FPS** para que Discord/Zoom/OBS no pierdan la cámara ante microcortes.
  - **Audio**: Ruteo directo **WASAPI** hacia `CABLE Input (VB-CABLE)` o `Steam Streaming Microphone` en Windows (cero eco en altavoces y cero hacks del registro) y creación dinámica de micrófono virtual nativo (`KoeStream Virtual Mic`) con **PipeWire/PulseAudio** en Linux.
- **Modo Directo por Cable USB**: Conecta el **Servidor KoeStream sobre USB (`adb forward tcp:8765`)** para transmisión de latencia ultrabaja con 0ms de fluctuación WiFi.
- **Cortina Negra OLED (`#000000` + Brillo `0.01`)**: Evita que Android 12–15 corte el acceso a `Camera2` al bloquear el teléfono mientras apaga físicamente los píxeles de pantallas AMOLED (`0 mW`).

---

## 📚 Documentación Técnica y Suite de Portfolio

| Documento | 🇪🇸 Español | 🇬🇧 English |
| :--- | :---: | :---: |
| **Arquitectura del Sistema y Pipeline FFI** | [docs/es/ARCHITECTURE.md](docs/es/ARCHITECTURE.md) | [docs/en/ARCHITECTURE.md](docs/en/ARCHITECTURE.md) |
| **Seguridad Zero-Trust y Criptografía** | [docs/es/SECURITY_AND_CRYPTO.md](docs/es/SECURITY_AND_CRYPTO.md) | [docs/en/SECURITY_AND_CRYPTO.md](docs/en/SECURITY_AND_CRYPTO.md) |
| **Comparativa de Protocolos y Benchmarks** | [docs/es/PROTOCOLS_AND_BENCHMARKS.md](docs/es/PROTOCOLS_AND_BENCHMARKS.md) | [docs/en/PROTOCOLS_AND_BENCHMARKS.md](docs/en/PROTOCOLS_AND_BENCHMARKS.md) |
| **Caso de Estudio de Ingeniería (STAR)** | [docs/es/PORTFOLIO_CASE_STUDY.md](docs/es/PORTFOLIO_CASE_STUDY.md) | [docs/en/PORTFOLIO_CASE_STUDY.md](docs/en/PORTFOLIO_CASE_STUDY.md) |
| **Decisiones de Arquitectura (ADRs)** | [docs/es/adr/](docs/es/adr/) | [docs/en/adr/](docs/en/adr/) |

---

## 🚀 Inicio Rápido y Automatización de Releases en GitHub

```bash
# 1. Instalar dependencias y ejecutar suite de tests
flutter pub get
flutter test

# 2. Ejecutar en desarrollo (Windows, Linux o Android)
flutter run -d windows    # Cliente de escritorio Windows
flutter run -d linux      # Cliente de escritorio Linux
flutter run -d android    # Servidor de streaming Android

# 3. Compilación unificada de Releases con release.py (Windows, Android, Linux)
# Compilar todo según el sistema anfitrión (+ Android APK):
python scripts/release.py --only-build

# O compilar por plataforma específica:
python scripts/release.py --only-build --platform windows  # ZIP portable (x64)
python scripts/release.py --only-build --platform android  # APK autónomo de servidor
python scripts/release.py --only-build --platform linux    # tar.gz portable (x64) con permisos chmod
python scripts/release.py --only-build --platform all      # Compila todas las plataformas

# 4. Automatización y Publicación de Releases en GitHub (Cero Carga / Raspberry Pi)
# Modo simulación (Dry-Run):
python scripts/release.py --dry-run --bump minor

# Publicación oficial en GitHub (actualiza CHANGELOG.md, version, tag git y sube binarios a la API):
# Windows (PowerShell):
$env:GITHUB_TOKEN = "tu_personal_access_token"
python scripts/release.py --bump minor  # o: --bump patch / --version 2.1.0

# Linux (Bash):
export GITHUB_TOKEN="tu_personal_access_token"
python3 scripts/release.py --bump minor

# 5. Activar Git Hooks de Conventional Commits (opcional)
python scripts/setup_git_hooks.py
```

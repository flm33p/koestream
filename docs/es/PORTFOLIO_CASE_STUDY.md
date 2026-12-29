# Caso de Estudio de Ingeniería (Portfolio) — KoeStream

🌐 **Idioma:** [**🇪🇸 Español**](PORTFOLIO_CASE_STUDY.md) | [**🇬🇧 English**](../en/PORTFOLIO_CASE_STUDY.md)

> **Resumen del Proyecto**: Diseño e implementación desde cero de una suite multiplataforma de cámara y micrófono virtual con seguridad Zero-Trust en **Flutter, Kotlin y C++ FFI** para Windows, Linux y Android, reemplazando un prototipo frágil en Python/ADB por un motor multimedia autónomo multi-protocolo.

---

## 1. Situación y Problema (Por qué la v1 necesitaba una reingeniería total)

El prototipo inicial era una aplicación en Python (`CustomTkinter`) exclusiva para Windows que envolvía `scrcpy` y `adb`. En el uso real presentaba cuatro cuellos de botella críticos de ingeniería de sistemas:

1. **Fricción e inestabilidad en WiFi (Dependencia de ADB)**: Obligaba al usuario a activar Opciones de desarrollador, emparejar puertos aleatorios de Depuración Inalámbrica o conectar antes un cable USB (`adb tcpip 5555`). Además, ADB sobre TCP carece de control de congestión multimedia, congelando la imagen ante el menor microcorte WiFi.
2. **Captura de ventana con alto consumo de CPU (`PrintWindow`)**: Para alimentar la cámara virtual en Windows, la v1 abría una ventana oculta de `scrcpy.exe` en `-2500px`, capturaba bitmaps GDI con `PrintWindow`/`mss`, convertía BGRA a RGB en NumPy y redimensionaba en CPU. Consumía ~18% de CPU y no funcionaba en Linux.
3. **Acople y eco de audio**: `scrcpy` reproducía el micrófono por los altavoces predeterminados de Windows durante 1–2 segundos antes de que un script lograra modificar el Registro para enviarlo a `VB-CABLE`.
4. **Ausencia de seguridad en red local**: Abrir el puerto `5555` en una red compartida dejaba el dispositivo expuesto sin autenticación criptográfica ni cifrado punto a punto.

---

## 2. Objetivos de Ingeniería para KoeStream v2

Rediseñar la plataforma bajo cinco requisitos estrictos:
- **Cero ADB en WiFi (Plug & Play real)**: Convertir la app Android en un servidor autónomo con un botón *"Abrir Servidor"* y descubrimiento instantáneo en red.
- **Transporte Multi-Protocolo**: Soportar **WebRTC**, **RTSP 2.0** y **SRT** desde una interfaz unificada.
- **Seguridad Zero-Trust**: Garantizar que solo ordenadores vinculados previamente puedan conectarse, cifrando el flujo en tiempo real.
- **Escritorio Nativo en Windows y Linux**: Inyección directa por C++ FFI en memoria compartida y ruteo directo de audio WASAPI / PipeWire sin eco.
- **Automatización de Releases "Zero-Load"**: Publicar versiones SemVer, changelogs bilingües y binarios en un servidor **GitHub alojado en una Raspberry Pi** sin saturar su RAM ni su CPU ARM.

---

## 3. Decisiones Técnicas e Implementación

1. **Monorepo Unificado Flutter + Módulos Nativos**:
   - Un único repositorio para **Android**, **Windows** y **Linux** que comparte al 100% el motor criptográfico (`lib/protocol/crypto_pairing_service.dart`), el descubrimiento triple (`lib/protocol/discovery_service.dart`) y el sistema de internacionalización extensible (`lib/core/i18n/`).
2. **Criptografía Zero-Trust (`X25519` + `ChaCha20-Poly1305`)**:
   - Vinculación mutua mediante código QR (`koestream://pair?data=...`) o código SAS de 6 dígitos, derivación `HKDF-SHA256`, control de acceso por retos `HMAC-SHA256` y cifrado de fotogramas con `ChaCha20-Poly1305` AEAD (`<0.3 ms` de sobrecarga).
3. **Mitigación de Restricciones de Cámara en Android 12–15**:
   - Combinación de un `ForegroundService` nativo en Kotlin (`PARTIAL_WAKE_LOCK` + `WIFI_MODE_FULL_LOW_LATENCY`) con el modo **Cortina Negra OLED (`#000000` al `0.01` de brillo)** para evitar que Android corte la cámara al bloquear el teléfono, reduciendo el consumo de pantalla a `0 mW`.
4. **Cámara Virtual FFI + Buffer Keep-Alive a 30 FPS**:
   - Puente C++ FFI que prioriza instalaciones existentes de **OBS Virtual Camera** en Windows (con fallback a **UnityCapture**) y **`v4l2loopback`** en Linux, respaldado por un generador Keep-Alive a 30 FPS durante microcortes WiFi.

---

## 4. Resultados Clave

- **Conexión inalámbrica sin ADB**: Sustitución del emparejamiento manual de ADB por un servidor Android autónomo, vinculación QR/SAS y descubrimiento LAN en 3 capas.
- **Pipeline multimedia directo en escritorio**: Eliminación de la captura de ventanas Win32 GDI en favor de memoria compartida C++ FFI y ruteo directo WASAPI/PipeWire.
- **Automatización de releases sin carga en el servidor**: Empaquetado y publicación automatizados mediante `scripts/release.py` contra la API REST de GitHub sin sobrecargar la Raspberry Pi.

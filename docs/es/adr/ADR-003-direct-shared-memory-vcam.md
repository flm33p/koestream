# ADR-003: Cámara Virtual por FFI en Memoria Compartida y Audio WASAPI/PipeWire frente a Captura de Ventana

- **Estado**: Aceptado
- **Fecha**: 2026-10-22

## Contexto
En la v1, la cámara virtual capturaba una ventana oculta de `scrcpy.exe` en `x=-2500` usando Win32 `PrintWindow`/`mss`, convertía BGRA->RGB en NumPy y ruteaba el audio modificando el Registro de Windows (`DefaultEndpoint`), provocando un ~18% de uso de CPU y eco inicial en los altavoces.

## Decisión
1. **Vídeo**: Inyectar los fotogramas decodificados directamente en la memoria compartida de **OBS Virtual Camera** (si ya está instalado) o **UnityCapture** en Windows, y en **`v4l2loopback` (`/dev/videoX`)** en Linux mediante C++ FFI, respaldado por un buffer **Frame Keep-Alive a 30 FPS**.
2. **Audio**: Vincular el flujo de salida directamente al ID de hardware WASAPI de `CABLE Input (VB-CABLE)` / `Steam Streaming Microphone` en Windows, y crear dinámicamente un micrófono nativo `KoeStream Virtual Mic` con PipeWire/PulseAudio (`pactl`) en Linux.

## Consecuencias
- **Positivas**: ~82% menos uso de CPU en escritorio, eliminación total del eco en altavoces y persistencia de la webcam ante microcortes WiFi.

# ADR-003: Cámara Virtual por FFI en Memoria Compartida y Audio WASAPI/PipeWire frente a Captura de Ventana

- **Estado**: Aceptado
- **Fecha**: 2026-10-22 (Actualizado 2026-12-26)

## Contexto
La salida de cámara virtual basada en lanzar ventanas ocultas de `scrcpy.exe`, capturar bitmaps GDI con `PrintWindow`/`mss`, convertir BGRA→RGB en NumPy y modificar el Registro de Windows (`DefaultEndpoint`) provocaba alto consumo de CPU y eco inicial en altavoces.

## Decisión
1. **Vídeo**: Inyectar frames decodificados directamente en la memoria compartida de **OBS Virtual Camera** (si está instalada) o en el **filtro DirectShow MIT compilado desde código fuente** (`native/virtual_cam/filter/`, compatible con el protocolo de memoria compartida de UnityCapture y registrado en `HKEY_CURRENT_USER`) en Windows, y en **`v4l2loopback` (`/dev/videoX`)** en Linux, respaldado por un buffer de keep-alive.
2. **Audio**: Enlazar directamente al ID de hardware WASAPI de `CABLE Input (VB-CABLE)` / `Steam Streaming Microphone` en Windows y enrutar dinámicamente `KoeStream_Virtual_Mic` vía PipeWire/PulseAudio en Linux.

## Consecuencias
- **Positivas**: Elimina la captura GDI de ventanas y el eco inicial en altavoces, evita DLLs binarias en Git y mantiene la cámara virtual activa durante microcortes WiFi.

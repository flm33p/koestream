# ADR-001: Servidor Autónomo Multi-Protocolo en Android frente a ADB Inalámbrico

- **Estado**: Aceptado
- **Fecha**: 2026-10-22

## Contexto
En la v1 (`legacy/`), la transmisión inalámbrica dependía de la Depuración Inalámbrica de Android (`adb tcpip 5555` + `scrcpy --video-source=camera`). Esto exigía activar Opciones de desarrollador, emparejar puertos cambiantes en Android 11+ o conectar antes un cable USB. Además, ADB sobre TCP carece de control de congestión multimedia, congelando la imagen ante microcortes WiFi.

## Decisión
Reemplazar ADB Inalámbrico por un **Servidor Autónomo Multi-Protocolo dentro de la App Android KoeStream** (`WebRTC`, `Raw TCP/UDP`, `SRT`, `RTSP`, `MJPEG`, `RTMP`) anunciado por mDNS, UDP Broadcast y escáner de puertos de subred, conservando `adb forward` + `scrcpy` opcional como modo híbrido por cable USB.

## Consecuencias
- **Positivas**: Experiencia 100% Plug & Play en WiFi sin Opciones de desarrollador; resistencia a pérdida de paquetes mediante WebRTC (`NACK/PLI`) y SRT (`ARQ`).
- **Compromiso (Mitigado)**: Android 12–15 suspende `Camera2` al pulsar el botón físico de bloqueo en APKs estándar; se resuelve combinando un `ForegroundService` (`WakeLock` + `WifiLock`) con el modo **Cortina Negra OLED (`#000000` al `0.01` de brillo)**.

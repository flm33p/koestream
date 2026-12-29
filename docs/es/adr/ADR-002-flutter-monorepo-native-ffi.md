# ADR-002: Monorepo Unificado en Flutter con Módulos Nativos Kotlin y C++ FFI

- **Estado**: Aceptado
- **Fecha**: 2026-10-22

## Contexto
KoeStream se ejecuta en Escritorio (**Windows** y **Linux**) y Móvil (**Android**). Mantener proyectos separados en Python/Tkinter y Kotlin/Compose en la v1 duplicaba la lógica de red, rompía la coherencia visual e impedía el soporte nativo en Linux.

## Decisión
Adoptar un **Monorepo Unificado en Flutter** (`lib/core/`, `lib/protocol/`, `lib/mobile/`, `lib/desktop/`) combinado con Kotlin nativo (`StreamingForegroundService.kt`) en Android y C++ FFI (`koestream_vcam.cpp`) en Escritorio.

## Consecuencias
- **Positivas**: 100% de reutilización del motor criptográfico X25519, serialización QR, descubrimiento triple en red e internacionalización extensible (`en`/`es`).
- **Positivas**: Compilación nativa para Windows y Linux bajo la estética unificada *"Minimal Technical Studio"*.

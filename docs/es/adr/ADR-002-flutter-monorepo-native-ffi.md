# ADR-002: Monorepo Unificado en Flutter con Módulos Nativos Kotlin y C++ FFI

- **Estado**: Sustituido por [ADR-005](ADR-005-rust-core-pqc-native-pipelines.md)
- **Fecha**: 2026-10-22

## Contexto
KoeStream apunta a Desktop (**Windows** y **Linux**) y Mobile (**Android**). Mantener bases de código separadas en Python/Tkinter y Kotlin/Compose generaba lógica de protocolo duplicada, estilos inconsistentes y falta de soporte Linux.

## Decisión
Adoptar un **Monorepo Unificado en Flutter** junto con Kotlin nativo (`StreamingForegroundService.kt`) en Android y C++ FFI (`koestream_vcam.cpp`) en Desktop.

## Evolución
El núcleo compartido de protocolos, descubrimiento y criptografía fue migrado posteriormente a un workspace Rust de 5 crates (`rust/crates/*`) conectado mediante `flutter_rust_bridge` v2 y rutas directas JNI/C-ABI. Ver [ADR-005](ADR-005-rust-core-pqc-native-pipelines.md).

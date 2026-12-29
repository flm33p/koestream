# ADR-002: Unified Flutter Monorepo with Native Kotlin & C++ FFI

- **Status**: Accepted
- **Date**: 2026-10-22

## Context
KoeStream targets Desktop (**Windows** and **Linux**) and Mobile (**Android**). Maintaining separate Python/Tkinter and Kotlin/Compose codebases in v1 led to duplicated protocol logic, inconsistent UI styling, and lack of Linux support.

## Decision
Adopt a **Single Unified Flutter Monorepo** (`lib/core/`, `lib/protocol/`, `lib/mobile/`, `lib/desktop/`) paired with native Kotlin (`StreamingForegroundService.kt`) on Android and C++ FFI (`koestream_vcam.cpp`) on Desktop.

## Consequences
- **Positive**: 100% code reuse for X25519 cryptography, QR payload serialization, triple network discovery, and extensible JSON localization (`en`/`es`).
- **Positive**: Native desktop compilation on both Windows and Linux with consistent "Minimal Technical Studio" aesthetics.

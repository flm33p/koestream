# ADR-002: Unified Flutter Monorepo with Native Kotlin & C++ FFI

- **Status**: Superseded by [ADR-005](ADR-005-rust-core-pqc-native-pipelines.md)
- **Date**: 2026-10-22

## Context
KoeStream targets Desktop (**Windows** and **Linux**) and Mobile (**Android**). Maintaining separate Python/Tkinter and Kotlin/Compose codebases led to duplicated protocol logic, inconsistent UI styling, and lack of Linux support.

## Decision
Adopt a **Single Unified Flutter Monorepo** paired with native Kotlin (`StreamingForegroundService.kt`) on Android and C++ FFI (`koestream_vcam.cpp`) on Desktop.

## Evolution
The shared protocol, discovery, and cryptography core was subsequently migrated into a 5-crate Rust workspace (`rust/crates/*`) bridged via `flutter_rust_bridge` v2 and direct JNI/C-ABI hot paths. See [ADR-005](ADR-005-rust-core-pqc-native-pipelines.md).

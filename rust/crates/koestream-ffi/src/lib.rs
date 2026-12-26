//! `koestream-ffi` — `flutter_rust_bridge` v2 API and Android JNI entrypoint crate.

mod frb_generated; /* AUTO INJECTED BY flutter_rust_bridge. This line may not be accurate, and you can change it according to your needs. */

pub mod api;
pub mod models;
pub mod runtime;

// Re-export Android JNI ingress entrypoints so `libkoestream_ffi.so` exposes them directly.
#[cfg(target_os = "android")]
pub use koestream_media::ingress::{
    Java_com_koestream_media_NativeMediaBridge_nativePushAudioPcm,
    Java_com_koestream_media_NativeMediaBridge_nativePushVideoNalu,
};

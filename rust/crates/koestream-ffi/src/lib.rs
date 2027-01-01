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

/// Configures Android app-private storage path and Keystore-protected wrapping key.
#[cfg(target_os = "android")]
#[no_mangle]
pub extern "system" fn Java_com_koestream_media_NativeMediaBridge_nativeConfigureStorage(
    mut env: jni::JNIEnv<'_>,
    _class: jni::objects::JClass<'_>,
    files_dir: jni::objects::JString<'_>,
    wrapping_key_hex: jni::objects::JString<'_>,
) -> jni::sys::jint {
    let dir_str: String = match env.get_string(&files_dir) {
        Ok(s) => s.into(),
        Err(_) => return -1,
    };
    let key_hex: String = match env.get_string(&wrapping_key_hex) {
        Ok(s) => s.into(),
        Err(_) => return -1,
    };
    let key_bytes = match hex::decode(key_hex.trim()) {
        Ok(b) if b.len() == 32 => {
            let mut arr = [0u8; 32];
            arr.copy_from_slice(&b);
            zeroize::Zeroizing::new(arr)
        }
        _ => return -1,
    };
    runtime::runtime().configure_android_storage(std::path::PathBuf::from(dir_str), key_bytes);
    0
}

/// Toggles confirm-before-receiving policy on the active file transfer receiver.
#[no_mangle]
pub extern "C" fn koestream_set_confirm_incoming(enabled: u8) {
    runtime::runtime().set_confirm_incoming_transfers(enabled != 0);
}

/// Accepts or rejects a pending incoming file transfer identified by its 64-bit hex ID.
#[no_mangle]
pub extern "C" fn koestream_respond_incoming_transfer(transfer_id_u64: u64, accept: u8) -> u8 {
    let id = format!("{transfer_id_u64:016x}");
    u8::from(runtime::runtime().respond_incoming_transfer(&id, accept != 0))
}

/// Selects the active audio output device index from `list_outputs()` (`-1` = auto virtual cable).
#[no_mangle]
pub extern "C" fn koestream_set_audio_output_index(idx: i32) {
    runtime::runtime().set_audio_output_index(idx);
}

/// Requests a paired remote server to reconfigure protocol/security/resolution
/// for an automated real-device benchmark step (`0` = ok, `-1` = error).
#[no_mangle]
pub extern "C" fn koestream_remote_configure_benchmark(
    ip_a: u8,
    ip_b: u8,
    ip_c: u8,
    ip_d: u8,
    port: u16,
    proto_idx: u8,
    sec_idx: u8,
    rtsp_tcp: u8,
    width: u32,
    height: u32,
    fps: u32,
    restore: u8,
) -> i32 {
    let ip = format!("{ip_a}.{ip_b}.{ip_c}.{ip_d}");
    let protocol = match proto_idx {
        0 => "webrtc",
        1 => "rtsp",
        2 => "srt",
        _ => "webrtc",
    }
    .to_string();
    let security_mode = if sec_idx == 1 { "pqc" } else { "open" }.to_string();
    let rtsp_transport = if rtsp_tcp != 0 { "tcp" } else { "udp" }.to_string();
    let req = koestream_transport::BenchmarkConfigRequest {
        protocol,
        security_mode,
        rtsp_transport,
        width,
        height,
        fps,
        restore: restore != 0,
    };
    match runtime::runtime().remote_configure_benchmark(&ip, port, req) {
        Ok(()) => 0,
        Err(_) => -1,
    }
}

/// Polls whether a remote benchmark step requested an Android capture resolution/FPS change.
/// Packs `(width << 32) | (height << 16) | fps` when pending, or returns `0` if none.
#[no_mangle]
pub extern "C" fn koestream_take_remote_capture_config() -> u64 {
    let Some((w, h, fps)) = runtime::runtime().take_pending_capture_config() else {
        return 0;
    };
    ((w as u64) << 32) | (((h & 0xFFFF) as u64) << 16) | ((fps & 0xFFFF) as u64)
}

/// Returns a packed 64-bit peer version & capability status for the active desktop connection.
/// `0` means no peer is connected.
#[no_mangle]
pub extern "C" fn koestream_get_peer_version_status() -> u64 {
    runtime::runtime().peer_version_status_packed()
}

use std::sync::{Arc, RwLock};

use crate::types::EncodedVideoFrame;

/// Sink receiving raw encoded video NALUs and 48 kHz PCM audio straight from native capture.
pub trait MediaIngressSink: Send + Sync {
    fn on_video_nalu(&self, frame: EncodedVideoFrame);
    fn on_audio_pcm(&self, pts_us: i64, sample_rate: u32, channels: u8, pcm: &[i16]);
}

static GLOBAL_SINK: RwLock<Option<Arc<dyn MediaIngressSink>>> = RwLock::new(None);

/// Registers the global native media ingress sink (called by `koestream-transport` / `koestream-ffi`).
pub fn set_media_ingress_sink(sink: Arc<dyn MediaIngressSink>) {
    if let Ok(mut guard) = GLOBAL_SINK.write() {
        *guard = Some(sink);
    }
}

/// Clears the global native media ingress sink.
pub fn clear_media_ingress_sink() {
    if let Ok(mut guard) = GLOBAL_SINK.write() {
        *guard = None;
    }
}

/// Dispatches an encoded video frame directly to the registered sink, if any.
pub fn dispatch_video_nalu(frame: EncodedVideoFrame) {
    if let Ok(guard) = GLOBAL_SINK.read() {
        if let Some(sink) = guard.as_ref() {
            sink.on_video_nalu(frame);
        }
    }
}

/// Dispatches captured 48 kHz PCM audio samples directly to the registered sink, if any.
pub fn dispatch_audio_pcm(pts_us: i64, sample_rate: u32, channels: u8, pcm: &[i16]) {
    if let Ok(guard) = GLOBAL_SINK.read() {
        if let Some(sink) = guard.as_ref() {
            sink.on_audio_pcm(pts_us, sample_rate, channels, pcm);
        }
    }
}

#[cfg(target_os = "android")]
#[allow(unsafe_code)]
#[no_mangle]
pub extern "system" fn Java_com_koestream_media_NativeMediaBridge_nativePushVideoNalu(
    env: jni::JNIEnv<'_>,
    _class: jni::objects::JClass<'_>,
    buffer: jni::objects::JByteBuffer<'_>,
    len: jni::sys::jint,
    pts_us: jni::sys::jlong,
    is_keyframe: jni::sys::jboolean,
    codec_id: jni::sys::jint,
    width: jni::sys::jint,
    height: jni::sys::jint,
) {
    if len <= 0 {
        return;
    }
    let Ok(ptr) = env.get_direct_buffer_address(&buffer) else {
        return;
    };
    let Ok(cap) = env.get_direct_buffer_capacity(&buffer) else {
        return;
    };
    let n = (len as usize).min(cap);
    // SAFETY: Android's NativeMediaBridge supplies a valid direct ByteBuffer with `cap` bytes.
    let bytes = unsafe { std::slice::from_raw_parts(ptr, n) };
    let Ok(codec) = crate::types::VideoCodec::from_id(codec_id) else {
        return;
    };

    dispatch_video_nalu(EncodedVideoFrame {
        codec,
        is_keyframe: is_keyframe != 0,
        pts_us,
        width: width.max(0) as u32,
        height: height.max(0) as u32,
        data: bytes.to_vec(),
    });
}

#[cfg(target_os = "android")]
#[allow(unsafe_code)]
#[no_mangle]
pub extern "system" fn Java_com_koestream_media_NativeMediaBridge_nativePushAudioPcm(
    env: jni::JNIEnv<'_>,
    _class: jni::objects::JClass<'_>,
    buffer: jni::objects::JByteBuffer<'_>,
    len: jni::sys::jint,
    pts_us: jni::sys::jlong,
    sample_rate: jni::sys::jint,
    channels: jni::sys::jint,
) {
    if len <= 1 {
        return;
    }
    let Ok(ptr) = env.get_direct_buffer_address(&buffer) else {
        return;
    };
    let Ok(cap) = env.get_direct_buffer_capacity(&buffer) else {
        return;
    };
    let n = (len as usize).min(cap);
    // SAFETY: Android's NativeMediaBridge supplies a valid direct ByteBuffer with `cap` bytes.
    let bytes = unsafe { std::slice::from_raw_parts(ptr, n) };
    let pcm = crate::audio::le_bytes_to_pcm_i16(bytes);
    dispatch_audio_pcm(
        pts_us,
        sample_rate.max(8_000) as u32,
        channels.clamp(1, 2) as u8,
        &pcm,
    );
}

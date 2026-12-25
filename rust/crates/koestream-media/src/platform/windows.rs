#![allow(unsafe_code)]

use std::ffi::{c_char, c_double, c_int, CString};
use std::sync::Arc;

use crate::error::MediaError;
use crate::platform::{
    AudioOutputDevice, AudioOutputSink, VideoDecoderSink, VirtualCameraBackend, VirtualCameraSink,
};
use crate::preview::PreviewRingBuffer;
use crate::types::{Rotation, VideoCodec};

extern "C" {
    fn koestream_vdec_init(codec_id: c_int, width: c_int, height: c_int, fps: c_int) -> c_int;
    fn koestream_vdec_is_codec_supported(codec_id: c_int) -> c_int;
    fn koestream_vdec_set_rotation(quarter_turns: c_int);
    fn koestream_vdec_set_mirror(mirror_horizontal: c_int);
    fn koestream_vdec_decode_nalu(
        nalu_bytes: *const u8,
        nalu_len: c_int,
        timestamp_us: i64,
        push_to_vcam: c_int,
    ) -> c_int;
    fn koestream_vdec_get_rgba_frame(out_width: *mut c_int, out_height: *mut c_int) -> *const u8;
    fn koestream_vdec_close();

    fn koestream_vcam_open(width: c_int, height: c_int, fps: c_int, backend_type: c_int) -> c_int;
    fn koestream_vcam_push_frame_channels(
        pixel_data: *const u8,
        src_w: c_int,
        src_h: c_int,
        channels: c_int,
    ) -> c_int;
    fn koestream_vcam_close();

    fn koestream_audio_list_outputs(out_json: *mut c_char, max_len: c_int) -> c_int;
    fn koestream_audio_open_output(
        device_id: *const c_char,
        sample_rate: c_int,
        channels: c_int,
    ) -> c_int;
    fn koestream_audio_push_pcm(
        pcm_samples: *const i16,
        sample_count: c_int,
        volume_gain: c_double,
    ) -> c_double;
    fn koestream_audio_close_output();
}

/// Safe wrapper over Windows Media Foundation (`koestream_video_decoder.cpp`).
pub struct WindowsVideoDecoder {
    preview: Option<Arc<PreviewRingBuffer>>,
}

impl Default for WindowsVideoDecoder {
    fn default() -> Self {
        Self::new(None)
    }
}

impl WindowsVideoDecoder {
    pub fn new(preview: Option<Arc<PreviewRingBuffer>>) -> Self {
        Self { preview }
    }

    pub fn is_codec_supported(codec: VideoCodec) -> bool {
        // SAFETY: `koestream_vdec_is_codec_supported` is thread-safe (std::mutex) and takes a scalar.
        unsafe { koestream_vdec_is_codec_supported(codec as c_int) != 0 }
    }
}

impl VideoDecoderSink for WindowsVideoDecoder {
    fn init(
        &mut self,
        codec: VideoCodec,
        width: u32,
        height: u32,
        fps: u32,
    ) -> Result<(), MediaError> {
        // SAFETY: C++ implementation guards state with `std::mutex`.
        let rc = unsafe {
            koestream_vdec_init(
                codec as c_int,
                width as c_int,
                height as c_int,
                fps as c_int,
            )
        };
        if rc == 0 {
            Ok(())
        } else {
            Err(MediaError::DecoderError(format!(
                "koestream_vdec_init failed with code {rc}"
            )))
        }
    }

    fn set_rotation(&mut self, rotation: Rotation) {
        // SAFETY: scalar argument guarded by `std::mutex` in C++.
        unsafe { koestream_vdec_set_rotation(rotation as c_int) };
    }

    fn set_mirror(&mut self, mirror: bool) {
        // SAFETY: scalar argument guarded by `std::mutex` in C++.
        unsafe { koestream_vdec_set_mirror(i32::from(mirror)) };
    }

    fn decode_nalu(
        &mut self,
        data: &[u8],
        pts_us: i64,
        push_to_vcam: bool,
    ) -> Result<usize, MediaError> {
        if data.is_empty() {
            return Ok(0);
        }
        // SAFETY: `data` is valid for `data.len()` bytes during this synchronous call.
        let count = unsafe {
            koestream_vdec_decode_nalu(
                data.as_ptr(),
                data.len() as c_int,
                pts_us,
                i32::from(push_to_vcam),
            )
        };
        if count < 0 {
            return Err(MediaError::DecoderError(format!(
                "koestream_vdec_decode_nalu failed with code {count}"
            )));
        }

        if count > 0 {
            if let Some(preview) = &self.preview {
                if preview.is_enabled() {
                    let mut w: c_int = 0;
                    let mut h: c_int = 0;
                    // SAFETY: output pointers are valid stack locals; returned pointer is read immediately.
                    let ptr = unsafe { koestream_vdec_get_rgba_frame(&mut w, &mut h) };
                    if !ptr.is_null() && w > 0 && h > 0 {
                        let byte_len = (w as usize) * (h as usize) * 4;
                        // SAFETY: `koestream_vdec_get_rgba_frame` guarantees `w * h * 4` valid bytes.
                        let rgba = unsafe { std::slice::from_raw_parts(ptr, byte_len) };
                        preview.publish_rgba(rgba, w as u32, h as u32, pts_us);
                    }
                }
            }
        }

        Ok(count as usize)
    }

    fn close(&mut self) {
        // SAFETY: guarded by `std::mutex` in C++.
        unsafe { koestream_vdec_close() };
    }
}

/// Safe wrapper over Windows DirectShow / OBS shared-memory virtual camera (`koestream_vcam.cpp`).
#[derive(Debug, Default)]
pub struct WindowsVirtualCamera;

impl VirtualCameraSink for WindowsVirtualCamera {
    fn open(
        &mut self,
        width: u32,
        height: u32,
        fps: u32,
        backend: VirtualCameraBackend,
    ) -> Result<(), MediaError> {
        let rc = unsafe {
            koestream_vcam_open(
                width as c_int,
                height as c_int,
                fps as c_int,
                backend as c_int,
            )
        };
        if rc == 0 {
            Ok(())
        } else {
            Err(MediaError::DeviceError(format!(
                "koestream_vcam_open failed with code {rc}"
            )))
        }
    }

    fn push_rgba(&mut self, rgba: &[u8], width: u32, height: u32) -> Result<(), MediaError> {
        let needed = (width * height * 4) as usize;
        if rgba.len() < needed {
            return Err(MediaError::BufferTooSmall {
                expected: needed,
                actual: rgba.len(),
            });
        }
        // SAFETY: `rgba` contains at least `width * height * 4` valid bytes.
        let rc = unsafe {
            koestream_vcam_push_frame_channels(rgba.as_ptr(), width as c_int, height as c_int, 4)
        };
        if rc == 0 {
            Ok(())
        } else {
            Err(MediaError::DeviceError(format!(
                "koestream_vcam_push_frame_channels failed with code {rc}"
            )))
        }
    }

    fn close(&mut self) {
        // SAFETY: guarded by `std::mutex` in C++.
        unsafe { koestream_vcam_close() };
    }
}

/// Safe wrapper over Windows WASAPI audio output (`koestream_audio.cpp`).
#[derive(Debug, Default)]
pub struct WindowsAudioOutput;

impl WindowsAudioOutput {
    pub fn list_outputs() -> Result<Vec<AudioOutputDevice>, MediaError> {
        let mut buf = vec![0u8; 16 * 1024];
        // SAFETY: `buf` has capacity `buf.len()` bytes and is writable.
        let written = unsafe {
            koestream_audio_list_outputs(buf.as_mut_ptr().cast::<c_char>(), buf.len() as c_int)
        };
        if written <= 0 {
            return Ok(Vec::new());
        }
        let n = (written as usize).min(buf.len());
        let json_str = std::str::from_utf8(&buf[..n])
            .map_err(|e| MediaError::DeviceError(format!("invalid UTF-8 device list: {e}")))?;
        serde_json::from_str(json_str)
            .map_err(|e| MediaError::DeviceError(format!("invalid JSON device list: {e}")))
    }
}

impl AudioOutputSink for WindowsAudioOutput {
    fn open(&mut self, device_id: &str, sample_rate: u32, channels: u8) -> Result<(), MediaError> {
        let c_id = CString::new(device_id)
            .map_err(|_| MediaError::DeviceError("device_id contains NUL byte".into()))?;
        // SAFETY: `c_id` is NUL-terminated and outlives this call.
        let rc = unsafe {
            koestream_audio_open_output(c_id.as_ptr(), sample_rate as c_int, channels as c_int)
        };
        if rc == 0 {
            Ok(())
        } else {
            Err(MediaError::DeviceError(format!(
                "koestream_audio_open_output failed with code {rc}"
            )))
        }
    }

    fn push_pcm(&mut self, samples: &[i16], gain: f64) -> f32 {
        if samples.is_empty() {
            return 0.0;
        }
        // SAFETY: `samples` is valid for `samples.len()` `i16` elements during this call.
        let vu = unsafe {
            koestream_audio_push_pcm(samples.as_ptr(), samples.len() as c_int, gain as c_double)
        };
        vu as f32
    }

    fn close(&mut self) {
        // SAFETY: guarded by `std::mutex` in C++.
        unsafe { koestream_audio_close_output() };
    }
}

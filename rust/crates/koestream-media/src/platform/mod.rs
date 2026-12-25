use serde::{Deserialize, Serialize};

use crate::error::MediaError;
use crate::types::{Rotation, VideoCodec};

#[cfg(target_os = "linux")]
pub mod linux;
#[cfg(target_os = "windows")]
pub mod windows;

/// Audio output device descriptor returned by OS backends.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AudioOutputDevice {
    pub id: String,
    pub name: String,
}

/// Virtual camera backend selection.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[repr(i32)]
pub enum VirtualCameraBackend {
    ObsSharedMemory = 1,
    DirectShowFilter = 2,
    V4l2Loopback = 3,
}

/// Native video decoder interface.
pub trait VideoDecoderSink: Send {
    fn init(
        &mut self,
        codec: VideoCodec,
        width: u32,
        height: u32,
        fps: u32,
    ) -> Result<(), MediaError>;
    fn set_rotation(&mut self, rotation: Rotation);
    fn set_mirror(&mut self, mirror: bool);
    fn decode_nalu(
        &mut self,
        data: &[u8],
        pts_us: i64,
        push_to_vcam: bool,
    ) -> Result<usize, MediaError>;
    fn close(&mut self);
}

/// Native virtual camera sink interface.
pub trait VirtualCameraSink: Send {
    fn open(
        &mut self,
        width: u32,
        height: u32,
        fps: u32,
        backend: VirtualCameraBackend,
    ) -> Result<(), MediaError>;
    fn push_rgba(&mut self, rgba: &[u8], width: u32, height: u32) -> Result<(), MediaError>;
    fn close(&mut self);
}

/// Native audio output sink interface.
pub trait AudioOutputSink: Send {
    fn open(&mut self, device_id: &str, sample_rate: u32, channels: u8) -> Result<(), MediaError>;
    fn push_pcm(&mut self, samples: &[i16], gain: f64) -> f32;
    fn close(&mut self);
}

/// Headless no-op media sinks for unit tests and benchmarks.
#[derive(Debug, Default)]
pub struct NullMediaSinks;

impl VideoDecoderSink for NullMediaSinks {
    fn init(
        &mut self,
        _codec: VideoCodec,
        _width: u32,
        _height: u32,
        _fps: u32,
    ) -> Result<(), MediaError> {
        Ok(())
    }
    fn set_rotation(&mut self, _rotation: Rotation) {}
    fn set_mirror(&mut self, _mirror: bool) {}
    fn decode_nalu(
        &mut self,
        _data: &[u8],
        _pts_us: i64,
        _push_to_vcam: bool,
    ) -> Result<usize, MediaError> {
        Ok(0)
    }
    fn close(&mut self) {}
}

impl VirtualCameraSink for NullMediaSinks {
    fn open(
        &mut self,
        _width: u32,
        _height: u32,
        _fps: u32,
        _backend: VirtualCameraBackend,
    ) -> Result<(), MediaError> {
        Ok(())
    }
    fn push_rgba(&mut self, _rgba: &[u8], _width: u32, _height: u32) -> Result<(), MediaError> {
        Ok(())
    }
    fn close(&mut self) {}
}

impl AudioOutputSink for NullMediaSinks {
    fn open(
        &mut self,
        _device_id: &str,
        _sample_rate: u32,
        _channels: u8,
    ) -> Result<(), MediaError> {
        Ok(())
    }
    fn push_pcm(&mut self, samples: &[i16], _gain: f64) -> f32 {
        crate::audio::compute_vu_rms(samples)
    }
    fn close(&mut self) {}
}

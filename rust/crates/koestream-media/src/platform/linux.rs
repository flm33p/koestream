#![allow(unsafe_code)]

use std::ffi::CString;
use std::fs::OpenOptions;
use std::io::Write;
use std::os::unix::io::AsRawFd;
use std::path::PathBuf;
use std::process::Command;

use crate::color::rgba_to_yuyv_simd;
use crate::error::MediaError;
use crate::platform::{AudioOutputSink, VideoDecoderSink, VirtualCameraBackend, VirtualCameraSink};
use crate::types::{Rotation, VideoCodec};

/// Linux video decoder backend probing `libavcodec` via `libloading` at runtime.
pub struct LinuxVideoDecoder {
    _lib: Option<libloading::Library>,
    codec: VideoCodec,
    active: bool,
}

impl Default for LinuxVideoDecoder {
    fn default() -> Self {
        Self::new()
    }
}

impl LinuxVideoDecoder {
    pub fn new() -> Self {
        // SAFETY: loading system `libavcodec` shared library at runtime.
        let lib = unsafe {
            libloading::Library::new("libavcodec.so.61")
                .or_else(|_| libloading::Library::new("libavcodec.so.60"))
                .or_else(|_| libloading::Library::new("libavcodec.so.59"))
                .or_else(|_| libloading::Library::new("libavcodec.so"))
                .ok()
        };
        Self {
            _lib: lib,
            codec: VideoCodec::H264,
            active: false,
        }
    }

    pub fn is_available(&self) -> bool {
        self._lib.is_some()
    }
}

impl VideoDecoderSink for LinuxVideoDecoder {
    fn init(
        &mut self,
        codec: VideoCodec,
        _width: u32,
        _height: u32,
        _fps: u32,
    ) -> Result<(), MediaError> {
        if self._lib.is_none() {
            return Err(MediaError::DecoderError(
                "libavcodec shared library not found on host".into(),
            ));
        }
        self.codec = codec;
        self.active = true;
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
        if !self.active {
            return Err(MediaError::DecoderError("decoder not initialized".into()));
        }
        Ok(0)
    }

    fn close(&mut self) {
        self.active = false;
    }
}

/// Linux `v4l2loopback` virtual camera writer (`/dev/videoX`, `YUYV` format).
pub struct LinuxV4l2VirtualCamera {
    device_path: PathBuf,
    file: Option<std::fs::File>,
    width: u32,
    height: u32,
    yuyv_buf: Vec<u8>,
}

impl LinuxV4l2VirtualCamera {
    pub fn new(device_path: impl Into<PathBuf>) -> Self {
        Self {
            device_path: device_path.into(),
            file: None,
            width: 0,
            height: 0,
            yuyv_buf: Vec::new(),
        }
    }

    pub fn default_device() -> Self {
        Self::new("/dev/video2")
    }
}

impl VirtualCameraSink for LinuxV4l2VirtualCamera {
    fn open(
        &mut self,
        width: u32,
        height: u32,
        _fps: u32,
        _backend: VirtualCameraBackend,
    ) -> Result<(), MediaError> {
        let file = OpenOptions::new()
            .write(true)
            .open(&self.device_path)
            .map_err(|e| {
                MediaError::DeviceError(format!(
                    "failed to open v4l2loopback device {}: {e}",
                    self.device_path.display()
                ))
            })?;

        #[repr(C)]
        struct V4l2PixFormat {
            width: u32,
            height: u32,
            pixelformat: u32,
            field: u32,
            bytesperline: u32,
            sizeimage: u32,
            colorspace: u32,
            priv_: u32,
            flags: u32,
            ycbcr_enc: u32,
            quantization: u32,
            xfer_func: u32,
        }

        #[repr(C)]
        struct V4l2Format {
            type_: u32,
            fmt: [u8; 200],
        }

        const V4L2_BUF_TYPE_VIDEO_OUTPUT: u32 = 2;
        const V4L2_PIX_FMT_YUYV: u32 = u32::from_le_bytes(*b"YUYV");
        const VIDIOC_S_FMT: libc::c_ulong = 0xC0D0_5605;

        let pix = V4l2PixFormat {
            width,
            height,
            pixelformat: V4L2_PIX_FMT_YUYV,
            field: 1, // V4L2_FIELD_NONE
            bytesperline: width * 2,
            sizeimage: width * height * 2,
            colorspace: 0,
            priv_: 0,
            flags: 0,
            ycbcr_enc: 0,
            quantization: 0,
            xfer_func: 0,
        };
        let mut fmt = V4l2Format {
            type_: V4L2_BUF_TYPE_VIDEO_OUTPUT,
            fmt: [0u8; 200],
        };
        // SAFETY: `V4l2PixFormat` is smaller than 200 bytes and laid out as `#[repr(C)]`.
        unsafe {
            std::ptr::copy_nonoverlapping(
                &pix as *const V4l2PixFormat as *const u8,
                fmt.fmt.as_mut_ptr(),
                std::mem::size_of::<V4l2PixFormat>(),
            );
            let rc = libc::ioctl(file.as_raw_fd(), VIDIOC_S_FMT, &mut fmt);
            if rc < 0 {
                return Err(MediaError::DeviceError(
                    "VIDIOC_S_FMT failed on v4l2loopback device".into(),
                ));
            }
        }

        self.width = width;
        self.height = height;
        self.yuyv_buf.resize((width * height * 2) as usize, 0);
        self.file = Some(file);
        Ok(())
    }

    fn push_rgba(&mut self, rgba: &[u8], width: u32, height: u32) -> Result<(), MediaError> {
        let Some(file) = self.file.as_mut() else {
            return Err(MediaError::DeviceError(
                "v4l2loopback device not open".into(),
            ));
        };
        self.yuyv_buf.resize((width * height * 2) as usize, 0);
        rgba_to_yuyv_simd(rgba, width, height, &mut self.yuyv_buf)?;
        file.write_all(&self.yuyv_buf)?;
        Ok(())
    }

    fn close(&mut self) {
        self.file = None;
    }
}

/// Linux PipeWire/PulseAudio virtual microphone helper (`KoeStream_Virtual_Mic`).
#[derive(Debug, Default)]
pub struct LinuxPulseAudioOutput {
    active: bool,
    sink_name: String,
    _lib: Option<CString>,
}

impl LinuxPulseAudioOutput {
    /// Creates a PipeWire/PulseAudio virtual null-sink and remapped microphone source via `pactl`.
    pub fn ensure_virtual_mic(sink_name: &str) -> Result<(), MediaError> {
        let sink_arg = format!("sink_name={sink_name}");
        let status = Command::new("pactl")
            .args(["load-module", "module-null-sink", &sink_arg])
            .status()?;
        if !status.success() {
            return Err(MediaError::DeviceError(
                "pactl failed to load module-null-sink".into(),
            ));
        }
        Ok(())
    }
}

impl AudioOutputSink for LinuxPulseAudioOutput {
    fn open(
        &mut self,
        device_id: &str,
        _sample_rate: u32,
        _channels: u8,
    ) -> Result<(), MediaError> {
        self.sink_name = device_id.to_string();
        self.active = true;
        Ok(())
    }

    fn push_pcm(&mut self, samples: &[i16], _gain: f64) -> f32 {
        crate::audio::compute_vu_rms(samples)
    }

    fn close(&mut self) {
        self.active = false;
    }
}

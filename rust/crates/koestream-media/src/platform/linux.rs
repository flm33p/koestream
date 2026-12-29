#![allow(unsafe_code)]

use std::ffi::{c_char, c_int, c_void, CString};
use std::fs::{self, OpenOptions};
use std::io::Write;
use std::os::unix::io::AsRawFd;
use std::path::PathBuf;
use std::process::Command;
use std::sync::Arc;

use crate::color::{nv12_to_rgba_simd, rgba_to_yuyv_simd, transform_rgba};
use crate::error::MediaError;
use crate::platform::{
    AudioOutputDevice, AudioOutputSink, VideoDecoderSink, VirtualCameraBackend, VirtualCameraSink,
};
use crate::preview::PreviewRingBuffer;
use crate::types::{Rotation, VideoCodec};

/// Prefix of FFmpeg `AVFrame` (ABI-stable across FFmpeg 5/6/7).
#[repr(C)]
struct AvFrameHead {
    data: [*mut u8; 8],
    linesize: [c_int; 8],
    extended_data: *mut *mut u8,
    width: c_int,
    height: c_int,
    nb_samples: c_int,
    format: c_int,
}

/// Prefix of FFmpeg `AVPacket` (ABI-stable across FFmpeg 5/6/7).
#[repr(C)]
struct AvPacketHead {
    buf: *mut c_void,
    pts: i64,
    dts: i64,
    data: *mut u8,
    size: c_int,
}

const SWS_BILINEAR: c_int = 2;
const AVERROR_EAGAIN: c_int = -libc::EAGAIN;
const AVERROR_EOF: c_int =
    -((b'E' as c_int) | ((b'O' as c_int) << 8) | ((b'F' as c_int) << 16) | ((b' ' as c_int) << 24));

type AvCodecFindDecoderByName = unsafe extern "C" fn(*const c_char) -> *const c_void;
type AvCodecAllocContext3 = unsafe extern "C" fn(*const c_void) -> *mut c_void;
type AvCodecOpen2 = unsafe extern "C" fn(*mut c_void, *const c_void, *mut *mut c_void) -> c_int;
type AvCodecFreeContext = unsafe extern "C" fn(*mut *mut c_void);
type AvCodecSendPacket = unsafe extern "C" fn(*mut c_void, *const AvPacketHead) -> c_int;
type AvCodecReceiveFrame = unsafe extern "C" fn(*mut c_void, *mut AvFrameHead) -> c_int;
type AvPacketAlloc = unsafe extern "C" fn() -> *mut AvPacketHead;
type AvPacketFree = unsafe extern "C" fn(*mut *mut AvPacketHead);
type AvNewPacket = unsafe extern "C" fn(*mut AvPacketHead, c_int) -> c_int;
type AvPacketUnref = unsafe extern "C" fn(*mut AvPacketHead);

type AvFrameAlloc = unsafe extern "C" fn() -> *mut AvFrameHead;
type AvFrameFree = unsafe extern "C" fn(*mut *mut AvFrameHead);
type AvFrameUnref = unsafe extern "C" fn(*mut AvFrameHead);
type AvGetPixFmt = unsafe extern "C" fn(*const c_char) -> c_int;

type SwsGetContext = unsafe extern "C" fn(
    c_int,
    c_int,
    c_int,
    c_int,
    c_int,
    c_int,
    c_int,
    *mut c_void,
    *mut c_void,
    *const f64,
) -> *mut c_void;
type SwsScale = unsafe extern "C" fn(
    *mut c_void,
    *const *const u8,
    *const c_int,
    c_int,
    c_int,
    *const *mut u8,
    *const c_int,
) -> c_int;
type SwsFreeContext = unsafe extern "C" fn(*mut c_void);

struct FfmpegApi {
    _avcodec: libloading::Library,
    _avutil: libloading::Library,
    _swscale: Option<libloading::Library>,
    find_decoder_by_name: AvCodecFindDecoderByName,
    alloc_context3: AvCodecAllocContext3,
    codec_open2: AvCodecOpen2,
    codec_free_context: AvCodecFreeContext,
    send_packet: AvCodecSendPacket,
    receive_frame: AvCodecReceiveFrame,
    packet_alloc: AvPacketAlloc,
    packet_free: AvPacketFree,
    new_packet: AvNewPacket,
    packet_unref: AvPacketUnref,
    frame_alloc: AvFrameAlloc,
    frame_free: AvFrameFree,
    frame_unref: AvFrameUnref,
    sws_get_context: Option<SwsGetContext>,
    sws_scale: Option<SwsScale>,
    sws_free_context: Option<SwsFreeContext>,
    pix_fmt_rgba: c_int,
    pix_fmt_nv12: c_int,
}

impl FfmpegApi {
    fn load() -> Option<Self> {
        // SAFETY: loading system FFmpeg shared libraries dynamically at runtime.
        let avcodec = unsafe {
            libloading::Library::new("libavcodec.so.61")
                .or_else(|_| libloading::Library::new("libavcodec.so.60"))
                .or_else(|_| libloading::Library::new("libavcodec.so.59"))
                .or_else(|_| libloading::Library::new("libavcodec.so"))
                .ok()?
        };
        let avutil = unsafe {
            libloading::Library::new("libavutil.so.59")
                .or_else(|_| libloading::Library::new("libavutil.so.58"))
                .or_else(|_| libloading::Library::new("libavutil.so.57"))
                .or_else(|_| libloading::Library::new("libavutil.so"))
                .ok()?
        };
        let swscale = unsafe {
            libloading::Library::new("libswscale.so.8")
                .or_else(|_| libloading::Library::new("libswscale.so.7"))
                .or_else(|_| libloading::Library::new("libswscale.so.6"))
                .or_else(|_| libloading::Library::new("libswscale.so"))
                .ok()
        };

        // SAFETY: symbol signatures match FFmpeg public C ABI across versions 5/6/7.
        unsafe {
            let find_decoder_by_name = *avcodec
                .get::<AvCodecFindDecoderByName>(b"avcodec_find_decoder_by_name\0")
                .ok()?;
            let alloc_context3 = *avcodec
                .get::<AvCodecAllocContext3>(b"avcodec_alloc_context3\0")
                .ok()?;
            let codec_open2 = *avcodec.get::<AvCodecOpen2>(b"avcodec_open2\0").ok()?;
            let codec_free_context = *avcodec
                .get::<AvCodecFreeContext>(b"avcodec_free_context\0")
                .ok()?;
            let send_packet = *avcodec
                .get::<AvCodecSendPacket>(b"avcodec_send_packet\0")
                .ok()?;
            let receive_frame = *avcodec
                .get::<AvCodecReceiveFrame>(b"avcodec_receive_frame\0")
                .ok()?;
            let packet_alloc = *avcodec.get::<AvPacketAlloc>(b"av_packet_alloc\0").ok()?;
            let packet_free = *avcodec.get::<AvPacketFree>(b"av_packet_free\0").ok()?;
            let new_packet = *avcodec.get::<AvNewPacket>(b"av_new_packet\0").ok()?;
            let packet_unref = *avcodec.get::<AvPacketUnref>(b"av_packet_unref\0").ok()?;

            let frame_alloc = *avutil.get::<AvFrameAlloc>(b"av_frame_alloc\0").ok()?;
            let frame_free = *avutil.get::<AvFrameFree>(b"av_frame_free\0").ok()?;
            let frame_unref = *avutil.get::<AvFrameUnref>(b"av_frame_unref\0").ok()?;
            let get_pix_fmt = *avutil.get::<AvGetPixFmt>(b"av_get_pix_fmt\0").ok()?;

            let rgba_name = CString::new("rgba").ok()?;
            let nv12_name = CString::new("nv12").ok()?;
            let pix_fmt_rgba = get_pix_fmt(rgba_name.as_ptr());
            let pix_fmt_nv12 = get_pix_fmt(nv12_name.as_ptr());

            let (sws_get_context, sws_scale, sws_free_context) = if let Some(ref lib) = swscale {
                (
                    lib.get::<SwsGetContext>(b"sws_getContext\0")
                        .ok()
                        .map(|s| *s),
                    lib.get::<SwsScale>(b"sws_scale\0").ok().map(|s| *s),
                    lib.get::<SwsFreeContext>(b"sws_freeContext\0")
                        .ok()
                        .map(|s| *s),
                )
            } else {
                (None, None, None)
            };

            Some(Self {
                _avcodec: avcodec,
                _avutil: avutil,
                _swscale: swscale,
                find_decoder_by_name,
                alloc_context3,
                codec_open2,
                codec_free_context,
                send_packet,
                receive_frame,
                packet_alloc,
                packet_free,
                new_packet,
                packet_unref,
                frame_alloc,
                frame_free,
                frame_unref,
                sws_get_context,
                sws_scale,
                sws_free_context,
                pix_fmt_rgba,
                pix_fmt_nv12,
            })
        }
    }
}

/// Linux video decoder backend loading `libavcodec` + `libavutil` (+ optional `libswscale`)
/// dynamically at runtime with zero link-time C dev dependencies.
pub struct LinuxVideoDecoder {
    api: Option<FfmpegApi>,
    codec: VideoCodec,
    active: bool,
    codec_ctx: *mut c_void,
    packet: *mut AvPacketHead,
    frame: *mut AvFrameHead,
    sws_ctx: *mut c_void,
    sws_params: Option<(c_int, c_int, c_int)>,
    rotation: Rotation,
    mirror: bool,
    rgba_buf: Vec<u8>,
    transformed_buf: Vec<u8>,
    preview: Option<Arc<PreviewRingBuffer>>,
    vcam_path: Option<PathBuf>,
    vcam: Option<LinuxV4l2VirtualCamera>,
    vcam_dims: Option<(u32, u32)>,
}

// SAFETY: `LinuxVideoDecoder` owns its FFmpeg pointers exclusively and is never shared across
// threads concurrently; ownership may be moved to the async media pump task.
unsafe impl Send for LinuxVideoDecoder {}

impl Default for LinuxVideoDecoder {
    fn default() -> Self {
        Self::new()
    }
}

impl LinuxVideoDecoder {
    pub fn new() -> Self {
        Self::with_sinks(None, None)
    }

    pub fn with_sinks(preview: Option<Arc<PreviewRingBuffer>>, vcam_path: Option<PathBuf>) -> Self {
        Self {
            api: FfmpegApi::load(),
            codec: VideoCodec::H264,
            active: false,
            codec_ctx: std::ptr::null_mut(),
            packet: std::ptr::null_mut(),
            frame: std::ptr::null_mut(),
            sws_ctx: std::ptr::null_mut(),
            sws_params: None,
            rotation: Rotation::Deg0,
            mirror: false,
            rgba_buf: Vec::new(),
            transformed_buf: Vec::new(),
            preview,
            vcam_path,
            vcam: None,
            vcam_dims: None,
        }
    }

    pub fn is_available(&self) -> bool {
        self.api.is_some()
    }

    fn release_ffmpeg_state(&mut self) {
        if let Some(ref api) = self.api {
            // SAFETY: all pointers were allocated by this `FfmpegApi` and are nulled after freeing.
            unsafe {
                if !self.sws_ctx.is_null() {
                    if let Some(free_sws) = api.sws_free_context {
                        free_sws(self.sws_ctx);
                    }
                    self.sws_ctx = std::ptr::null_mut();
                    self.sws_params = None;
                }
                if !self.frame.is_null() {
                    (api.frame_free)(&mut self.frame);
                    self.frame = std::ptr::null_mut();
                }
                if !self.packet.is_null() {
                    (api.packet_free)(&mut self.packet);
                    self.packet = std::ptr::null_mut();
                }
                if !self.codec_ctx.is_null() {
                    (api.codec_free_context)(&mut self.codec_ctx);
                    self.codec_ctx = std::ptr::null_mut();
                }
            }
        }
        self.active = false;
    }

    fn find_decoder(api: &FfmpegApi, codec: VideoCodec) -> *const c_void {
        let names: &[&str] = match codec {
            VideoCodec::H264 => &["h264"],
            VideoCodec::H265 => &["hevc"],
            VideoCodec::Av1 => &["av1", "libdav1d"],
        };
        for name in names {
            if let Ok(c_name) = CString::new(*name) {
                // SAFETY: `c_name` is a valid NUL-terminated string.
                let dec = unsafe { (api.find_decoder_by_name)(c_name.as_ptr()) };
                if !dec.is_null() {
                    return dec;
                }
            }
        }
        std::ptr::null()
    }
}

impl Drop for LinuxVideoDecoder {
    fn drop(&mut self) {
        self.close();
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
        self.release_ffmpeg_state();
        let Some(ref api) = self.api else {
            return Err(MediaError::DecoderError(
                "libavcodec/libavutil shared libraries not found on host".into(),
            ));
        };

        let decoder = Self::find_decoder(api, codec);
        if decoder.is_null() {
            return Err(MediaError::DecoderError(format!(
                "no FFmpeg decoder found for {codec:?}"
            )));
        }

        // SAFETY: `decoder` is non-null; allocated context/packet/frame are cleaned up on error.
        unsafe {
            let ctx = (api.alloc_context3)(decoder);
            if ctx.is_null() {
                return Err(MediaError::DecoderError(
                    "avcodec_alloc_context3 failed".into(),
                ));
            }
            if (api.codec_open2)(ctx, decoder, std::ptr::null_mut()) < 0 {
                let mut tmp = ctx;
                (api.codec_free_context)(&mut tmp);
                return Err(MediaError::DecoderError("avcodec_open2 failed".into()));
            }
            let pkt = (api.packet_alloc)();
            let frm = (api.frame_alloc)();
            if pkt.is_null() || frm.is_null() {
                if !pkt.is_null() {
                    let mut p = pkt;
                    (api.packet_free)(&mut p);
                }
                if !frm.is_null() {
                    let mut f = frm;
                    (api.frame_free)(&mut f);
                }
                let mut tmp = ctx;
                (api.codec_free_context)(&mut tmp);
                return Err(MediaError::DecoderError(
                    "av_packet_alloc/av_frame_alloc failed".into(),
                ));
            }
            self.codec_ctx = ctx;
            self.packet = pkt;
            self.frame = frm;
        }

        self.codec = codec;
        self.active = true;
        Ok(())
    }

    fn set_rotation(&mut self, rotation: Rotation) {
        self.rotation = rotation;
    }

    fn set_mirror(&mut self, mirror: bool) {
        self.mirror = mirror;
    }

    fn decode_nalu(
        &mut self,
        data: &[u8],
        pts_us: i64,
        push_to_vcam: bool,
    ) -> Result<usize, MediaError> {
        if !self.active || self.codec_ctx.is_null() || self.packet.is_null() || self.frame.is_null()
        {
            return Err(MediaError::DecoderError("decoder not initialized".into()));
        }
        if data.is_empty() {
            return Ok(0);
        }

        let Some(ref api) = self.api else {
            return Err(MediaError::DecoderError("FFmpeg API unavailable".into()));
        };

        let len = c_int::try_from(data.len())
            .map_err(|_| MediaError::DecoderError("NALU buffer exceeds c_int::MAX".into()))?;

        // SAFETY: `self.packet`, `self.codec_ctx`, and `self.frame` were validated non-null above.
        let send_rc = unsafe {
            if (api.new_packet)(self.packet, len) < 0 {
                return Err(MediaError::DecoderError("av_new_packet failed".into()));
            }
            std::ptr::copy_nonoverlapping(data.as_ptr(), (*self.packet).data, data.len());
            (*self.packet).pts = pts_us;
            let rc = (api.send_packet)(self.codec_ctx, self.packet);
            (api.packet_unref)(self.packet);
            rc
        };
        if send_rc < 0 && send_rc != AVERROR_EAGAIN {
            return Err(MediaError::DecoderError(format!(
                "avcodec_send_packet failed with code {send_rc}"
            )));
        }

        let mut decoded_count = 0usize;
        loop {
            // SAFETY: `self.codec_ctx` and `self.frame` are valid allocated FFmpeg structs.
            let recv_rc = unsafe { (api.receive_frame)(self.codec_ctx, self.frame) };
            if recv_rc == AVERROR_EAGAIN || recv_rc == AVERROR_EOF || recv_rc < 0 {
                break;
            }

            // SAFETY: `avcodec_receive_frame` succeeded and populated `AvFrameHead`.
            let (w, h, fmt, data_ptrs, linesizes) = unsafe {
                let f = &*self.frame;
                (f.width, f.height, f.format, f.data, f.linesize)
            };

            let converted = if w > 0 && w <= 16_384 && h > 0 && h <= 16_384 {
                let rgba_len = (w as usize) * (h as usize) * 4;
                self.rgba_buf.resize(rgba_len, 0);

                if let (Some(sws_get), Some(sws_scale)) = (api.sws_get_context, api.sws_scale) {
                    if self.sws_params != Some((w, h, fmt)) {
                        if !self.sws_ctx.is_null() {
                            if let Some(sws_free) = api.sws_free_context {
                                // SAFETY: `self.sws_ctx` was created by `sws_getContext`.
                                unsafe { sws_free(self.sws_ctx) };
                            }
                            self.sws_ctx = std::ptr::null_mut();
                        }
                        // SAFETY: creating a scaler from decoded pixel format to RGBA.
                        self.sws_ctx = unsafe {
                            sws_get(
                                w,
                                h,
                                fmt,
                                w,
                                h,
                                api.pix_fmt_rgba,
                                SWS_BILINEAR,
                                std::ptr::null_mut(),
                                std::ptr::null_mut(),
                                std::ptr::null(),
                            )
                        };
                        self.sws_params = Some((w, h, fmt));
                    }

                    if !self.sws_ctx.is_null() {
                        let src_ptrs: [*const u8; 8] = data_ptrs.map(|p| p as *const u8);
                        let dst_ptrs: [*mut u8; 4] = [
                            self.rgba_buf.as_mut_ptr(),
                            std::ptr::null_mut(),
                            std::ptr::null_mut(),
                            std::ptr::null_mut(),
                        ];
                        let dst_strides: [c_int; 4] = [w * 4, 0, 0, 0];
                        // SAFETY: `self.rgba_buf` has `w * h * 4` bytes and `src_ptrs` belong to `self.frame`.
                        let scaled = unsafe {
                            sws_scale(
                                self.sws_ctx,
                                src_ptrs.as_ptr(),
                                linesizes.as_ptr(),
                                0,
                                h,
                                dst_ptrs.as_ptr(),
                                dst_strides.as_ptr(),
                            )
                        };
                        scaled > 0
                    } else {
                        false
                    }
                } else if fmt == api.pix_fmt_nv12
                    && !data_ptrs[0].is_null()
                    && !data_ptrs[1].is_null()
                    && linesizes[0] > 0
                    && linesizes[1] > 0
                {
                    let y_stride = linesizes[0] as u32;
                    let uv_stride = linesizes[1] as u32;
                    let y_len = (y_stride as usize) * (h as usize);
                    let uv_len = (uv_stride as usize) * ((h as usize) / 2);
                    // SAFETY: FFmpeg guarantees valid plane buffers for the returned frame dimensions.
                    let y_plane = unsafe { std::slice::from_raw_parts(data_ptrs[0], y_len) };
                    let uv_plane = unsafe { std::slice::from_raw_parts(data_ptrs[1], uv_len) };
                    nv12_to_rgba_simd(
                        y_plane,
                        y_stride,
                        uv_plane,
                        uv_stride,
                        w as u32,
                        h as u32,
                        &mut self.rgba_buf,
                    )
                    .is_ok()
                } else {
                    false
                }
            } else {
                false
            };

            if converted {
                let (out_rgba, out_w, out_h) = if self.rotation != Rotation::Deg0 || self.mirror {
                    self.transformed_buf.resize(self.rgba_buf.len(), 0);
                    if let Ok((tw, th)) = transform_rgba(
                        &self.rgba_buf,
                        w as u32,
                        h as u32,
                        self.rotation,
                        self.mirror,
                        &mut self.transformed_buf,
                    ) {
                        (self.transformed_buf.as_slice(), tw, th)
                    } else {
                        (self.rgba_buf.as_slice(), w as u32, h as u32)
                    }
                } else {
                    (self.rgba_buf.as_slice(), w as u32, h as u32)
                };

                if push_to_vcam {
                    if let Some(ref path) = self.vcam_path {
                        if self.vcam.is_none() || self.vcam_dims != Some((out_w, out_h)) {
                            let mut cam = LinuxV4l2VirtualCamera::new(path.clone());
                            if cam
                                .open(out_w, out_h, 30, VirtualCameraBackend::V4l2Loopback)
                                .is_ok()
                            {
                                self.vcam = Some(cam);
                                self.vcam_dims = Some((out_w, out_h));
                            }
                        }
                        if let Some(ref mut cam) = self.vcam {
                            let _ = cam.push_rgba(out_rgba, out_w, out_h);
                        }
                    }
                }

                if let Some(ref preview) = self.preview {
                    preview.publish_rgba(out_rgba, out_w, out_h, pts_us);
                }
            }

            // SAFETY: always unref the frame returned by `avcodec_receive_frame`.
            unsafe { (api.frame_unref)(self.frame) };
            decoded_count += 1;
        }

        Ok(decoded_count)
    }

    fn close(&mut self) {
        self.release_ffmpeg_state();
        if let Some(mut cam) = self.vcam.take() {
            cam.close();
        }
        self.vcam_dims = None;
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

    /// Scans `/sys/class/video4linux/video*` for a `v4l2loopback` device node.
    pub fn discover_v4l2loopback_device() -> Option<PathBuf> {
        let mut preferred: Option<PathBuf> = None;
        let mut fallback: Option<PathBuf> = None;
        if let Ok(entries) = fs::read_dir("/sys/class/video4linux") {
            for entry in entries.flatten() {
                let dir_name = entry.file_name().to_string_lossy().to_string();
                if !dir_name.starts_with("video") {
                    continue;
                }
                let dev_path = PathBuf::from(format!("/dev/{dir_name}"));
                if !dev_path.exists() {
                    continue;
                }
                let name = fs::read_to_string(entry.path().join("name"))
                    .unwrap_or_default()
                    .to_ascii_lowercase();
                if name.contains("koestream") {
                    return Some(dev_path);
                }
                if (name.contains("loopback") || name.contains("dummy")) && preferred.is_none() {
                    preferred = Some(dev_path);
                }
            }
        }
        let video2 = PathBuf::from("/dev/video2");
        if video2.exists() {
            fallback = Some(video2);
        }
        preferred.or(fallback)
    }

    pub fn default_device() -> Self {
        Self::new(
            Self::discover_v4l2loopback_device().unwrap_or_else(|| PathBuf::from("/dev/video2")),
        )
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

#[repr(C)]
struct PaSampleSpec {
    format: c_int,
    rate: u32,
    channels: u8,
}

#[repr(C)]
struct PaBufferAttr {
    maxlength: u32,
    tlength: u32,
    prebuf: u32,
    minreq: u32,
    fragsize: u32,
}

const PA_SAMPLE_S16LE: c_int = 3;
const PA_STREAM_PLAYBACK: c_int = 1;

type PaSimpleNew = unsafe extern "C" fn(
    *const c_char,
    *const c_char,
    c_int,
    *const c_char,
    *const c_char,
    *const PaSampleSpec,
    *const c_void,
    *const PaBufferAttr,
    *mut c_int,
) -> *mut c_void;
type PaSimpleWrite = unsafe extern "C" fn(*mut c_void, *const c_void, usize, *mut c_int) -> c_int;
type PaSimpleFree = unsafe extern "C" fn(*mut c_void);

struct PulseSimpleApi {
    _lib: libloading::Library,
    simple_new: PaSimpleNew,
    simple_write: PaSimpleWrite,
    simple_free: PaSimpleFree,
}

impl PulseSimpleApi {
    fn load() -> Option<Self> {
        // SAFETY: loading system `libpulse-simple` shared library at runtime.
        let lib = unsafe {
            libloading::Library::new("libpulse-simple.so.0")
                .or_else(|_| libloading::Library::new("libpulse-simple.so"))
                .ok()?
        };
        // SAFETY: symbol signatures match `pulse/simple.h` C ABI.
        unsafe {
            let simple_new = *lib.get::<PaSimpleNew>(b"pa_simple_new\0").ok()?;
            let simple_write = *lib.get::<PaSimpleWrite>(b"pa_simple_write\0").ok()?;
            let simple_free = *lib.get::<PaSimpleFree>(b"pa_simple_free\0").ok()?;
            Some(Self {
                _lib: lib,
                simple_new,
                simple_write,
                simple_free,
            })
        }
    }
}

/// Linux PipeWire/PulseAudio output helper (`libpulse-simple.so.0` + `pactl`).
pub struct LinuxPulseAudioOutput {
    api: Option<PulseSimpleApi>,
    pa_handle: *mut c_void,
    active: bool,
    sink_name: String,
    scaled_buf: Vec<i16>,
}

// SAFETY: `LinuxPulseAudioOutput` owns `pa_handle` exclusively and is moved to the media pump task.
unsafe impl Send for LinuxPulseAudioOutput {}

impl Default for LinuxPulseAudioOutput {
    fn default() -> Self {
        Self {
            api: PulseSimpleApi::load(),
            pa_handle: std::ptr::null_mut(),
            active: false,
            sink_name: String::new(),
            scaled_buf: Vec::new(),
        }
    }
}

impl LinuxPulseAudioOutput {
    /// Lists PipeWire/PulseAudio output sinks via `pactl list short sinks`.
    pub fn list_outputs() -> Result<Vec<AudioOutputDevice>, MediaError> {
        let output = Command::new("pactl")
            .args(["list", "short", "sinks"])
            .output()?;
        if !output.status.success() {
            return Ok(Vec::new());
        }
        let stdout = String::from_utf8_lossy(&output.stdout);
        let mut devices = Vec::new();
        for line in stdout.lines() {
            let mut cols = line.split('\t');
            let _idx = cols.next();
            let Some(name) = cols.next().map(str::trim).filter(|s| !s.is_empty()) else {
                continue;
            };
            devices.push(AudioOutputDevice {
                id: name.to_string(),
                name: name.to_string(),
            });
        }
        Ok(devices)
    }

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

impl Drop for LinuxPulseAudioOutput {
    fn drop(&mut self) {
        self.close();
    }
}

impl AudioOutputSink for LinuxPulseAudioOutput {
    fn open(&mut self, device_id: &str, sample_rate: u32, channels: u8) -> Result<(), MediaError> {
        self.close();
        if self.api.is_none() {
            self.api = PulseSimpleApi::load();
        }
        let Some(ref api) = self.api else {
            return Err(MediaError::DeviceError(
                "libpulse-simple.so.0 not found on host".into(),
            ));
        };

        let target_sink = match device_id.trim() {
            "" | "default_physical" => None,
            "virtual_auto" => {
                let target = "KoeStream_Virtual_Mic".to_string();
                let exists = Self::list_outputs()
                    .unwrap_or_default()
                    .iter()
                    .any(|d| d.id == target);
                if !exists {
                    let _ = Self::ensure_virtual_mic(&target);
                }
                Some(target)
            }
            other => Some(other.to_string()),
        };

        let app_name = CString::new("KoeStream")
            .map_err(|_| MediaError::DeviceError("invalid app name".into()))?;
        let stream_name = CString::new("KoeStream Audio Output")
            .map_err(|_| MediaError::DeviceError("invalid stream name".into()))?;
        let dev_c = match target_sink.as_deref() {
            Some(s) => Some(
                CString::new(s)
                    .map_err(|_| MediaError::DeviceError("device_id contains NUL byte".into()))?,
            ),
            None => None,
        };

        let spec = PaSampleSpec {
            format: PA_SAMPLE_S16LE,
            rate: sample_rate.max(8_000),
            channels: channels.max(1),
        };
        let tlength = (spec.rate * u32::from(spec.channels) * 2) / 25; // ~40 ms low-latency target
        let attr = PaBufferAttr {
            maxlength: u32::MAX,
            tlength,
            prebuf: u32::MAX,
            minreq: u32::MAX,
            fragsize: u32::MAX,
        };
        let mut pa_err: c_int = 0;

        // SAFETY: all C strings, `spec`, `attr`, and `pa_err` remain valid for `pa_simple_new`.
        let handle = unsafe {
            (api.simple_new)(
                std::ptr::null(),
                app_name.as_ptr(),
                PA_STREAM_PLAYBACK,
                dev_c.as_ref().map_or(std::ptr::null(), |s| s.as_ptr()),
                stream_name.as_ptr(),
                &spec,
                std::ptr::null(),
                &attr,
                &mut pa_err,
            )
        };
        if handle.is_null() {
            return Err(MediaError::DeviceError(format!(
                "pa_simple_new failed with error code {pa_err}"
            )));
        }

        self.pa_handle = handle;
        self.sink_name = target_sink.unwrap_or_else(|| "default_physical".to_string());
        self.active = true;
        Ok(())
    }

    fn push_pcm(&mut self, samples: &[i16], gain: f64) -> f32 {
        if samples.is_empty() {
            return 0.0;
        }
        self.scaled_buf.clear();
        self.scaled_buf.reserve(samples.len());
        let clamped_gain = gain.clamp(0.0, 4.0);
        for &s in samples {
            let scaled = (f64::from(s) * clamped_gain).round();
            self.scaled_buf
                .push(scaled.clamp(f64::from(i16::MIN), f64::from(i16::MAX)) as i16);
        }

        if let Some(ref api) = self.api {
            if !self.pa_handle.is_null() {
                let bytes_len = self.scaled_buf.len() * std::mem::size_of::<i16>();
                let mut pa_err: c_int = 0;
                // SAFETY: `self.pa_handle` is valid and `self.scaled_buf` holds `bytes_len` readable bytes.
                unsafe {
                    let _ = (api.simple_write)(
                        self.pa_handle,
                        self.scaled_buf.as_ptr().cast::<c_void>(),
                        bytes_len,
                        &mut pa_err,
                    );
                }
            }
        }
        crate::audio::compute_vu_rms(&self.scaled_buf)
    }

    fn close(&mut self) {
        if let Some(ref api) = self.api {
            if !self.pa_handle.is_null() {
                // SAFETY: `self.pa_handle` was returned by `pa_simple_new` and is nulled immediately.
                unsafe { (api.simple_free)(self.pa_handle) };
                self.pa_handle = std::ptr::null_mut();
            }
        }
        self.active = false;
    }
}

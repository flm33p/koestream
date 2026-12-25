use serde::{Deserialize, Serialize};

use crate::error::MediaError;

/// Supported hardware/software video codecs.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
#[repr(i32)]
pub enum VideoCodec {
    H264 = 0,
    H265 = 1,
    Av1 = 2,
}

impl VideoCodec {
    pub fn sdp_mime(self) -> &'static str {
        match self {
            Self::H264 => "H264",
            Self::H265 => "H265",
            Self::Av1 => "AV1",
        }
    }

    pub fn from_id(id: i32) -> Result<Self, MediaError> {
        match id {
            0 => Ok(Self::H264),
            1 => Ok(Self::H265),
            2 => Ok(Self::Av1),
            other => Err(MediaError::UnsupportedCodec(format!(
                "unknown video codec id: {other}"
            ))),
        }
    }
}

/// Supported MIT-clean audio codecs.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum AudioCodec {
    Opus,
    Pcm48k,
}

/// Opus frame duration in samples per channel at 48 kHz.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[repr(usize)]
pub enum AudioFrameDuration {
    /// 10 ms ultra-low latency frame (480 samples at 48 kHz).
    Ms10 = 480,
    /// 20 ms balanced efficiency frame (960 samples at 48 kHz).
    Ms20 = 960,
}

impl AudioFrameDuration {
    pub fn samples_per_channel(self) -> usize {
        self as usize
    }

    pub fn duration_ms(self) -> u32 {
        match self {
            Self::Ms10 => 10,
            Self::Ms20 => 20,
        }
    }
}

/// Audio encoder/decoder configuration.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AudioConfig {
    pub codec: AudioCodec,
    pub sample_rate: u32,
    pub channels: u8,
    pub bitrate_bps: u32,
    pub frame_duration: AudioFrameDuration,
    pub inband_fec: bool,
    pub expected_packet_loss_pct: u8,
}

impl Default for AudioConfig {
    fn default() -> Self {
        Self {
            codec: AudioCodec::Opus,
            sample_rate: 48_000,
            channels: 1,
            bitrate_bps: 128_000,
            frame_duration: AudioFrameDuration::Ms20,
            inband_fec: true,
            expected_packet_loss_pct: 5,
        }
    }
}

/// Quarter-turn clockwise video rotation.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[repr(i32)]
pub enum Rotation {
    Deg0 = 0,
    Deg90 = 1,
    Deg180 = 2,
    Deg270 = 3,
}

impl Rotation {
    pub fn from_quarter_turns(turns: i32) -> Self {
        match turns.rem_euclid(4) {
            1 => Self::Deg90,
            2 => Self::Deg180,
            3 => Self::Deg270,
            _ => Self::Deg0,
        }
    }
}

/// Encoded video access unit (Annex-B NALUs for H.264/H.265, raw OBUs for AV1).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct EncodedVideoFrame {
    pub codec: VideoCodec,
    pub is_keyframe: bool,
    pub pts_us: i64,
    pub width: u32,
    pub height: u32,
    pub data: Vec<u8>,
}

/// Encoded audio packet (Opus packet or interleaved little-endian 16-bit PCM).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct EncodedAudioFrame {
    pub codec: AudioCodec,
    pub sample_rate: u32,
    pub channels: u8,
    pub pts_us: i64,
    pub data: Vec<u8>,
}

/// Decoded RGBA32 video frame (4 bytes per pixel, top-down row order).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DecodedVideoFrame {
    pub width: u32,
    pub height: u32,
    pub pts_us: i64,
    pub rgba: Vec<u8>,
}

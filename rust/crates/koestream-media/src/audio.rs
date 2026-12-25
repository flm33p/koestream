use opus_pure::{Application, OpusDecoder, OpusEncoder};

use crate::error::MediaError;
use crate::types::{AudioCodec, AudioConfig};

/// Maximum Opus packet buffer size (RFC 6716 recommended upper bound).
pub const MAX_OPUS_PACKET_BYTES: usize = 3 * 1276;

/// Pure-Rust Opus encoder wrapper backed by `opus-pure` (RFC 6716).
pub struct OpusEncoderWrapper {
    encoder: OpusEncoder,
    config: AudioConfig,
    f32_scratch: Vec<f32>,
}

impl OpusEncoderWrapper {
    pub fn new(config: AudioConfig) -> Result<Self, MediaError> {
        if config.sample_rate != 48_000 {
            return Err(MediaError::UnsupportedCodec(format!(
                "Opus requires 48000 Hz sample rate, got {}",
                config.sample_rate
            )));
        }
        if config.channels != 1 && config.channels != 2 {
            return Err(MediaError::UnsupportedCodec(format!(
                "unsupported audio channel count: {} (expected 1 or 2)",
                config.channels
            )));
        }
        let mut encoder = OpusEncoder::new(
            config.sample_rate as i32,
            config.channels as usize,
            Application::Voip,
        )
        .map_err(|e| MediaError::OpusError(format!("encoder init failed: {e:?}")))?;
        encoder.bitrate_bps = config.bitrate_bps as i32;
        encoder.use_inband_fec = config.inband_fec;
        encoder.packet_loss_perc = config.expected_packet_loss_pct.min(100) as i32;

        Ok(Self {
            encoder,
            f32_scratch: Vec::with_capacity(
                config.frame_duration.samples_per_channel() * config.channels as usize,
            ),
            config,
        })
    }

    pub fn config(&self) -> &AudioConfig {
        &self.config
    }

    /// Encodes a single interleaved 16-bit PCM frame (`10 ms` or `20 ms`) into an Opus packet.
    pub fn encode(&mut self, pcm: &[i16]) -> Result<Vec<u8>, MediaError> {
        let frame_size = pcm.len() / self.config.channels as usize;
        self.f32_scratch.clear();
        self.f32_scratch
            .extend(pcm.iter().map(|&s| f32::from(s) / 32_768.0));

        let mut out = vec![0u8; MAX_OPUS_PACKET_BYTES];
        let len = self
            .encoder
            .encode(&self.f32_scratch, frame_size, &mut out)
            .map_err(|e| MediaError::OpusError(format!("encode failed: {e:?}")))?;
        out.truncate(len);
        Ok(out)
    }
}

/// Pure-Rust Opus decoder wrapper backed by `opus-pure` (RFC 6716).
pub struct OpusDecoderWrapper {
    decoder: OpusDecoder,
    channels: usize,
    frame_samples_per_channel: usize,
    f32_scratch: Vec<f32>,
}

impl OpusDecoderWrapper {
    pub fn new(config: &AudioConfig) -> Result<Self, MediaError> {
        if config.sample_rate != 48_000 {
            return Err(MediaError::UnsupportedCodec(format!(
                "Opus requires 48000 Hz sample rate, got {}",
                config.sample_rate
            )));
        }
        if config.channels != 1 && config.channels != 2 {
            return Err(MediaError::UnsupportedCodec(format!(
                "unsupported audio channel count: {} (expected 1 or 2)",
                config.channels
            )));
        }
        let channels = config.channels as usize;
        let frame_samples_per_channel = config.frame_duration.samples_per_channel();
        let decoder = OpusDecoder::new(config.sample_rate as i32, channels)
            .map_err(|e| MediaError::OpusError(format!("decoder init failed: {e:?}")))?;

        Ok(Self {
            decoder,
            channels,
            frame_samples_per_channel,
            f32_scratch: vec![0.0f32; frame_samples_per_channel * 6 * channels],
        })
    }

    /// Decodes an Opus packet into interleaved 16-bit PCM samples.
    pub fn decode(&mut self, packet: &[u8], _decode_fec: bool) -> Result<Vec<i16>, MediaError> {
        let samples_per_ch = self
            .decoder
            .decode(
                packet,
                self.frame_samples_per_channel,
                &mut self.f32_scratch,
            )
            .map_err(|e| MediaError::OpusError(format!("decode failed: {e:?}")))?;
        let total = samples_per_ch * self.channels;
        Ok(f32_to_pcm_i16(&self.f32_scratch[..total]))
    }

    /// Generates a packet-loss concealment (PLC) PCM frame when a packet is lost.
    pub fn decode_plc(&mut self) -> Result<Vec<i16>, MediaError> {
        let samples_per_ch = self
            .decoder
            .decode(&[], self.frame_samples_per_channel, &mut self.f32_scratch)
            .map_err(|e| MediaError::OpusError(format!("PLC decode failed: {e:?}")))?;
        let total = samples_per_ch * self.channels;
        Ok(f32_to_pcm_i16(&self.f32_scratch[..total]))
    }
}

fn f32_to_pcm_i16(samples: &[f32]) -> Vec<i16> {
    samples
        .iter()
        .map(|&s| (s.clamp(-1.0, 1.0) * 32_767.0).round() as i16)
        .collect()
}

/// Unified audio encoder supporting both pure-Rust Opus and uncompressed 48 kHz PCM.
pub enum AudioEncoder {
    Opus(Box<OpusEncoderWrapper>),
    Pcm48k(AudioConfig),
}

impl AudioEncoder {
    pub fn new(config: AudioConfig) -> Result<Self, MediaError> {
        match config.codec {
            AudioCodec::Opus => Ok(Self::Opus(Box::new(OpusEncoderWrapper::new(config)?))),
            AudioCodec::Pcm48k => Ok(Self::Pcm48k(config)),
        }
    }

    pub fn encode(&mut self, pcm: &[i16]) -> Result<Vec<u8>, MediaError> {
        match self {
            Self::Opus(enc) => enc.encode(pcm),
            Self::Pcm48k(_) => Ok(pcm_i16_to_le_bytes(pcm)),
        }
    }
}

/// Unified audio decoder supporting both pure-Rust Opus and uncompressed 48 kHz PCM.
pub enum AudioDecoder {
    Opus(Box<OpusDecoderWrapper>),
    Pcm48k(AudioConfig),
}

impl AudioDecoder {
    pub fn new(config: &AudioConfig) -> Result<Self, MediaError> {
        match config.codec {
            AudioCodec::Opus => Ok(Self::Opus(Box::new(OpusDecoderWrapper::new(config)?))),
            AudioCodec::Pcm48k => Ok(Self::Pcm48k(config.clone())),
        }
    }

    pub fn decode(&mut self, packet: &[u8], decode_fec: bool) -> Result<Vec<i16>, MediaError> {
        match self {
            Self::Opus(dec) => dec.decode(packet, decode_fec),
            Self::Pcm48k(_) => Ok(le_bytes_to_pcm_i16(packet)),
        }
    }
}

/// Converts interleaved 16-bit PCM samples to little-endian bytes.
pub fn pcm_i16_to_le_bytes(samples: &[i16]) -> Vec<u8> {
    let mut out = Vec::with_capacity(samples.len() * 2);
    for &s in samples {
        out.extend_from_slice(&s.to_le_bytes());
    }
    out
}

/// Converts little-endian bytes to interleaved 16-bit PCM samples.
pub fn le_bytes_to_pcm_i16(bytes: &[u8]) -> Vec<i16> {
    let mut out = Vec::with_capacity(bytes.len() / 2);
    for chunk in bytes.as_chunks::<2>().0 {
        out.push(i16::from_le_bytes(*chunk));
    }
    out
}

/// Computes a normalized RMS VU meter level (`0.0..=1.0`).
pub fn compute_vu_rms(samples: &[i16]) -> f32 {
    if samples.is_empty() {
        return 0.0;
    }
    let sum_sq: f64 = samples
        .iter()
        .map(|&s| {
            let norm = f64::from(s) / 32_768.0;
            norm * norm
        })
        .sum();
    let rms = (sum_sq / samples.len() as f64).sqrt();
    (rms * 3.2).clamp(0.0, 1.0) as f32
}

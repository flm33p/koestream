#![deny(unsafe_code)]

use std::collections::VecDeque;

/// Target sample rate required by Moonshine streaming models.
pub const STT_SAMPLE_RATE: u32 = 16_000;

/// Converts interleaved i16 PCM at `src_rate`/`channels` into mono f32 samples at 16 kHz.
/// Applies `gain` and clamps each output sample to `[-1.0, 1.0]`.
pub fn resample_to_16k_mono(pcm: &[i16], src_rate: u32, channels: u8, gain: f32) -> Vec<f32> {
    if pcm.is_empty() || src_rate == 0 || channels == 0 {
        return Vec::new();
    }
    let ch = channels as usize;
    let frames = pcm.len() / ch;
    if frames == 0 {
        return Vec::new();
    }

    let scale = gain / 32768.0f32;
    let mut mono = Vec::with_capacity(frames);
    if ch == 1 {
        for &s in &pcm[..frames] {
            mono.push((s as f32 * scale).clamp(-1.0, 1.0));
        }
    } else {
        let inv_ch = 1.0f32 / ch as f32;
        for chunk in pcm[..frames * ch].chunks_exact(ch) {
            let sum: f32 = chunk.iter().map(|&s| s as f32).sum();
            mono.push((sum * inv_ch * scale).clamp(-1.0, 1.0));
        }
    }

    if src_rate == STT_SAMPLE_RATE {
        return mono;
    }

    // Fast 3-tap boxcar decimation for the common 48 kHz -> 16 kHz case.
    if src_rate == 48_000 {
        let (chunks, _) = mono.as_chunks::<3>();
        let mut out = Vec::with_capacity(chunks.len());
        for chunk in chunks {
            out.push((chunk[0] + chunk[1] + chunk[2]) / 3.0);
        }
        return out;
    }

    // Generic linear interpolation resampler.
    let ratio = src_rate as f64 / STT_SAMPLE_RATE as f64;
    let out_len = ((mono.len() as f64) / ratio).floor() as usize;
    if out_len == 0 {
        return Vec::new();
    }
    let mut out = Vec::with_capacity(out_len);
    for i in 0..out_len {
        let pos = i as f64 * ratio;
        let idx = pos.floor() as usize;
        let frac = (pos - idx as f64) as f32;
        let s0 = mono[idx.min(mono.len() - 1)];
        let s1 = mono[(idx + 1).min(mono.len() - 1)];
        out.push(s0 + (s1 - s0) * frac);
    }
    out
}

/// Energy-based Voice Activity Detection (VAD) utterance segmenter for 16 kHz mono audio.
pub struct UtteranceSegmenter {
    speech_rms_threshold: f32,
    silence_flush_samples: usize,
    min_speech_samples: usize,
    flush_min_samples: usize,
    max_utterance_samples: usize,
    pre_roll_cap: usize,
    pre_roll: VecDeque<f32>,
    buffer: Vec<f32>,
    in_speech: bool,
    silence_run: usize,
    speech_samples: usize,
}

impl Default for UtteranceSegmenter {
    fn default() -> Self {
        Self::new()
    }
}

impl UtteranceSegmenter {
    pub fn new() -> Self {
        Self {
            speech_rms_threshold: 0.015,
            silence_flush_samples: 12_000,  // 750 ms
            min_speech_samples: 3_520,      // 220 ms
            flush_min_samples: 2_880,       // 180 ms
            max_utterance_samples: 352_000, // 22 s
            pre_roll_cap: 3_200,            // 200 ms
            pre_roll: VecDeque::with_capacity(3_200),
            buffer: Vec::new(),
            in_speech: false,
            silence_run: 0,
            speech_samples: 0,
        }
    }

    /// Feeds 16 kHz mono samples and returns a complete utterance when a pause
    /// or maximum utterance length is reached.
    pub fn push_samples(&mut self, samples_16k: &[f32]) -> Option<Vec<f32>> {
        if samples_16k.is_empty() {
            return None;
        }

        let rms = compute_rms(samples_16k);
        let is_voiced = rms >= self.speech_rms_threshold;

        if !self.in_speech {
            if is_voiced {
                self.in_speech = true;
                self.silence_run = 0;
                self.speech_samples = samples_16k.len();
                self.buffer.clear();
                self.buffer.extend(self.pre_roll.iter().copied());
                self.buffer.extend_from_slice(samples_16k);
                self.pre_roll.clear();
            } else {
                for &s in samples_16k {
                    if self.pre_roll.len() >= self.pre_roll_cap {
                        self.pre_roll.pop_front();
                    }
                    self.pre_roll.push_back(s);
                }
                return None;
            }
        } else {
            self.buffer.extend_from_slice(samples_16k);
            if is_voiced {
                self.silence_run = 0;
                self.speech_samples = self.speech_samples.saturating_add(samples_16k.len());
            } else {
                self.silence_run = self.silence_run.saturating_add(samples_16k.len());
            }
        }

        if self.buffer.len() >= self.max_utterance_samples {
            return self.take_utterance(self.min_speech_samples);
        }

        if self.silence_run >= self.silence_flush_samples {
            return self.take_utterance(self.min_speech_samples);
        }

        None
    }

    /// Flushes any buffered speech when listening stops.
    pub fn flush(&mut self) -> Option<Vec<f32>> {
        if !self.in_speech {
            self.pre_roll.clear();
            return None;
        }
        self.take_utterance(self.flush_min_samples)
    }

    /// Clears all buffered audio and resets VAD state.
    pub fn reset(&mut self) {
        self.pre_roll.clear();
        self.buffer.clear();
        self.in_speech = false;
        self.silence_run = 0;
        self.speech_samples = 0;
    }

    fn take_utterance(&mut self, min_speech: usize) -> Option<Vec<f32>> {
        let had_enough = self.speech_samples >= min_speech;
        let out = std::mem::take(&mut self.buffer);
        self.pre_roll.clear();
        self.in_speech = false;
        self.silence_run = 0;
        self.speech_samples = 0;
        if had_enough && !out.is_empty() {
            Some(out)
        } else {
            None
        }
    }
}

fn compute_rms(samples: &[f32]) -> f32 {
    if samples.is_empty() {
        return 0.0;
    }
    let sum_sq: f32 = samples.iter().map(|&s| s * s).sum();
    (sum_sq / samples.len() as f32).sqrt()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn resamples_48k_stereo_to_16k_mono_with_gain() {
        // 3 stereo frames at 48 kHz -> 1 mono sample at 16 kHz.
        let pcm = vec![
            8000i16, 4000, // frame 0 -> avg 6000
            8000, 4000, // frame 1 -> avg 6000
            8000, 4000, // frame 2 -> avg 6000
            16000, 16000, // frame 3 -> avg 16000
            16000, 16000, // frame 4 -> avg 16000
            16000, 16000, // frame 5 -> avg 16000
        ];
        let out = resample_to_16k_mono(&pcm, 48_000, 2, 1.0);
        assert_eq!(out.len(), 2);
        assert!((out[0] - (6000.0 / 32768.0)).abs() < 1e-4);
        assert!((out[1] - (16000.0 / 32768.0)).abs() < 1e-4);
    }

    #[test]
    fn resamples_16k_mono_clamps_high_gain() {
        let pcm = vec![20000i16, -20000];
        let out = resample_to_16k_mono(&pcm, 16_000, 1, 3.0);
        assert_eq!(out, vec![1.0, -1.0]);
    }

    #[test]
    fn segmenter_rejects_pure_silence() {
        let mut seg = UtteranceSegmenter::new();
        let silence = vec![0.0f32; 1600];
        for _ in 0..30 {
            assert!(seg.push_samples(&silence).is_none());
        }
        assert!(seg.flush().is_none());
    }

    #[test]
    fn segmenter_preserves_pre_roll_and_flushes_on_pause() {
        let mut seg = UtteranceSegmenter::new();
        // Push 200 ms of quiet pre-roll marker (0.005 RMS, below speech threshold 0.015).
        let pre_roll = vec![0.005f32; 3_200];
        assert!(seg.push_samples(&pre_roll).is_none());

        // Push 300 ms of voiced speech.
        let speech = vec![0.1f32; 4_800];
        assert!(seg.push_samples(&speech).is_none());

        // Push 800 ms of silence to trigger pause flush.
        let silence = vec![0.0f32; 12_800];
        let utt = seg
            .push_samples(&silence)
            .expect("expected utterance on pause");
        assert_eq!(utt.len(), 3_200 + 4_800 + 12_800);
        assert!((utt[0] - 0.005).abs() < 1e-6);
    }

    #[test]
    fn segmenter_manual_flush_emits_buffered_speech() {
        let mut seg = UtteranceSegmenter::new();
        let speech = vec![0.08f32; 3_200]; // 200 ms (>= 180 ms flush threshold)
        assert!(seg.push_samples(&speech).is_none());
        let utt = seg.flush().expect("expected manual flush utterance");
        assert_eq!(utt.len(), 3_200);
    }
}

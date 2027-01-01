#![deny(unsafe_code)]

pub mod audio_tap;
pub mod moonshine;

use std::collections::VecDeque;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{mpsc, Arc, Mutex, OnceLock};
use std::thread;

use audio_tap::{resample_to_16k_mono, UtteranceSegmenter};
use moonshine::MoonshineStreamingEngine;

/// Extensible interface for local offline speech-to-text engines.
pub trait LocalSttEngine: Send {
    #[allow(dead_code)]
    fn engine_id(&self) -> &'static str;
    #[allow(dead_code)]
    fn sample_rate(&self) -> u32;
    fn transcribe(&mut self, samples_16k: &[f32]) -> Result<String, String>;
}

/// Supported STT engine families. New engines (Parakeet, Whisper, SenseVoice, etc.)
/// can be added here without changing the audio tap, downloader, or UI layers.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SttEngineKind {
    MoonshineStreaming,
}

impl SttEngineKind {
    pub fn from_str_id(raw: &str) -> Result<Self, String> {
        match raw.trim() {
            "moonshine_streaming" => Ok(Self::MoonshineStreaming),
            other => Err(format!("unsupported STT engine kind: '{other}'")),
        }
    }
}

static ORT_INIT: OnceLock<Result<(), String>> = OnceLock::new();

/// Initializes ONNX Runtime dynamically exactly once per process.
pub fn init_ort_dynamic(ort_lib_path: &Path) -> Result<(), String> {
    let res = ORT_INIT.get_or_init(|| {
        if !ort_lib_path.exists() {
            return Err(format!(
                "ONNX Runtime library not found at {}",
                ort_lib_path.display()
            ));
        }
        let committed = ort::init_from(ort_lib_path)
            .map_err(|e| format!("ort::init_from({}) failed: {e}", ort_lib_path.display()))?
            .with_name("koestream-stt")
            .with_telemetry(false)
            .commit();
        if !committed {
            tracing::debug!("ONNX Runtime environment was already committed");
        }
        Ok(())
    });
    res.clone()
}

fn load_engine(
    kind: SttEngineKind,
    ort_lib_path: &Path,
    model_dir: &Path,
    threads: usize,
) -> Result<Box<dyn LocalSttEngine>, String> {
    init_ort_dynamic(ort_lib_path)?;
    match kind {
        SttEngineKind::MoonshineStreaming => Ok(Box::new(MoonshineStreamingEngine::load(
            model_dir, threads,
        )?)),
    }
}

enum WorkerCommand {
    Load {
        kind: SttEngineKind,
        ort_path: PathBuf,
        model_dir: PathBuf,
        threads: usize,
        reply: mpsc::SyncSender<Result<(), String>>,
    },
    Unload,
    Transcribe(Vec<f32>),
}

/// Bitmask constants returned by `DictationManager::state_bits`.
pub const STT_BIT_MODEL_LOADED: u32 = 1 << 0;
pub const STT_BIT_LISTENING: u32 = 1 << 1;
pub const STT_BIT_BUSY: u32 = 1 << 2;
pub const STT_BIT_HAS_TRANSCRIPT: u32 = 1 << 3;
pub const STT_BIT_HAS_ERROR: u32 = 1 << 4;

/// Coordinates live phone audio tapping, VAD segmentation, and a dedicated STT worker thread.
pub struct DictationManager {
    tx: Mutex<Option<mpsc::Sender<WorkerCommand>>>,
    model_loaded: Arc<AtomicBool>,
    listening: Arc<AtomicBool>,
    busy: Arc<AtomicBool>,
    segmenter: Mutex<UtteranceSegmenter>,
    transcripts: Arc<Mutex<VecDeque<String>>>,
    last_error: Arc<Mutex<Option<String>>>,
}

impl Default for DictationManager {
    fn default() -> Self {
        Self::new()
    }
}

impl DictationManager {
    pub fn new() -> Self {
        Self {
            tx: Mutex::new(None),
            model_loaded: Arc::new(AtomicBool::new(false)),
            listening: Arc::new(AtomicBool::new(false)),
            busy: Arc::new(AtomicBool::new(false)),
            segmenter: Mutex::new(UtteranceSegmenter::new()),
            transcripts: Arc::new(Mutex::new(VecDeque::new())),
            last_error: Arc::new(Mutex::new(None)),
        }
    }

    fn ensure_worker(&self) -> Result<mpsc::Sender<WorkerCommand>, String> {
        let mut guard = self
            .tx
            .lock()
            .map_err(|_| "dictation mutex poisoned".to_string())?;
        if let Some(ref sender) = *guard {
            return Ok(sender.clone());
        }

        let (tx, rx) = mpsc::channel::<WorkerCommand>();
        let model_loaded = self.model_loaded.clone();
        let busy = self.busy.clone();
        let transcripts = self.transcripts.clone();
        let last_error = self.last_error.clone();

        thread::Builder::new()
            .name("koestream-stt-worker".to_string())
            .spawn(move || {
                let mut engine: Option<Box<dyn LocalSttEngine>> = None;
                while let Ok(cmd) = rx.recv() {
                    match cmd {
                        WorkerCommand::Load {
                            kind,
                            ort_path,
                            model_dir,
                            threads,
                            reply,
                        } => {
                            busy.store(true, Ordering::Relaxed);
                            let res = load_engine(kind, &ort_path, &model_dir, threads);
                            match res {
                                Ok(e) => {
                                    engine = Some(e);
                                    model_loaded.store(true, Ordering::Relaxed);
                                    if let Ok(mut err) = last_error.lock() {
                                        *err = None;
                                    }
                                    let _ = reply.send(Ok(()));
                                }
                                Err(msg) => {
                                    model_loaded.store(engine.is_some(), Ordering::Relaxed);
                                    if let Ok(mut err) = last_error.lock() {
                                        *err = Some(msg.clone());
                                    }
                                    let _ = reply.send(Err(msg));
                                }
                            }
                            busy.store(false, Ordering::Relaxed);
                        }
                        WorkerCommand::Unload => {
                            engine = None;
                            model_loaded.store(false, Ordering::Relaxed);
                            busy.store(false, Ordering::Relaxed);
                        }
                        WorkerCommand::Transcribe(samples) => {
                            let Some(eng) = engine.as_mut() else {
                                continue;
                            };
                            busy.store(true, Ordering::Relaxed);
                            match eng.transcribe(&samples) {
                                Ok(text) => {
                                    let trimmed = text.trim();
                                    if !trimmed.is_empty() {
                                        if let Ok(mut q) = transcripts.lock() {
                                            q.push_back(trimmed.to_string());
                                        }
                                    }
                                }
                                Err(msg) => {
                                    if let Ok(mut err) = last_error.lock() {
                                        *err = Some(msg);
                                    }
                                }
                            }
                            busy.store(false, Ordering::Relaxed);
                        }
                    }
                }
            })
            .map_err(|e| format!("failed to spawn STT worker thread: {e}"))?;

        *guard = Some(tx.clone());
        Ok(tx)
    }

    pub fn load_model(
        &self,
        engine_kind: &str,
        ort_lib_path: PathBuf,
        model_dir: PathBuf,
        threads: usize,
    ) -> Result<(), String> {
        let kind = SttEngineKind::from_str_id(engine_kind)?;
        let tx = self.ensure_worker()?;
        let (reply_tx, reply_rx) = mpsc::sync_channel(1);
        tx.send(WorkerCommand::Load {
            kind,
            ort_path: ort_lib_path,
            model_dir,
            threads,
            reply: reply_tx,
        })
        .map_err(|_| "STT worker thread stopped".to_string())?;
        reply_rx
            .recv()
            .map_err(|_| "STT worker dropped load reply".to_string())?
    }

    pub fn unload_model(&self) {
        self.listening.store(false, Ordering::Relaxed);
        if let Ok(mut seg) = self.segmenter.lock() {
            seg.reset();
        }
        if let Ok(guard) = self.tx.lock() {
            if let Some(ref tx) = *guard {
                let _ = tx.send(WorkerCommand::Unload);
            }
        }
        self.model_loaded.store(false, Ordering::Relaxed);
    }

    pub fn set_listening(&self, enabled: bool) -> Result<(), String> {
        if enabled {
            if !self.model_loaded.load(Ordering::Relaxed) {
                return Err("STT model is not loaded".to_string());
            }
            if let Ok(mut seg) = self.segmenter.lock() {
                seg.reset();
            }
            self.listening.store(true, Ordering::Relaxed);
            Ok(())
        } else {
            let was_listening = self.listening.swap(false, Ordering::Relaxed);
            if was_listening {
                let flushed = self.segmenter.lock().ok().and_then(|mut s| s.flush());
                if let Some(utt) = flushed {
                    if let Ok(guard) = self.tx.lock() {
                        if let Some(ref tx) = *guard {
                            let _ = tx.send(WorkerCommand::Transcribe(utt));
                        }
                    }
                }
            }
            Ok(())
        }
    }

    /// Non-blocking audio tap invoked from the desktop media pump.
    /// Does zero allocation and takes no locks when dictation is idle.
    pub fn push_phone_audio(&self, pcm: &[i16], sample_rate: u32, channels: u8, gain: f32) {
        if !self.listening.load(Ordering::Relaxed) || !self.model_loaded.load(Ordering::Relaxed) {
            return;
        }
        let samples = resample_to_16k_mono(pcm, sample_rate, channels, gain);
        if samples.is_empty() {
            return;
        }
        let ready = self
            .segmenter
            .lock()
            .ok()
            .and_then(|mut seg| seg.push_samples(&samples));
        if let Some(utt) = ready {
            if let Ok(guard) = self.tx.lock() {
                if let Some(ref tx) = *guard {
                    let _ = tx.send(WorkerCommand::Transcribe(utt));
                }
            }
        }
    }

    pub fn state_bits(&self) -> u32 {
        let mut bits = 0u32;
        if self.model_loaded.load(Ordering::Relaxed) {
            bits |= STT_BIT_MODEL_LOADED;
        }
        if self.listening.load(Ordering::Relaxed) {
            bits |= STT_BIT_LISTENING;
        }
        if self.busy.load(Ordering::Relaxed) {
            bits |= STT_BIT_BUSY;
        }
        if let Ok(q) = self.transcripts.lock() {
            if !q.is_empty() {
                bits |= STT_BIT_HAS_TRANSCRIPT;
            }
        }
        if let Ok(e) = self.last_error.lock() {
            if e.is_some() {
                bits |= STT_BIT_HAS_ERROR;
            }
        }
        bits
    }

    pub fn take_transcript(&self) -> Option<String> {
        self.transcripts.lock().ok().and_then(|mut q| q.pop_front())
    }

    pub fn last_error(&self) -> Option<String> {
        self.last_error.lock().ok().and_then(|mut e| e.take())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn read_pcm16_wav_mono(path: &Path) -> Vec<f32> {
        let bytes = std::fs::read(path).expect("read wav");
        assert!(bytes.len() > 44 && &bytes[0..4] == b"RIFF");
        let mut pos = 12usize;
        let mut data_slice: &[u8] = &[];
        let mut channels = 1u16;
        while pos + 8 <= bytes.len() {
            let id = &bytes[pos..pos + 4];
            let sz = u32::from_le_bytes([
                bytes[pos + 4],
                bytes[pos + 5],
                bytes[pos + 6],
                bytes[pos + 7],
            ]) as usize;
            let body = pos + 8;
            if id == b"fmt " && sz >= 16 {
                channels = u16::from_le_bytes([bytes[body + 2], bytes[body + 3]]);
            } else if id == b"data" {
                data_slice = &bytes[body..(body + sz).min(bytes.len())];
                break;
            }
            pos = body + sz + (sz % 2);
        }
        let samples: Vec<i16> = data_slice
            .as_chunks::<2>()
            .0
            .iter()
            .map(|c| i16::from_le_bytes([c[0], c[1]]))
            .collect();
        let ch = channels.max(1) as usize;
        samples
            .chunks_exact(ch)
            .map(|f| {
                let s: f32 = f.iter().map(|&v| v as f32).sum();
                (s / ch as f32) / 32768.0
            })
            .collect()
    }

    #[test]
    fn rejects_unknown_engine_kind() {
        assert!(SttEngineKind::from_str_id("moonshine_streaming").is_ok());
        assert!(SttEngineKind::from_str_id("unknown_engine").is_err());
    }

    #[test]
    #[ignore = "requires KOESTREAM_TEST_ORT_DLL, ES/EN model dirs and wavs"]
    fn real_ort_dynamic_es_and_en() {
        let ort_dll = PathBuf::from(std::env::var("KOESTREAM_TEST_ORT_DLL").expect("ORT DLL"));
        let es_dir = PathBuf::from(std::env::var("KOESTREAM_TEST_ES_DIR").expect("ES dir"));
        let en_dir = PathBuf::from(std::env::var("KOESTREAM_TEST_EN_DIR").expect("EN dir"));
        let es_wav = PathBuf::from(std::env::var("KOESTREAM_TEST_ES_WAV").expect("ES wav"));
        let en_wav = PathBuf::from(std::env::var("KOESTREAM_TEST_EN_WAV").expect("EN wav"));

        init_ort_dynamic(&ort_dll).expect("init_ort_dynamic");

        let mut es_engine =
            MoonshineStreamingEngine::load(&es_dir, 4).expect("load ES Moonshine model");
        let es_audio = read_pcm16_wav_mono(&es_wav);
        let es_text = es_engine.transcribe(&es_audio).expect("transcribe ES");
        println!("[ES] ({} samples) -> {:?}", es_audio.len(), es_text);
        assert!(!es_text.trim().is_empty(), "ES transcription was empty");

        let mut en_engine =
            MoonshineStreamingEngine::load(&en_dir, 4).expect("load EN Moonshine model");
        let en_audio = read_pcm16_wav_mono(&en_wav);
        let en_text = en_engine.transcribe(&en_audio).expect("transcribe EN");
        println!("[EN] ({} samples) -> {:?}", en_audio.len(), en_text);
        assert!(!en_text.trim().is_empty(), "EN transcription was empty");
    }
}

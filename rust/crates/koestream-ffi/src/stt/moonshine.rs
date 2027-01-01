#![deny(unsafe_code)]

use std::fs;
use std::path::{Path, PathBuf};

use ndarray::{ArrayD, ArrayViewD, IxDyn};
use ort::inputs;
use ort::session::builder::GraphOptimizationLevel;
use ort::session::Session;
use ort::value::TensorRef;

use super::audio_tap::STT_SAMPLE_RATE;
use super::LocalSttEngine;

const CHUNK_SIZE: usize = 1280;
const MAX_REPEAT_TOKEN_RUN: usize = 6;

/// Parsed configuration from `streaming_config.json`.
#[derive(Debug, Clone)]
pub struct MoonshineStreamingConfig {
    pub encoder_dim: usize,
    pub decoder_dim: usize,
    pub depth: usize,
    pub nheads: usize,
    pub head_dim: usize,
    pub vocab_size: usize,
    pub bos_id: i64,
    pub eos_id: i64,
    pub total_lookahead: usize,
    pub d_model_frontend: usize,
    pub c1: usize,
    pub max_seq_len: usize,
}

impl MoonshineStreamingConfig {
    pub fn load(model_dir: &Path) -> Result<Self, String> {
        let path = model_dir.join("streaming_config.json");
        let raw = fs::read_to_string(&path)
            .map_err(|e| format!("failed to read {}: {e}", path.display()))?;
        Self::parse_json(&raw)
    }

    pub fn parse_json(raw: &str) -> Result<Self, String> {
        let json: serde_json::Value =
            serde_json::from_str(raw).map_err(|e| format!("invalid streaming_config.json: {e}"))?;

        let get_usize =
            |key: &str| -> usize { json.get(key).and_then(|v| v.as_i64()).unwrap_or(0) as usize };
        let get_i64 = |key: &str| -> i64 { json.get(key).and_then(|v| v.as_i64()).unwrap_or(0) };

        let max_seq_len = {
            let v = get_usize("max_seq_len");
            if v > 0 {
                v
            } else {
                448
            }
        };

        let cfg = Self {
            encoder_dim: get_usize("encoder_dim"),
            decoder_dim: get_usize("decoder_dim"),
            depth: get_usize("depth"),
            nheads: get_usize("nheads"),
            head_dim: get_usize("head_dim"),
            vocab_size: get_usize("vocab_size"),
            bos_id: get_i64("bos_id"),
            eos_id: get_i64("eos_id"),
            total_lookahead: get_usize("total_lookahead"),
            d_model_frontend: get_usize("d_model_frontend"),
            c1: get_usize("c1"),
            max_seq_len,
        };

        if cfg.depth == 0 || cfg.decoder_dim == 0 || cfg.vocab_size == 0 || cfg.encoder_dim == 0 {
            return Err(
                "invalid streaming_config.json: encoder_dim, decoder_dim, depth, and vocab_size must be > 0"
                    .to_string(),
            );
        }

        Ok(cfg)
    }
}

/// Tokenizer supporting both Moonshine binary `tokenizer.bin` and Hugging Face `tokenizer.json`.
pub struct MoonshineTokenizer {
    tokens_to_bytes: Vec<Vec<u8>>,
}

impl MoonshineTokenizer {
    pub fn load(model_dir: &Path) -> Result<Self, String> {
        let bin_path = model_dir.join("tokenizer.bin");
        if bin_path.exists() {
            let data = fs::read(&bin_path)
                .map_err(|e| format!("failed to read {}: {e}", bin_path.display()))?;
            return Self::from_bin(&data);
        }

        let json_path = model_dir.join("tokenizer.json");
        if json_path.exists() {
            let raw = fs::read_to_string(&json_path)
                .map_err(|e| format!("failed to read {}: {e}", json_path.display()))?;
            return Self::from_hf_json(&raw);
        }

        Err(format!(
            "no tokenizer.bin or tokenizer.json found in {}",
            model_dir.display()
        ))
    }

    pub fn from_bin(data: &[u8]) -> Result<Self, String> {
        let mut tokens_to_bytes = Vec::new();
        let mut offset = 0;

        while offset < data.len() {
            let first = data[offset];
            offset += 1;

            if first == 0 {
                tokens_to_bytes.push(Vec::new());
                continue;
            }

            let count = if first < 128 {
                first as usize
            } else {
                if offset >= data.len() {
                    break;
                }
                let second = data[offset];
                offset += 1;
                (second as usize * 128) + first as usize - 128
            };

            if offset + count > data.len() {
                break;
            }
            tokens_to_bytes.push(data[offset..offset + count].to_vec());
            offset += count;
        }

        if tokens_to_bytes.is_empty() {
            return Err("tokenizer.bin contained no tokens".to_string());
        }
        Ok(Self { tokens_to_bytes })
    }

    pub fn from_hf_json(raw: &str) -> Result<Self, String> {
        let json: serde_json::Value =
            serde_json::from_str(raw).map_err(|e| format!("invalid tokenizer.json: {e}"))?;
        let vocab = json
            .get("model")
            .and_then(|m| m.get("vocab"))
            .ok_or_else(|| "tokenizer.json missing model.vocab".to_string())?;

        let mut tokens_to_bytes: Vec<Vec<u8>> = Vec::new();

        match vocab {
            serde_json::Value::Object(map) => {
                let mut max_id = 0usize;
                let mut entries: Vec<(usize, &str)> = Vec::with_capacity(map.len());
                for (tok, id_val) in map {
                    if let Some(id) = id_val.as_u64() {
                        let idx = id as usize;
                        if idx > max_id {
                            max_id = idx;
                        }
                        entries.push((idx, tok.as_str()));
                    }
                }
                if entries.is_empty() {
                    return Err("tokenizer.json model.vocab object is empty".to_string());
                }
                tokens_to_bytes.resize(max_id + 1, Vec::new());
                for (idx, tok) in entries {
                    tokens_to_bytes[idx] = tok.as_bytes().to_vec();
                }
            }
            serde_json::Value::Array(arr) => {
                if arr.is_empty() {
                    return Err("tokenizer.json model.vocab array is empty".to_string());
                }
                tokens_to_bytes.reserve(arr.len());
                for item in arr {
                    let bytes = match item {
                        serde_json::Value::Array(pair) => pair
                            .first()
                            .and_then(|v| v.as_str())
                            .map(|s| s.as_bytes().to_vec())
                            .unwrap_or_default(),
                        serde_json::Value::String(s) => s.as_bytes().to_vec(),
                        _ => Vec::new(),
                    };
                    tokens_to_bytes.push(bytes);
                }
            }
            _ => return Err("tokenizer.json model.vocab has unsupported type".to_string()),
        }

        Ok(Self { tokens_to_bytes })
    }

    pub fn decode(&self, tokens: &[i64]) -> String {
        let mut bytes: Vec<u8> = Vec::new();
        for &tok in tokens {
            if tok < 0 {
                continue;
            }
            let Some(tb) = self.tokens_to_bytes.get(tok as usize) else {
                continue;
            };
            if tb.is_empty() {
                continue;
            }
            // Skip special tokens like <s>, </s>, <unk>, <|en|>.
            if tb.len() > 2 && tb[0] == b'<' && tb[tb.len() - 1] == b'>' {
                continue;
            }
            bytes.extend_from_slice(tb);
        }

        let raw = String::from_utf8_lossy(&bytes).replace('\u{2581}', " ");
        collapse_spaces(raw.trim())
    }
}

fn collapse_spaces(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    let mut prev_space = false;
    for ch in input.chars() {
        if ch.is_whitespace() {
            if !prev_space {
                out.push(' ');
                prev_space = true;
            }
        } else {
            out.push(ch);
            prev_space = false;
        }
    }
    out
}

struct StreamingState {
    sample_buffer: Vec<f32>,
    sample_len: i64,
    conv1_buffer: Vec<f32>,
    conv2_buffer: Vec<f32>,
    frame_count: i64,
    accumulated_features: Vec<f32>,
    accumulated_feature_count: i32,
    encoder_frames_emitted: i32,
    adapter_pos_offset: i64,
    memory: Vec<f32>,
    memory_len: i32,
    k_self: Vec<f32>,
    v_self: Vec<f32>,
    cache_seq_len: i32,
    k_cross: Vec<f32>,
    v_cross: Vec<f32>,
    cross_len: i32,
    cross_kv_valid: bool,
}

impl StreamingState {
    fn new(cfg: &MoonshineStreamingConfig) -> Self {
        Self {
            sample_buffer: vec![0.0f32; 79],
            sample_len: 0,
            conv1_buffer: vec![0.0f32; cfg.d_model_frontend * 4],
            conv2_buffer: vec![0.0f32; cfg.c1 * 4],
            frame_count: 0,
            accumulated_features: Vec::new(),
            accumulated_feature_count: 0,
            encoder_frames_emitted: 0,
            adapter_pos_offset: 0,
            memory: Vec::new(),
            memory_len: 0,
            k_self: Vec::new(),
            v_self: Vec::new(),
            cache_seq_len: 0,
            k_cross: Vec::new(),
            v_cross: Vec::new(),
            cross_len: 0,
            cross_kv_valid: false,
        }
    }
}

/// 5-graph Moonshine v2 streaming speech-to-text engine running on dynamically loaded ONNX Runtime.
pub struct MoonshineStreamingEngine {
    frontend: Session,
    encoder: Session,
    adapter: Session,
    cross_kv: Session,
    decoder_kv: Session,
    tokenizer: MoonshineTokenizer,
    config: MoonshineStreamingConfig,
}

impl MoonshineStreamingEngine {
    pub fn load(model_dir: &Path, threads: usize) -> Result<Self, String> {
        let config = MoonshineStreamingConfig::load(model_dir)?;
        let tokenizer = MoonshineTokenizer::load(model_dir)?;
        let intra = threads.clamp(1, 8);

        let frontend = load_graph(model_dir, "frontend", intra)?;
        let encoder = load_graph(model_dir, "encoder", intra)?;
        let adapter = load_graph(model_dir, "adapter", intra)?;
        let cross_kv = load_graph(model_dir, "cross_kv", intra)?;
        let decoder_kv = load_graph(model_dir, "decoder_kv", intra)?;

        Ok(Self {
            frontend,
            encoder,
            adapter,
            cross_kv,
            decoder_kv,
            tokenizer,
            config,
        })
    }

    fn process_audio_chunk(
        &mut self,
        state: &mut StreamingState,
        audio_chunk: &[f32],
    ) -> Result<(), String> {
        if audio_chunk.is_empty() {
            return Ok(());
        }

        let audio_dyn =
            ArrayD::from_shape_vec(IxDyn(&[1, audio_chunk.len()]), audio_chunk.to_vec())
                .map_err(|e| e.to_string())?;
        let sample_buf_dyn = ArrayD::from_shape_vec(IxDyn(&[1, 79]), state.sample_buffer.clone())
            .map_err(|e| e.to_string())?;
        let sample_len_dyn = ArrayD::from_shape_vec(IxDyn(&[1]), vec![state.sample_len])
            .map_err(|e| e.to_string())?;
        let conv1_dyn = ArrayD::from_shape_vec(
            IxDyn(&[1, self.config.d_model_frontend, 4]),
            state.conv1_buffer.clone(),
        )
        .map_err(|e| e.to_string())?;
        let conv2_dyn =
            ArrayD::from_shape_vec(IxDyn(&[1, self.config.c1, 4]), state.conv2_buffer.clone())
                .map_err(|e| e.to_string())?;
        let frame_count_dyn = ArrayD::from_shape_vec(IxDyn(&[1]), vec![state.frame_count])
            .map_err(|e| e.to_string())?;

        let t_audio = TensorRef::from_array_view(audio_dyn.view()).map_err(|e| e.to_string())?;
        let t_sample_buf =
            TensorRef::from_array_view(sample_buf_dyn.view()).map_err(|e| e.to_string())?;
        let t_sample_len =
            TensorRef::from_array_view(sample_len_dyn.view()).map_err(|e| e.to_string())?;
        let t_conv1 = TensorRef::from_array_view(conv1_dyn.view()).map_err(|e| e.to_string())?;
        let t_conv2 = TensorRef::from_array_view(conv2_dyn.view()).map_err(|e| e.to_string())?;
        let t_frame_count =
            TensorRef::from_array_view(frame_count_dyn.view()).map_err(|e| e.to_string())?;

        let outputs = self
            .frontend
            .run(inputs![
                "audio_chunk" => t_audio,
                "sample_buffer" => t_sample_buf,
                "sample_len" => t_sample_len,
                "conv1_buffer" => t_conv1,
                "conv2_buffer" => t_conv2,
                "frame_count" => t_frame_count,
            ])
            .map_err(|e| format!("frontend inference failed: {e}"))?;

        let features = outputs
            .get("features")
            .ok_or_else(|| "frontend missing output: features".to_string())?
            .try_extract_array::<f32>()
            .map_err(|e| e.to_string())?;
        let feat_shape = features.shape();
        let num_features = feat_shape[1] as i32;
        if num_features > 0 {
            let feat_data = features
                .as_slice()
                .ok_or_else(|| "frontend features tensor not contiguous".to_string())?;
            let feat_size = feat_shape[1] * feat_shape[2];
            state
                .accumulated_features
                .extend_from_slice(&feat_data[..feat_size]);
            state.accumulated_feature_count += num_features;
        }

        let sb_out = outputs
            .get("sample_buffer_out")
            .ok_or_else(|| "frontend missing output: sample_buffer_out".to_string())?
            .try_extract_array::<f32>()
            .map_err(|e| e.to_string())?;
        let sb_slice = sb_out
            .as_slice()
            .ok_or_else(|| "sample_buffer_out not contiguous".to_string())?;
        state.sample_buffer = sb_slice[..79.min(sb_slice.len())].to_vec();
        state.sample_buffer.resize(79, 0.0);

        let sl_out = outputs
            .get("sample_len_out")
            .ok_or_else(|| "frontend missing output: sample_len_out".to_string())?
            .try_extract_array::<i64>()
            .map_err(|e| e.to_string())?;
        state.sample_len = sl_out
            .as_slice()
            .ok_or_else(|| "sample_len_out not contiguous".to_string())?[0];

        let c1_out = outputs
            .get("conv1_buffer_out")
            .ok_or_else(|| "frontend missing output: conv1_buffer_out".to_string())?
            .try_extract_array::<f32>()
            .map_err(|e| e.to_string())?;
        let c1_data = c1_out
            .as_slice()
            .ok_or_else(|| "conv1_buffer_out not contiguous".to_string())?;
        let c1_expected = self.config.d_model_frontend * 4;
        state.conv1_buffer.fill(0.0);
        let c1_copy = c1_data.len().min(c1_expected);
        state.conv1_buffer[..c1_copy].copy_from_slice(&c1_data[..c1_copy]);

        let c2_out = outputs
            .get("conv2_buffer_out")
            .ok_or_else(|| "frontend missing output: conv2_buffer_out".to_string())?
            .try_extract_array::<f32>()
            .map_err(|e| e.to_string())?;
        let c2_data = c2_out
            .as_slice()
            .ok_or_else(|| "conv2_buffer_out not contiguous".to_string())?;
        let c2_expected = self.config.c1 * 4;
        state.conv2_buffer.fill(0.0);
        let c2_copy = c2_data.len().min(c2_expected);
        state.conv2_buffer[..c2_copy].copy_from_slice(&c2_data[..c2_copy]);

        let fc_out = outputs
            .get("frame_count_out")
            .ok_or_else(|| "frontend missing output: frame_count_out".to_string())?
            .try_extract_array::<i64>()
            .map_err(|e| e.to_string())?;
        state.frame_count = fc_out
            .as_slice()
            .ok_or_else(|| "frame_count_out not contiguous".to_string())?[0];

        Ok(())
    }

    fn encode_streaming(
        &mut self,
        state: &mut StreamingState,
        is_final: bool,
    ) -> Result<(), String> {
        let total_features = state.accumulated_feature_count;
        if total_features == 0 {
            return Ok(());
        }

        let stable_count = if is_final {
            total_features
        } else {
            (total_features - self.config.total_lookahead as i32).max(0)
        };
        let new_frames = stable_count - state.encoder_frames_emitted;
        if new_frames <= 0 {
            return Ok(());
        }

        let left_context = (16 * self.config.depth) as i32;
        let window_start = (state.encoder_frames_emitted - left_context).max(0);
        let window_size = total_features - window_start;

        let start_idx = window_start as usize * self.config.encoder_dim;
        let end_idx = start_idx + window_size as usize * self.config.encoder_dim;
        let window_features = &state.accumulated_features[start_idx..end_idx];

        let features_view = ArrayViewD::from_shape(
            IxDyn(&[1, window_size as usize, self.config.encoder_dim]),
            window_features,
        )
        .map_err(|e| e.to_string())?;
        let t_features = TensorRef::from_array_view(features_view).map_err(|e| e.to_string())?;

        let enc_outputs = self
            .encoder
            .run(inputs!["features" => t_features])
            .map_err(|e| format!("encoder inference failed: {e}"))?;
        let encoded = enc_outputs
            .get("encoded")
            .ok_or_else(|| "encoder missing output: encoded".to_string())?
            .try_extract_array::<f32>()
            .map_err(|e| e.to_string())?;
        let total_encoded = encoded.shape()[1] as i32;
        let encoded_data = encoded
            .as_slice()
            .ok_or_else(|| "encoded tensor not contiguous".to_string())?;

        let slice_start = (state.encoder_frames_emitted - window_start) as usize;
        if slice_start + new_frames as usize > total_encoded as usize {
            return Err(format!(
                "encoder window misaligned: start={slice_start}, new={new_frames}, total={total_encoded}"
            ));
        }

        let mut new_encoded = Vec::with_capacity(new_frames as usize * self.config.encoder_dim);
        for i in 0..new_frames as usize {
            let base = (slice_start + i) * self.config.encoder_dim;
            new_encoded.extend_from_slice(&encoded_data[base..base + self.config.encoder_dim]);
        }

        let enc_slice_view = ArrayViewD::from_shape(
            IxDyn(&[1, new_frames as usize, self.config.encoder_dim]),
            &new_encoded,
        )
        .map_err(|e| e.to_string())?;
        let pos_offset_val = [state.adapter_pos_offset];
        let pos_offset_view =
            ArrayViewD::from_shape(IxDyn(&[1]), &pos_offset_val).map_err(|e| e.to_string())?;

        let t_encoded = TensorRef::from_array_view(enc_slice_view).map_err(|e| e.to_string())?;
        let t_pos = TensorRef::from_array_view(pos_offset_view).map_err(|e| e.to_string())?;

        let adapter_outputs = self
            .adapter
            .run(inputs![
                "encoded" => t_encoded,
                "pos_offset" => t_pos,
            ])
            .map_err(|e| format!("adapter inference failed: {e}"))?;

        let memory_out = adapter_outputs
            .get("memory")
            .ok_or_else(|| "adapter missing output: memory".to_string())?
            .try_extract_array::<f32>()
            .map_err(|e| e.to_string())?;
        let mem_data = memory_out
            .as_slice()
            .ok_or_else(|| "memory tensor not contiguous".to_string())?;
        let mem_size = new_frames as usize * self.config.decoder_dim;
        state.memory.extend_from_slice(&mem_data[..mem_size]);
        state.memory_len += new_frames;

        state.cross_kv_valid = false;
        state.encoder_frames_emitted = stable_count;
        state.adapter_pos_offset += new_frames as i64;
        Ok(())
    }

    fn compute_cross_kv(&mut self, state: &mut StreamingState) -> Result<(), String> {
        if state.memory_len == 0 {
            return Err("encoder memory is empty".to_string());
        }
        let memory_view = ArrayViewD::from_shape(
            IxDyn(&[1, state.memory_len as usize, self.config.decoder_dim]),
            &state.memory,
        )
        .map_err(|e| e.to_string())?;
        let t_memory = TensorRef::from_array_view(memory_view).map_err(|e| e.to_string())?;

        let outputs = self
            .cross_kv
            .run(inputs!["memory" => t_memory])
            .map_err(|e| format!("cross_kv inference failed: {e}"))?;

        let k_cross = outputs
            .get("k_cross")
            .ok_or_else(|| "cross_kv missing output: k_cross".to_string())?
            .try_extract_array::<f32>()
            .map_err(|e| e.to_string())?;
        let v_cross = outputs
            .get("v_cross")
            .ok_or_else(|| "cross_kv missing output: v_cross".to_string())?
            .try_extract_array::<f32>()
            .map_err(|e| e.to_string())?;

        let cross_len = k_cross.shape()[3] as i32;
        let kv_size =
            self.config.depth * self.config.nheads * cross_len as usize * self.config.head_dim;

        state.k_cross = k_cross
            .as_slice()
            .ok_or_else(|| "k_cross not contiguous".to_string())?[..kv_size]
            .to_vec();
        state.v_cross = v_cross
            .as_slice()
            .ok_or_else(|| "v_cross not contiguous".to_string())?[..kv_size]
            .to_vec();
        state.cross_len = cross_len;
        state.cross_kv_valid = true;
        Ok(())
    }

    fn decode_step_logits(
        &mut self,
        state: &mut StreamingState,
        token: i64,
    ) -> Result<Vec<f32>, String> {
        if !state.cross_kv_valid {
            self.compute_cross_kv(state)?;
        }

        let cache_len = state.cache_seq_len as usize;
        let kv_self_size =
            self.config.depth * self.config.nheads * cache_len * self.config.head_dim;
        if state.k_self.len() != kv_self_size {
            state.k_self.resize(kv_self_size, 0.0f32);
            state.v_self.resize(kv_self_size, 0.0f32);
        }

        let token_val = [token];
        let token_view =
            ArrayViewD::from_shape(IxDyn(&[1, 1]), &token_val).map_err(|e| e.to_string())?;
        let kv_shape = [
            self.config.depth,
            1,
            self.config.nheads,
            cache_len,
            self.config.head_dim,
        ];
        let k_self_view =
            ArrayViewD::from_shape(IxDyn(&kv_shape), &state.k_self).map_err(|e| e.to_string())?;
        let v_self_view =
            ArrayViewD::from_shape(IxDyn(&kv_shape), &state.v_self).map_err(|e| e.to_string())?;

        let cross_shape = [
            self.config.depth,
            1,
            self.config.nheads,
            state.cross_len as usize,
            self.config.head_dim,
        ];
        let k_cross_view = ArrayViewD::from_shape(IxDyn(&cross_shape), &state.k_cross)
            .map_err(|e| e.to_string())?;
        let v_cross_view = ArrayViewD::from_shape(IxDyn(&cross_shape), &state.v_cross)
            .map_err(|e| e.to_string())?;

        let t_token = TensorRef::from_array_view(token_view).map_err(|e| e.to_string())?;
        let t_k_self = TensorRef::from_array_view(k_self_view).map_err(|e| e.to_string())?;
        let t_v_self = TensorRef::from_array_view(v_self_view).map_err(|e| e.to_string())?;
        let t_k_cross = TensorRef::from_array_view(k_cross_view).map_err(|e| e.to_string())?;
        let t_v_cross = TensorRef::from_array_view(v_cross_view).map_err(|e| e.to_string())?;

        let outputs = self
            .decoder_kv
            .run(inputs![
                "token" => t_token,
                "k_self" => t_k_self,
                "v_self" => t_v_self,
                "out_k_cross" => t_k_cross,
                "out_v_cross" => t_v_cross,
            ])
            .map_err(|e| format!("decoder_kv inference failed: {e}"))?;

        let k_self_out = outputs
            .get("out_k_self")
            .ok_or_else(|| "decoder_kv missing output: out_k_self".to_string())?
            .try_extract_array::<f32>()
            .map_err(|e| e.to_string())?;
        let v_self_out = outputs
            .get("out_v_self")
            .ok_or_else(|| "decoder_kv missing output: out_v_self".to_string())?
            .try_extract_array::<f32>()
            .map_err(|e| e.to_string())?;

        let new_cache_len = k_self_out.shape()[3] as i32;
        let new_cache_size =
            self.config.depth * self.config.nheads * new_cache_len as usize * self.config.head_dim;

        let k_src = &k_self_out
            .as_slice()
            .ok_or_else(|| "out_k_self not contiguous".to_string())?[..new_cache_size];
        let v_src = &v_self_out
            .as_slice()
            .ok_or_else(|| "out_v_self not contiguous".to_string())?[..new_cache_size];

        state.k_self.resize(new_cache_size, 0.0);
        state.k_self.copy_from_slice(k_src);
        state.v_self.resize(new_cache_size, 0.0);
        state.v_self.copy_from_slice(v_src);
        state.cache_seq_len = new_cache_len;

        let logits = outputs
            .get("logits")
            .ok_or_else(|| "decoder_kv missing output: logits".to_string())?
            .try_extract_array::<f32>()
            .map_err(|e| e.to_string())?;
        let logits_slice = logits
            .as_slice()
            .ok_or_else(|| "logits not contiguous".to_string())?;
        let vocab_len = self.config.vocab_size.min(logits_slice.len());
        Ok(logits_slice[..vocab_len].to_vec())
    }
}

impl LocalSttEngine for MoonshineStreamingEngine {
    fn engine_id(&self) -> &'static str {
        "moonshine_streaming"
    }

    fn sample_rate(&self) -> u32 {
        STT_SAMPLE_RATE
    }

    fn transcribe(&mut self, samples_16k: &[f32]) -> Result<String, String> {
        if samples_16k.is_empty() {
            return Ok(String::new());
        }

        let mut state = StreamingState::new(&self.config);
        for chunk in samples_16k.chunks(CHUNK_SIZE) {
            self.process_audio_chunk(&mut state, chunk)?;
        }
        self.encode_streaming(&mut state, true)?;
        if state.memory_len == 0 {
            return Ok(String::new());
        }
        self.compute_cross_kv(&mut state)?;

        let duration_sec = samples_16k.len() as f32 / STT_SAMPLE_RATE as f32;
        let max_tokens = ((duration_sec * 6.5).ceil() as usize).clamp(8, self.config.max_seq_len);

        let mut tokens: Vec<i64> = Vec::new();
        let mut current = self.config.bos_id;
        let mut last_token: Option<i64> = None;
        let mut repeat_run = 0usize;

        for _ in 0..max_tokens {
            let logits = self.decode_step_logits(&mut state, current)?;
            let next_token = argmax(&logits) as i64;
            if next_token == self.config.eos_id {
                break;
            }
            if last_token == Some(next_token) {
                repeat_run += 1;
                if repeat_run >= MAX_REPEAT_TOKEN_RUN {
                    break;
                }
            } else {
                last_token = Some(next_token);
                repeat_run = 1;
            }
            tokens.push(next_token);
            current = next_token;
        }

        Ok(self.tokenizer.decode(&tokens))
    }
}

fn argmax(values: &[f32]) -> usize {
    let mut best_idx = 0usize;
    let mut best_val = f32::NEG_INFINITY;
    for (i, &v) in values.iter().enumerate() {
        if v > best_val {
            best_val = v;
            best_idx = i;
        }
    }
    best_idx
}

fn resolve_graph_path(model_dir: &Path, name: &str) -> Result<PathBuf, String> {
    let candidates = [
        format!("{name}_int8.onnx"),
        format!("{name}.int8.onnx"),
        format!("{name}.ort"),
        format!("{name}.onnx"),
    ];
    for file in candidates {
        let p = model_dir.join(&file);
        if p.exists() {
            return Ok(p);
        }
    }
    Err(format!(
        "missing graph '{name}' in {} (expected _int8.onnx, .int8.onnx, .ort, or .onnx)",
        model_dir.display()
    ))
}

fn load_graph(model_dir: &Path, name: &str, intra_threads: usize) -> Result<Session, String> {
    let path = resolve_graph_path(model_dir, name)?;
    Session::builder()
        .map_err(|e| format!("ort Session::builder failed: {e}"))?
        .with_optimization_level(GraphOptimizationLevel::Level3)
        .map_err(|e| format!("with_optimization_level failed: {e}"))?
        .with_intra_threads(intra_threads)
        .map_err(|e| format!("with_intra_threads failed: {e}"))?
        .commit_from_file(&path)
        .map_err(|e| format!("failed to load {}: {e}", path.display()))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_streaming_config_with_default_max_seq_len() {
        let raw = r#"{
            "encoder_dim": 320,
            "decoder_dim": 320,
            "depth": 6,
            "nheads": 8,
            "head_dim": 40,
            "vocab_size": 12288,
            "bos_id": 1,
            "eos_id": 2,
            "total_lookahead": 16,
            "d_model_frontend": 320,
            "c1": 640
        }"#;
        let cfg = MoonshineStreamingConfig::parse_json(raw).expect("valid config");
        assert_eq!(cfg.encoder_dim, 320);
        assert_eq!(cfg.depth, 6);
        assert_eq!(cfg.max_seq_len, 448);
    }

    #[test]
    fn decodes_binary_tokenizer() {
        // 0: <unk> (5 bytes), 1: <s> (3 bytes), 2: ▁Hola (7 bytes UTF-8), 3: ▁mundo (8 bytes UTF-8)
        let mut data = Vec::new();
        for tok in ["<unk>", "<s>", "\u{2581}Hola", "\u{2581}mundo"] {
            let b = tok.as_bytes();
            data.push(b.len() as u8);
            data.extend_from_slice(b);
        }
        let tz = MoonshineTokenizer::from_bin(&data).expect("valid bin tokenizer");
        assert_eq!(tz.decode(&[1, 2, 3, 0]), "Hola mundo");
    }

    #[test]
    fn decodes_hf_json_tokenizer() {
        let raw = r#"{
            "model": {
                "vocab": {
                    "<unk>": 0,
                    "<s>": 1,
                    "</s>": 2,
                    "▁Hola": 3,
                    "▁KoeStream": 4
                }
            }
        }"#;
        let tz = MoonshineTokenizer::from_hf_json(raw).expect("valid json tokenizer");
        assert_eq!(tz.decode(&[1, 3, 4, 2]), "Hola KoeStream");
    }
}

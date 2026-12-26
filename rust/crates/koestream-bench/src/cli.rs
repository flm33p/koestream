use std::path::PathBuf;

/// Filter selecting which transport protocols to benchmark.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ProtocolFilter {
    All,
    WebRtc,
    RtspUdp,
    RtspTcp,
    Srt,
}

/// Filter selecting which security modes to benchmark.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SecurityFilter {
    All,
    Open,
    Pqc,
}

/// Packet loss, base one-way delay, and jitter profile for an E2E scenario.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct LossProfile {
    pub loss_pct: f64,
    pub base_delay_ms: f64,
    pub jitter_ms: f64,
}

impl LossProfile {
    pub fn default_for_loss_pct(loss_pct: f64) -> Self {
        let (base_delay_ms, jitter_ms) = if loss_pct <= 0.0 {
            (0.0, 0.0)
        } else if loss_pct <= 2.5 {
            (2.0, 1.5)
        } else {
            (4.0, 3.0)
        };
        Self {
            loss_pct,
            base_delay_ms,
            jitter_ms,
        }
    }
}

/// Parsed CLI options for `koestream-bench`.
#[derive(Debug, Clone)]
pub struct BenchArgs {
    pub protocol: ProtocolFilter,
    pub security: SecurityFilter,
    pub loss_profiles: Vec<LossProfile>,
    pub frames: usize,
    pub warmup_frames: usize,
    pub fps: u32,
    pub frame_bytes: usize,
    pub srt_latency_ms: u32,
    pub seed: u64,
    pub run_micro: bool,
    pub run_e2e: bool,
    pub json_out: Option<PathBuf>,
    pub markdown_out: Option<PathBuf>,
    pub show_help: bool,
}

impl Default for BenchArgs {
    fn default() -> Self {
        Self {
            protocol: ProtocolFilter::All,
            security: SecurityFilter::All,
            loss_profiles: vec![
                LossProfile::default_for_loss_pct(0.0),
                LossProfile::default_for_loss_pct(2.0),
                LossProfile::default_for_loss_pct(5.0),
            ],
            frames: 120,
            warmup_frames: 15,
            fps: 30,
            frame_bytes: 15_360,
            srt_latency_ms: 40,
            seed: 0x4B4F_4553_5452_4541,
            run_micro: true,
            run_e2e: true,
            json_out: None,
            markdown_out: None,
            show_help: false,
        }
    }
}

impl BenchArgs {
    /// Parses CLI arguments (excluding `argv[0]`).
    pub fn parse<I, S>(iter: I) -> Result<Self, String>
    where
        I: IntoIterator<Item = S>,
        S: Into<String>,
    {
        let mut args = Self::default();
        let mut base_delay_override: Option<f64> = None;
        let mut jitter_override: Option<f64> = None;
        let mut raw_loss_csv: Option<String> = None;

        let tokens: Vec<String> = iter.into_iter().map(Into::into).collect();
        let mut i = 0;
        while i < tokens.len() {
            let tok = tokens[i].as_str();
            let next = |idx: &mut usize, flag: &str| -> Result<String, String> {
                *idx += 1;
                tokens
                    .get(*idx)
                    .cloned()
                    .ok_or_else(|| format!("missing value for {flag}"))
            };

            match tok {
                "-h" | "--help" => {
                    args.show_help = true;
                    return Ok(args);
                }
                "--all" => {
                    args.protocol = ProtocolFilter::All;
                    args.security = SecurityFilter::All;
                    args.run_micro = true;
                    args.run_e2e = true;
                }
                "--quick" => {
                    args.frames = 30;
                    args.warmup_frames = 5;
                    if raw_loss_csv.is_none() {
                        raw_loss_csv = Some("0,2".to_string());
                    }
                }
                "--skip-micro" => args.run_micro = false,
                "--only-micro" => {
                    args.run_micro = true;
                    args.run_e2e = false;
                }
                "--protocol" => {
                    let v = next(&mut i, "--protocol")?;
                    args.protocol = match v.to_ascii_lowercase().as_str() {
                        "all" => ProtocolFilter::All,
                        "webrtc" => ProtocolFilter::WebRtc,
                        "rtsp-udp" | "rtsp_udp" => ProtocolFilter::RtspUdp,
                        "rtsp-tcp" | "rtsp_tcp" => ProtocolFilter::RtspTcp,
                        "srt" => ProtocolFilter::Srt,
                        other => {
                            return Err(format!(
                                "invalid --protocol '{other}' (expected all|webrtc|rtsp-udp|rtsp-tcp|srt)"
                            ))
                        }
                    };
                }
                "--security" => {
                    let v = next(&mut i, "--security")?;
                    args.security = match v.to_ascii_lowercase().as_str() {
                        "all" => SecurityFilter::All,
                        "open" => SecurityFilter::Open,
                        "pqc" | "zerotrust" | "zero-trust-pqc" => SecurityFilter::Pqc,
                        other => {
                            return Err(format!(
                                "invalid --security '{other}' (expected all|open|pqc)"
                            ))
                        }
                    };
                }
                "--loss" => {
                    raw_loss_csv = Some(next(&mut i, "--loss")?);
                }
                "--base-delay-ms" => {
                    let v = next(&mut i, "--base-delay-ms")?;
                    base_delay_override = Some(
                        v.parse::<f64>()
                            .map_err(|_| format!("invalid --base-delay-ms '{v}'"))?,
                    );
                }
                "--jitter-ms" => {
                    let v = next(&mut i, "--jitter-ms")?;
                    jitter_override = Some(
                        v.parse::<f64>()
                            .map_err(|_| format!("invalid --jitter-ms '{v}'"))?,
                    );
                }
                "--frames" => {
                    let v = next(&mut i, "--frames")?;
                    args.frames = v
                        .parse::<usize>()
                        .ok()
                        .filter(|&n| n > 0)
                        .ok_or_else(|| format!("invalid --frames '{v}' (must be > 0)"))?;
                }
                "--warmup-frames" => {
                    let v = next(&mut i, "--warmup-frames")?;
                    args.warmup_frames = v
                        .parse::<usize>()
                        .map_err(|_| format!("invalid --warmup-frames '{v}'"))?;
                }
                "--fps" => {
                    let v = next(&mut i, "--fps")?;
                    args.fps = v
                        .parse::<u32>()
                        .ok()
                        .filter(|&n| n > 0 && n <= 240)
                        .ok_or_else(|| format!("invalid --fps '{v}' (1..=240)"))?;
                }
                "--frame-bytes" => {
                    let v = next(&mut i, "--frame-bytes")?;
                    args.frame_bytes = v
                        .parse::<usize>()
                        .ok()
                        .filter(|&n| n >= 128)
                        .ok_or_else(|| format!("invalid --frame-bytes '{v}' (must be >= 128)"))?;
                }
                "--srt-latency-ms" => {
                    let v = next(&mut i, "--srt-latency-ms")?;
                    args.srt_latency_ms = v
                        .parse::<u32>()
                        .ok()
                        .filter(|&n| n >= 20)
                        .ok_or_else(|| format!("invalid --srt-latency-ms '{v}' (>= 20)"))?;
                }
                "--seed" => {
                    let v = next(&mut i, "--seed")?;
                    args.seed = if let Some(hex) = v.strip_prefix("0x") {
                        u64::from_str_radix(hex, 16)
                            .map_err(|_| format!("invalid hex --seed '{v}'"))?
                    } else {
                        v.parse::<u64>()
                            .map_err(|_| format!("invalid --seed '{v}'"))?
                    };
                }
                "--json" => {
                    args.json_out = Some(PathBuf::from(next(&mut i, "--json")?));
                }
                "--markdown" => {
                    args.markdown_out = Some(PathBuf::from(next(&mut i, "--markdown")?));
                }
                unknown => {
                    return Err(format!(
                        "unknown argument: {unknown} (use --help for usage)"
                    ));
                }
            }
            i += 1;
        }

        if let Some(csv) = raw_loss_csv {
            let mut profiles = Vec::new();
            for part in csv.split(',') {
                let trimmed = part.trim();
                if trimmed.is_empty() {
                    continue;
                }
                let loss_pct = trimmed
                    .parse::<f64>()
                    .ok()
                    .filter(|&v| (0.0..100.0).contains(&v))
                    .ok_or_else(|| format!("invalid loss percentage '{trimmed}'"))?;
                profiles.push(LossProfile::default_for_loss_pct(loss_pct));
            }
            if profiles.is_empty() {
                return Err("--loss must contain at least one percentage".to_string());
            }
            args.loss_profiles = profiles;
        }

        if base_delay_override.is_some() || jitter_override.is_some() {
            for p in &mut args.loss_profiles {
                if let Some(d) = base_delay_override {
                    p.base_delay_ms = d.max(0.0);
                }
                if let Some(j) = jitter_override {
                    p.jitter_ms = j.max(0.0);
                }
            }
        }

        Ok(args)
    }

    pub fn usage() -> &'static str {
        "KoeStream Benchmark Harness (koestream-bench)

USAGE:
  cargo run --release -p koestream-bench -- [OPTIONS]

OPTIONS:
  --all                    Run microbenchmarks + full E2E matrix (default)
  --protocol <name>        all | webrtc | rtsp-udp | rtsp-tcp | srt
  --security <mode>        all | open | pqc
  --loss <csv>             Comma-separated loss percentages (default: 0,2,5)
  --base-delay-ms <f64>    Override one-way propagation delay (ms)
  --jitter-ms <f64>        Override jitter amplitude (±ms)
  --frames <n>             Measured frames per scenario (default: 120)
  --warmup-frames <n>      Max warmup frames before measuring (default: 15)
  --fps <n>                Target send framerate (default: 30)
  --frame-bytes <n>        Target encoded frame payload bytes (default: 15360)
  --srt-latency-ms <n>     SRT tsbpd latency buffer in ms (default: 40)
  --seed <u64>             Deterministic PRNG seed (decimal or 0x hex)
  --quick                  Preset: 30 frames, 5 warmup, 0,2% loss
  --skip-micro             Skip microbenchmarks
  --only-micro             Run microbenchmarks only
  --json <path>            Write pretty JSON report to file
  --markdown <path>        Write Markdown report to file
  -h, --help               Show this help text"
    }
}

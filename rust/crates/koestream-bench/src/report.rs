use chrono::Utc;
use serde::{Deserialize, Serialize};

use crate::cli::BenchArgs;
use crate::metrics::ScenarioResult;
use crate::micro::MicroBenchResult;

/// Host hardware and toolchain metadata captured with every benchmark report.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct EnvironmentInfo {
    pub timestamp_utc: String,
    pub os: String,
    pub arch: String,
    pub logical_cpus: usize,
    pub package_version: String,
}

impl EnvironmentInfo {
    pub fn detect() -> Self {
        let logical_cpus = std::thread::available_parallelism()
            .map(|n| n.get())
            .unwrap_or(1);
        Self {
            timestamp_utc: Utc::now().to_rfc3339(),
            os: std::env::consts::OS.to_string(),
            arch: std::env::consts::ARCH.to_string(),
            logical_cpus,
            package_version: env!("CARGO_PKG_VERSION").to_string(),
        }
    }
}

/// Summary of the CLI parameters used to generate the benchmark report.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct BenchmarkConfigSummary {
    pub frames: usize,
    pub warmup_frames: usize,
    pub fps: u32,
    pub frame_bytes: usize,
    pub srt_latency_ms: u32,
    pub seed: u64,
}

impl From<&BenchArgs> for BenchmarkConfigSummary {
    fn from(args: &BenchArgs) -> Self {
        Self {
            frames: args.frames,
            warmup_frames: args.warmup_frames,
            fps: args.fps,
            frame_bytes: args.frame_bytes,
            srt_latency_ms: args.srt_latency_ms,
            seed: args.seed,
        }
    }
}

/// Complete machine-readable and human-readable benchmark report.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct BenchmarkReport {
    pub environment: EnvironmentInfo,
    pub config: BenchmarkConfigSummary,
    pub micro: Vec<MicroBenchResult>,
    pub e2e: Vec<ScenarioResult>,
    pub methodology: String,
}

impl BenchmarkReport {
    pub fn new(args: &BenchArgs, micro: Vec<MicroBenchResult>, e2e: Vec<ScenarioResult>) -> Self {
        Self {
            environment: EnvironmentInfo::detect(),
            config: BenchmarkConfigSummary::from(args),
            micro,
            e2e,
            methodology: "All E2E scenarios run real sender and receiver instances from `koestream-transport` over `127.0.0.1` loopback using synthetic H.264 Annex-B frames stamped with monotonic nanosecond clocks (1s GOP, 30 FPS default, 15 KB/frame). Zero-Trust PQC scenarios run the full TLS 1.3 `X25519MLKEM768` + OTP pairing + `X25519+ML-KEM-768` + `HMAC-SHA256` `/api/connect` handshake. Under packet-loss profiles, WebRTC (`str0m` NACK/RTX) and RTSP UDP drop real RTP/SRTP UDP datagrams deterministically; SRT (`srt-tokio` ARQ NAK) routes through `UdpImpairmentProxy` dropping only SRT Data packets (control packets receive base delay); RTSP TCP Interleaved emulates reliable TCP retransmission Head-of-Line stalls inline (`max(2 * base_delay, 8ms)`).".to_string(),
        }
    }

    /// Serializes the report as pretty-printed JSON.
    pub fn to_json_pretty(&self) -> Result<String, String> {
        serde_json::to_string_pretty(self).map_err(|e| format!("JSON serialization error: {e}"))
    }

    /// Formats the report as clean GitHub-Flavored Markdown tables.
    pub fn to_markdown(&self) -> String {
        let mut out = String::new();
        out.push_str("# KoeStream Benchmark Report\n\n");
        out.push_str(&format!(
            "- **Timestamp (UTC):** `{}`\n",
            self.environment.timestamp_utc
        ));
        out.push_str(&format!(
            "- **Host:** `{}` / `{}` ({} logical CPUs)\n",
            self.environment.os, self.environment.arch, self.environment.logical_cpus
        ));
        out.push_str(&format!(
            "- **Parameters:** `{}` measured frames/scenario @ `{} FPS`, `{} B`/frame, SRT latency `{} ms`, seed `0x{:016X}`\n\n",
            self.config.frames,
            self.config.fps,
            self.config.frame_bytes,
            self.config.srt_latency_ms,
            self.config.seed
        ));

        if !self.micro.is_empty() {
            out.push_str("## Microbenchmarks\n\n");
            out.push_str("| Benchmark | Category | Iterations | Mean (µs) | Ops/s | Throughput (MB/s) | Notes |\n");
            out.push_str("| :--- | :---: | :---: | :---: | :---: | :---: | :--- |\n");
            for m in &self.micro {
                let tp = m
                    .throughput_mb_s
                    .map(|v| format!("{v:.1}"))
                    .unwrap_or_else(|| "—".to_string());
                let note = m.note.as_deref().unwrap_or("—");
                out.push_str(&format!(
                    "| `{}` | {} | {} | {:.2} | {:.0} | {} | {} |\n",
                    m.name, m.category, m.iterations, m.mean_us, m.ops_per_sec, tp, note
                ));
            }
            out.push('\n');
        }

        if !self.e2e.is_empty() {
            out.push_str("## End-to-End Transport Matrix\n\n");
            out.push_str("| Protocol | Security | Loss (%) | Delay / Jitter (ms) | Sent / Recv | Delivery (%) | p50 (ms) | p95 (ms) | p99 (ms) | Jitter (ms) | Throughput (Mbps) |\n");
            out.push_str("| :--- | :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |\n");
            for r in &self.e2e {
                out.push_str(&format!(
                    "| **{}** | `{}` | {:.0}% | {:.1} / ±{:.1} | {} / {} | {:.1}% | {:.2} | {:.2} | {:.2} | {:.2} | {:.2} |\n",
                    r.protocol,
                    r.security_mode,
                    r.loss_pct,
                    r.base_delay_ms,
                    r.jitter_config_ms,
                    r.frames_sent,
                    r.frames_received,
                    r.recovery_rate_pct,
                    r.p50_ms,
                    r.p95_ms,
                    r.p99_ms,
                    r.jitter_ms,
                    r.effective_throughput_mbps
                ));
            }
            out.push('\n');
        }

        out.push_str("## Methodology\n\n");
        out.push_str(&self.methodology);
        out.push('\n');
        out
    }
}

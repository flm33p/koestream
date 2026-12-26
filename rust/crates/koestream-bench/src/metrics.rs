use serde::{Deserialize, Serialize};

/// Timestamp sample collected for a single delivered video frame.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct FrameSample {
    pub frame_id: u32,
    pub send_ns: u64,
    pub recv_ns: u64,
    pub bytes: usize,
}

impl FrameSample {
    pub fn latency_ms(&self) -> f64 {
        self.recv_ns.saturating_sub(self.send_ns) as f64 / 1_000_000.0
    }
}

/// Aggregated latency, jitter, throughput, and loss-recovery metrics for one E2E scenario.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ScenarioResult {
    pub protocol: String,
    pub security_mode: String,
    pub cipher_suite: String,
    pub loss_pct: f64,
    pub base_delay_ms: f64,
    pub jitter_config_ms: f64,
    pub frames_sent: usize,
    pub frames_received: usize,
    pub recovery_rate_pct: f64,
    pub p50_ms: f64,
    pub p95_ms: f64,
    pub p99_ms: f64,
    pub min_ms: f64,
    pub max_ms: f64,
    pub mean_ms: f64,
    pub jitter_ms: f64,
    pub effective_throughput_mbps: f64,
    pub packets_sent: u64,
    pub packets_received: u64,
    pub proxy_dropped_packets: u64,
    pub impairment_note: String,
}

/// Computes a linear-interpolated percentile (`0.0..=100.0`) on a slice of values.
pub fn percentile_ms(sorted: &[f64], pct: f64) -> f64 {
    if sorted.is_empty() {
        return 0.0;
    }
    if sorted.len() == 1 {
        return sorted[0];
    }
    let clamped = pct.clamp(0.0, 100.0);
    let rank = (clamped / 100.0) * (sorted.len() - 1) as f64;
    let lo = rank.floor() as usize;
    let hi = rank.ceil() as usize;
    if lo == hi {
        sorted[lo]
    } else {
        let frac = rank - lo as f64;
        sorted[lo] + (sorted[hi] - sorted[lo]) * frac
    }
}

/// Computes RFC 3550 §6.4.1 interarrival jitter (ms) over ordered frame samples.
///
/// $J_i = J_{i-1} + \frac{|D(i-1, i)| - J_{i-1}}{16}$
pub fn compute_rfc3550_jitter_ms(samples: &[FrameSample]) -> f64 {
    if samples.len() < 2 {
        return 0.0;
    }
    let mut jitter = 0.0_f64;
    for pair in samples.windows(2) {
        let s_prev = pair[0].send_ns as f64 / 1_000_000.0;
        let r_prev = pair[0].recv_ns as f64 / 1_000_000.0;
        let s_curr = pair[1].send_ns as f64 / 1_000_000.0;
        let r_curr = pair[1].recv_ns as f64 / 1_000_000.0;
        let d = ((r_curr - r_prev) - (s_curr - s_prev)).abs();
        jitter += (d - jitter) / 16.0;
    }
    jitter
}

impl ScenarioResult {
    #[allow(clippy::too_many_arguments)]
    pub fn from_samples(
        protocol: String,
        security_mode: String,
        cipher_suite: String,
        loss_pct: f64,
        base_delay_ms: f64,
        jitter_config_ms: f64,
        frames_sent: usize,
        mut samples: Vec<FrameSample>,
        packets_sent: u64,
        packets_received: u64,
        proxy_dropped_packets: u64,
        impairment_note: String,
    ) -> Self {
        samples.sort_by_key(|s| s.frame_id);
        let frames_received = samples.len();
        let recovery_rate_pct = if frames_sent > 0 {
            (frames_received as f64 / frames_sent as f64) * 100.0
        } else {
            0.0
        };

        let mut latencies: Vec<f64> = samples.iter().map(FrameSample::latency_ms).collect();
        latencies.sort_by(f64::total_cmp);

        let p50_ms = percentile_ms(&latencies, 50.0);
        let p95_ms = percentile_ms(&latencies, 95.0);
        let p99_ms = percentile_ms(&latencies, 99.0);
        let min_ms = latencies.first().copied().unwrap_or(0.0);
        let max_ms = latencies.last().copied().unwrap_or(0.0);
        let mean_ms = if latencies.is_empty() {
            0.0
        } else {
            latencies.iter().sum::<f64>() / latencies.len() as f64
        };
        let jitter_ms = compute_rfc3550_jitter_ms(&samples);

        let effective_throughput_mbps = if samples.len() >= 2 {
            let total_bytes: usize = samples.iter().map(|s| s.bytes).sum();
            let first_recv = samples.iter().map(|s| s.recv_ns).min().unwrap_or(0);
            let last_recv = samples.iter().map(|s| s.recv_ns).max().unwrap_or(0);
            let span_s = (last_recv.saturating_sub(first_recv) as f64) / 1_000_000_000.0;
            if span_s > 0.0 {
                (total_bytes as f64 * 8.0) / (span_s * 1_000_000.0)
            } else {
                0.0
            }
        } else {
            0.0
        };

        Self {
            protocol,
            security_mode,
            cipher_suite,
            loss_pct,
            base_delay_ms,
            jitter_config_ms,
            frames_sent,
            frames_received,
            recovery_rate_pct,
            p50_ms,
            p95_ms,
            p99_ms,
            min_ms,
            max_ms,
            mean_ms,
            jitter_ms,
            effective_throughput_mbps,
            packets_sent,
            packets_received,
            proxy_dropped_packets,
            impairment_note,
        }
    }
}

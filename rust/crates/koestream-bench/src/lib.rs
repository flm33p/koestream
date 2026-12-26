//! `koestream-bench` — Reproducible E2E latency/loss transport harness and
//! release-mode microbenchmark runner for KoeStream.

pub mod cli;
pub mod frames;
pub mod metrics;
pub mod micro;
pub mod report;
pub mod runner;

pub use cli::{BenchArgs, LossProfile, ProtocolFilter, SecurityFilter};
pub use frames::{build_stamped_frame, parse_stamped_frame, ParsedFrameStamp, STAMP_MAGIC};
pub use metrics::{compute_rfc3550_jitter_ms, percentile_ms, FrameSample, ScenarioResult};
pub use micro::{run_microbenchmarks, MicroBenchResult};
pub use report::{BenchmarkConfigSummary, BenchmarkReport, EnvironmentInfo};
pub use runner::{expand_scenarios, run_e2e_scenario, ScenarioSpec};

use std::fs;
use std::path::Path;

use koestream_bench::{
    expand_scenarios, run_e2e_scenario, run_microbenchmarks, BenchArgs, BenchmarkReport,
};

fn write_file_with_parents(path: &Path, contents: &str) -> Result<(), String> {
    if let Some(parent) = path.parent().filter(|p| !p.as_os_str().is_empty()) {
        fs::create_dir_all(parent)
            .map_err(|e| format!("failed to create directory '{}': {e}", parent.display()))?;
    }
    fs::write(path, contents).map_err(|e| format!("failed to write '{}': {e}", path.display()))
}

#[tokio::main]
async fn main() {
    let args = match BenchArgs::parse(std::env::args().skip(1)) {
        Ok(a) => a,
        Err(e) => {
            eprintln!("error: {e}\n");
            eprintln!("{}", BenchArgs::usage());
            std::process::exit(2);
        }
    };

    if args.show_help {
        println!("{}", BenchArgs::usage());
        return;
    }

    let micro = if args.run_micro {
        eprintln!("[koestream-bench] Running microbenchmarks...");
        run_microbenchmarks()
    } else {
        Vec::new()
    };

    let mut e2e = Vec::new();
    if args.run_e2e {
        let scenarios = expand_scenarios(&args);
        let total = scenarios.len();
        for (idx, spec) in scenarios.iter().enumerate() {
            eprintln!(
                "[koestream-bench] ({}/{total}) {} | {:?} | {:.0}% loss ({:.1}ms / ±{:.1}ms)...",
                idx + 1,
                spec.protocol_label,
                spec.security_mode,
                spec.loss_profile.loss_pct,
                spec.loss_profile.base_delay_ms,
                spec.loss_profile.jitter_ms
            );
            match run_e2e_scenario(spec).await {
                Ok(res) => {
                    eprintln!(
                        "  -> {}/{} ({:.1}%), p50={:.2}ms p95={:.2}ms p99={:.2}ms jitter={:.2}ms",
                        res.frames_received,
                        res.frames_sent,
                        res.recovery_rate_pct,
                        res.p50_ms,
                        res.p95_ms,
                        res.p99_ms,
                        res.jitter_ms
                    );
                    e2e.push(res);
                }
                Err(err) => {
                    eprintln!("  -> FAILED: {err}");
                    std::process::exit(1);
                }
            }
        }
    }

    let report = BenchmarkReport::new(&args, micro, e2e);
    let md = report.to_markdown();

    if let Some(ref json_path) = args.json_out {
        match report
            .to_json_pretty()
            .and_then(|j| write_file_with_parents(json_path, &j))
        {
            Ok(()) => eprintln!(
                "[koestream-bench] Wrote JSON report: {}",
                json_path.display()
            ),
            Err(e) => {
                eprintln!("error: {e}");
                std::process::exit(1);
            }
        }
    }

    if let Some(ref md_path) = args.markdown_out {
        match write_file_with_parents(md_path, &md) {
            Ok(()) => eprintln!(
                "[koestream-bench] Wrote Markdown report: {}",
                md_path.display()
            ),
            Err(e) => {
                eprintln!("error: {e}");
                std::process::exit(1);
            }
        }
    }

    println!("{md}");
}

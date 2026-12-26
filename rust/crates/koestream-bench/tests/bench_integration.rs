use koestream_bench::{
    build_stamped_frame, compute_rfc3550_jitter_ms, expand_scenarios, parse_stamped_frame,
    percentile_ms, run_e2e_scenario, BenchArgs, BenchmarkReport, FrameSample, ProtocolFilter,
    SecurityFilter,
};

#[test]
fn stamped_frame_roundtrip_and_no_emulation() {
    for is_key in [true, false] {
        let frame = build_stamped_frame(42, 0x0123_4567_89AB_CDEF, is_key, 15_360, 100_000);
        assert_eq!(frame.data.len(), 15_360);
        assert_eq!(frame.is_keyframe, is_key);

        let stamp = parse_stamped_frame(&frame.data).expect("stamp must parse");
        assert_eq!(stamp.frame_id, 42);
        assert_eq!(stamp.send_ns, 0x0123_4567_89AB_CDEF);
        assert_eq!(stamp.expected_len, 15_360);

        // Verify zero Annex-B start-code emulation inside payload after header.
        let header_end = if is_key { 23 } else { 5 };
        assert!(
            !frame.data[header_end..]
                .windows(3)
                .any(|w| w == [0x00, 0x00, 0x01]),
            "payload must not contain Annex-B start codes"
        );

        // Truncated frame must be rejected.
        assert!(parse_stamped_frame(&frame.data[..frame.data.len() - 1]).is_none());
    }
}

#[test]
fn metrics_percentiles_and_rfc3550_jitter() {
    let vals = vec![10.0, 20.0, 30.0, 40.0, 50.0];
    assert!((percentile_ms(&vals, 0.0) - 10.0).abs() < 1e-6);
    assert!((percentile_ms(&vals, 50.0) - 30.0).abs() < 1e-6);
    assert!((percentile_ms(&vals, 95.0) - 48.0).abs() < 1e-6);
    assert!((percentile_ms(&vals, 100.0) - 50.0).abs() < 1e-6);

    // Zero jitter on constant transit time.
    let constant = vec![
        FrameSample {
            frame_id: 0,
            send_ns: 0,
            recv_ns: 5_000_000,
            bytes: 15_360,
        },
        FrameSample {
            frame_id: 1,
            send_ns: 33_000_000,
            recv_ns: 38_000_000,
            bytes: 15_360,
        },
        FrameSample {
            frame_id: 2,
            send_ns: 66_000_000,
            recv_ns: 71_000_000,
            bytes: 15_360,
        },
    ];
    assert!(compute_rfc3550_jitter_ms(&constant).abs() < 1e-6);

    // Non-zero jitter when arrival spacing varies.
    let jittery = vec![
        FrameSample {
            frame_id: 0,
            send_ns: 0,
            recv_ns: 5_000_000,
            bytes: 15_360,
        },
        FrameSample {
            frame_id: 1,
            send_ns: 33_000_000,
            recv_ns: 54_000_000,
            bytes: 15_360,
        },
    ];
    assert!((compute_rfc3550_jitter_ms(&jittery) - 1.0).abs() < 1e-6);
}

#[test]
fn cli_parsing_and_report_formatting() {
    let args = BenchArgs::parse([
        "--protocol",
        "rtsp-udp",
        "--security",
        "open",
        "--loss",
        "0,2",
        "--frames",
        "10",
        "--quick",
    ])
    .expect("cli parse");
    assert_eq!(args.protocol, ProtocolFilter::RtspUdp);
    assert_eq!(args.security, SecurityFilter::Open);
    assert_eq!(args.loss_profiles.len(), 2);

    let scenarios = expand_scenarios(&args);
    assert_eq!(scenarios.len(), 2);

    let report = BenchmarkReport::new(&args, Vec::new(), Vec::new());
    let json = report.to_json_pretty().expect("json");
    assert!(json.contains("\"environment\""));
    let md = report.to_markdown();
    assert!(md.contains("# KoeStream Benchmark Report"));
}

#[tokio::test]
async fn e2e_smoke_all_protocols_open_zero_loss() {
    let args = BenchArgs::parse([
        "--protocol",
        "all",
        "--security",
        "open",
        "--loss",
        "0",
        "--frames",
        "10",
        "--warmup-frames",
        "10",
        "--fps",
        "30",
        "--skip-micro",
    ])
    .expect("smoke args");

    for spec in expand_scenarios(&args) {
        let res = run_e2e_scenario(&spec)
            .await
            .unwrap_or_else(|e| panic!("{} smoke failed: {e}", spec.protocol_label));
        assert!(
            res.frames_received >= 8,
            "{} expected >= 8/10 frames, got {}/{}",
            spec.protocol_label,
            res.frames_received,
            res.frames_sent
        );
    }
}

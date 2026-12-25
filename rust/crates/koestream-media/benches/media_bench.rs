use std::f64::consts::PI;

use criterion::{black_box, criterion_group, criterion_main, Criterion, Throughput};
use koestream_media::*;

fn synthetic_annex_b(size: usize, header: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(size + header.len());
    out.extend_from_slice(header);
    out.extend((0..size).map(|i| (i % 251) as u8));
    out
}

fn bench_rtp(c: &mut Criterion) {
    let mut group = c.benchmark_group("rtp");
    let size = 50 * 1024;
    group.throughput(Throughput::Bytes(size as u64));

    let h264 = H264Packetizer;
    let h264_frame = synthetic_annex_b(size, &[0, 0, 0, 1, 0x65]);
    group.bench_function("h264_fua_50kb", |b| {
        b.iter(|| {
            let pkts = h264.packetize(black_box(&h264_frame), 90_000, 1, 0, 1200, true);
            let out = h264.depacketize(black_box(&pkts));
            black_box(out.len());
        });
    });

    let h265 = H265Packetizer;
    let h265_frame = synthetic_annex_b(size, &[0, 0, 0, 1, 0x26, 0x01]);
    group.bench_function("h265_fu_50kb", |b| {
        b.iter(|| {
            let pkts = h265.packetize(black_box(&h265_frame), 90_000, 1, 0, 1200, true);
            let out = h265.depacketize(black_box(&pkts));
            black_box(out.len());
        });
    });

    let av1 = Av1Packetizer;
    let av1_frame = synthetic_annex_b(size, &[]);
    group.bench_function("av1_obu_50kb", |b| {
        b.iter(|| {
            let pkts = av1.packetize(black_box(&av1_frame), 90_000, 1, 0, 1200, true);
            let out = av1.depacketize(black_box(&pkts));
            black_box(out.len());
        });
    });

    group.finish();
}

fn bench_mpegts(c: &mut Criterion) {
    let mut group = c.benchmark_group("mpegts");
    let frame = EncodedVideoFrame {
        codec: VideoCodec::H264,
        is_keyframe: true,
        pts_us: 1_000_000,
        width: 1920,
        height: 1080,
        data: synthetic_annex_b(50 * 1024, &[0, 0, 0, 1, 0x65]),
    };
    group.throughput(Throughput::Bytes(frame.data.len() as u64));

    group.bench_function("mux_demux_50kb", |b| {
        b.iter(|| {
            let mut muxer = MpegTsMuxer::new(VideoCodec::H264, AudioCodec::Opus, 1);
            let ts = muxer.mux_video(black_box(&frame));
            let mut demuxer = MpegTsDemuxer::new();
            let mut items = demuxer.push_bytes(black_box(&ts)).unwrap();
            items.extend(demuxer.flush());
            black_box(items.len());
        });
    });

    group.finish();
}

fn bench_opus(c: &mut Criterion) {
    let mut group = c.benchmark_group("opus");
    let cfg = AudioConfig::default();
    let pcm: Vec<i16> = (0..960)
        .map(|i| ((2.0 * PI * 440.0 * i as f64 / 48_000.0).sin() * 16_000.0) as i16)
        .collect();
    let mut enc = OpusEncoderWrapper::new(cfg.clone()).unwrap();
    let mut dec = OpusDecoderWrapper::new(&cfg).unwrap();

    group.bench_function("encode_decode_20ms_48khz", |b| {
        b.iter(|| {
            let pkt = enc.encode(black_box(&pcm)).unwrap();
            let out = dec.decode(black_box(&pkt), false).unwrap();
            black_box(out.len());
        });
    });

    group.finish();
}

fn bench_color(c: &mut Criterion) {
    let mut group = c.benchmark_group("color");
    let w = 1920u32;
    let h = 1080u32;
    let y = vec![128u8; (w * h) as usize];
    let uv = vec![128u8; (w * h / 2) as usize];
    let mut dst = vec![0u8; (w * h * 4) as usize];
    group.throughput(Throughput::Bytes((w * h * 4) as u64));

    group.bench_function("nv12_to_rgba_1080p_scalar", |b| {
        b.iter(|| {
            nv12_to_rgba_scalar(
                black_box(&y),
                w,
                black_box(&uv),
                w,
                w,
                h,
                black_box(&mut dst),
            )
            .unwrap();
        });
    });

    group.bench_function("nv12_to_rgba_1080p_simd", |b| {
        b.iter(|| {
            nv12_to_rgba_simd(
                black_box(&y),
                w,
                black_box(&uv),
                w,
                w,
                h,
                black_box(&mut dst),
            )
            .unwrap();
        });
    });

    group.finish();
}

criterion_group!(benches, bench_rtp, bench_mpegts, bench_opus, bench_color);
criterion_main!(benches);

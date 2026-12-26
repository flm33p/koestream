use std::f64::consts::PI;
use std::hint::black_box;
use std::time::Instant;

use koestream_crypto::{
    build_pqc_client_config, build_pqc_server_config, generate_challenge_nonce,
    generate_self_signed_peer_cert, initiate_hybrid_handshake, sign_challenge,
    ChallengeAuthenticator, FrameType, MediaCipher, NodeIdentity, MAX_TRACKED_NONCES,
    MIN_PACKET_LEN,
};
use koestream_media::{
    nv12_to_rgba_scalar, nv12_to_rgba_simd, AudioCodec, AudioConfig, Av1Packetizer,
    EncodedVideoFrame, H264Packetizer, H265Packetizer, MpegTsDemuxer, MpegTsMuxer,
    OpusDecoderWrapper, OpusEncoderWrapper, RtpPacketizer, VideoCodec,
};
use rand::rngs::OsRng;
use rustls::pki_types::ServerName;
use rustls::{ClientConnection, ServerConnection};
use serde::{Deserialize, Serialize};
use x25519_dalek::{EphemeralSecret, PublicKey, StaticSecret};

/// Result for a single deterministic release-mode microbenchmark.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MicroBenchResult {
    pub name: String,
    pub category: String,
    pub iterations: u64,
    pub mean_us: f64,
    pub ops_per_sec: f64,
    pub throughput_mb_s: Option<f64>,
    pub note: Option<String>,
}

fn measure<F: FnMut()>(
    name: &str,
    category: &str,
    warmup: u64,
    iterations: u64,
    bytes_per_iter: Option<usize>,
    mut f: F,
) -> MicroBenchResult {
    for _ in 0..warmup {
        f();
    }
    let start = Instant::now();
    for _ in 0..iterations {
        f();
    }
    let elapsed_s = start.elapsed().as_secs_f64();
    let mean_us = (elapsed_s * 1_000_000.0) / iterations as f64;
    let ops_per_sec = if elapsed_s > 0.0 {
        iterations as f64 / elapsed_s
    } else {
        0.0
    };
    let throughput_mb_s = bytes_per_iter.map(|b| {
        if elapsed_s > 0.0 {
            (b as f64 * iterations as f64) / (1024.0 * 1024.0 * elapsed_s)
        } else {
            0.0
        }
    });
    MicroBenchResult {
        name: name.to_string(),
        category: category.to_string(),
        iterations,
        mean_us,
        ops_per_sec,
        throughput_mb_s,
        note: None,
    }
}

fn synthetic_annex_b(size: usize, header: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(size + header.len());
    out.extend_from_slice(header);
    out.extend((0..size).map(|i| (0x20 + (i % 0x70)) as u8));
    out
}

/// Runs the complete KoeStream crypto, RTP, MPEG-TS, Opus, and SIMD color microbenchmark suite.
pub fn run_microbenchmarks() -> Vec<MicroBenchResult> {
    let mut results = Vec::new();

    // 1. Handshakes: X25519 vs Hybrid X25519 + ML-KEM-768
    let responder_static = StaticSecret::random_from_rng(OsRng);
    let responder_pub = PublicKey::from(&responder_static);
    results.push(measure(
        "handshake/x25519_only",
        "crypto",
        50,
        500,
        None,
        || {
            let eph = EphemeralSecret::random_from_rng(OsRng);
            let eph_pub = PublicKey::from(&eph);
            let s1 = eph.diffie_hellman(black_box(&responder_pub));
            let s2 = responder_static.diffie_hellman(black_box(&eph_pub));
            black_box((s1.as_bytes(), s2.as_bytes()));
        },
    ));

    let bob = NodeIdentity::generate();
    let bob_pub = bob.public_keys();
    let ctx = b"koestream-bench";
    results.push(measure(
        "handshake/hybrid_x25519_mlkem768",
        "crypto",
        30,
        300,
        None,
        || {
            let (init, alice_keys) = initiate_hybrid_handshake(
                black_box(&bob_pub.x25519_pub),
                black_box(&bob_pub.mlkem768_ek),
                Some(black_box(&bob_pub.mlkem768_pub_hash)),
                black_box(ctx),
            )
            .expect("hybrid handshake init");
            let bob_keys = bob
                .complete_hybrid_handshake(&init, ctx)
                .expect("hybrid complete");
            black_box((alice_keys.master_key, bob_keys.master_key));
        },
    ));

    // 2. TLS 1.3 PQC (X25519MLKEM768) in-memory handshake
    let cert = generate_self_signed_peer_cert("bench-peer", &["127.0.0.1".into()])
        .expect("self-signed peer cert");
    let server_cfg = build_pqc_server_config(cert.cert_der.clone(), cert.key_der.to_vec())
        .expect("pqc server cfg");
    let client_cfg = build_pqc_client_config(Some(cert.cert_sha256)).expect("pqc client cfg");
    let mut wire = Vec::with_capacity(4096);
    results.push(measure(
        "tls/tls13_pqc_x25519mlkem768_handshake",
        "crypto",
        10,
        100,
        None,
        || {
            let server_name = ServerName::try_from("localhost").expect("localhost");
            let mut client = ClientConnection::new(client_cfg.clone(), server_name).expect("cli");
            let mut server = ServerConnection::new(server_cfg.clone()).expect("srv");
            for _ in 0..16 {
                if client.wants_write() {
                    wire.clear();
                    let _ = client.write_tls(&mut wire);
                    if !wire.is_empty() {
                        server.read_tls(&mut &wire[..]).expect("srv read");
                        server.process_new_packets().expect("srv proc");
                    }
                }
                if server.wants_write() {
                    wire.clear();
                    let _ = server.write_tls(&mut wire);
                    if !wire.is_empty() {
                        client.read_tls(&mut &wire[..]).expect("cli read");
                        client.process_new_packets().expect("cli proc");
                    }
                }
                if !client.is_handshaking() && !server.is_handshaking() {
                    break;
                }
            }
            black_box(client.negotiated_key_exchange_group().map(|g| g.name()));
        },
    ));

    // 3. HMAC-SHA256 challenge sign + verify
    let auth_key = [0x99u8; 32];
    let challenge = generate_challenge_nonce();
    let mut auth = ChallengeAuthenticator::new(MAX_TRACKED_NONCES);
    results.push(measure(
        "auth/hmac_sha256_challenge_sign_verify",
        "crypto",
        100,
        2_000,
        None,
        || {
            let sig = sign_challenge(
                black_box(&auth_key),
                black_box(&challenge),
                black_box("desktop-1"),
                black_box("/api/connect"),
            );
            auth.verify_response(
                &auth_key,
                &challenge,
                "desktop-1",
                "/api/connect",
                black_box(&sig),
                false,
            )
            .expect("hmac verify");
        },
    ));

    // 4. ChaCha20-Poly1305 AEAD encrypt + decrypt (15 KB & 50 KB)
    for (label, size) in [
        ("aead/chacha20poly1305_720p_15kb", 15 * 1024usize),
        ("aead/chacha20poly1305_1080p_50kb", 50 * 1024usize),
    ] {
        let payload = vec![0xA5u8; size];
        let mut tx = MediaCipher::new([0x33u8; 32]);
        let rx = MediaCipher::new([0x33u8; 32]);
        let mut packet_buf = Vec::with_capacity(size + MIN_PACKET_LEN);
        results.push(measure(label, "crypto", 50, 1_000, Some(size), || {
            if tx.needs_rekey() {
                tx.rekey([0x44u8; 32]);
            }
            tx.encrypt_media_frame_into(
                FrameType::VideoDelta,
                0,
                black_box(&payload),
                &mut packet_buf,
            )
            .expect("aead encrypt");
            let (_, clear) = rx
                .decrypt_media_frame_stateless(black_box(&packet_buf))
                .expect("aead decrypt");
            black_box(clear.len());
        }));
    }

    // 5. RTP packetization + depacketization (50 KB)
    let rtp_size = 50 * 1024usize;
    let h264 = H264Packetizer;
    let h264_frame = synthetic_annex_b(rtp_size, &[0, 0, 0, 1, 0x65]);
    results.push(measure(
        "rtp/h264_fua_50kb",
        "media",
        50,
        500,
        Some(rtp_size),
        || {
            let pkts = h264.packetize(black_box(&h264_frame), 90_000, 1, 0, 1200, true);
            let out = h264.depacketize(black_box(&pkts));
            black_box(out.len());
        },
    ));

    let h265 = H265Packetizer;
    let h265_frame = synthetic_annex_b(rtp_size, &[0, 0, 0, 1, 0x26, 0x01]);
    results.push(measure(
        "rtp/h265_fu_50kb",
        "media",
        50,
        500,
        Some(rtp_size),
        || {
            let pkts = h265.packetize(black_box(&h265_frame), 90_000, 1, 0, 1200, true);
            let out = h265.depacketize(black_box(&pkts));
            black_box(out.len());
        },
    ));

    let av1 = Av1Packetizer;
    let av1_frame = synthetic_annex_b(rtp_size, &[]);
    results.push(measure(
        "rtp/av1_obu_50kb",
        "media",
        50,
        500,
        Some(rtp_size),
        || {
            let pkts = av1.packetize(black_box(&av1_frame), 90_000, 1, 0, 1200, true);
            let out = av1.depacketize(black_box(&pkts));
            black_box(out.len());
        },
    ));

    // 6. MPEG-TS mux + demux (50 KB)
    let ts_frame = EncodedVideoFrame {
        codec: VideoCodec::H264,
        is_keyframe: true,
        pts_us: 1_000_000,
        width: 1920,
        height: 1080,
        data: synthetic_annex_b(rtp_size, &[0, 0, 0, 1, 0x65]),
    };
    let ts_len = ts_frame.data.len();
    results.push(measure(
        "mpegts/mux_demux_50kb",
        "media",
        20,
        200,
        Some(ts_len),
        || {
            let mut muxer = MpegTsMuxer::new(VideoCodec::H264, AudioCodec::Opus, 1);
            let ts = muxer.mux_video(black_box(&ts_frame));
            let mut demuxer = MpegTsDemuxer::new();
            let mut items = demuxer.push_bytes(black_box(&ts)).expect("ts demux");
            items.extend(demuxer.flush());
            black_box(items.len());
        },
    ));

    // 7. Opus 20ms 48 kHz encode + decode
    let audio_cfg = AudioConfig::default();
    let pcm: Vec<i16> = (0..960)
        .map(|i| ((2.0 * PI * 440.0 * i as f64 / 48_000.0).sin() * 16_000.0) as i16)
        .collect();
    let mut enc = OpusEncoderWrapper::new(audio_cfg.clone()).expect("opus enc");
    let mut dec = OpusDecoderWrapper::new(&audio_cfg).expect("opus dec");
    results.push(measure(
        "opus/encode_decode_20ms_48khz",
        "media",
        20,
        300,
        None,
        || {
            let pkt = enc.encode(black_box(&pcm)).expect("encode");
            let out = dec.decode(black_box(&pkt), false).expect("decode");
            black_box(out.len());
        },
    ));

    // 8. NV12 -> RGBA 1080p scalar vs SIMD
    let w = 1920u32;
    let h = 1080u32;
    let y = vec![128u8; (w * h) as usize];
    let uv = vec![128u8; (w * h / 2) as usize];
    let mut dst = vec![0u8; (w * h * 4) as usize];
    let rgba_bytes = dst.len();

    let scalar_res = measure(
        "color/nv12_to_rgba_1080p_scalar",
        "media",
        5,
        30,
        Some(rgba_bytes),
        || {
            nv12_to_rgba_scalar(
                black_box(&y),
                w,
                black_box(&uv),
                w,
                w,
                h,
                black_box(&mut dst),
            )
            .expect("scalar nv12");
        },
    );
    let scalar_us = scalar_res.mean_us;
    results.push(scalar_res);

    let mut simd_res = measure(
        "color/nv12_to_rgba_1080p_simd",
        "media",
        5,
        60,
        Some(rgba_bytes),
        || {
            nv12_to_rgba_simd(
                black_box(&y),
                w,
                black_box(&uv),
                w,
                w,
                h,
                black_box(&mut dst),
            )
            .expect("simd nv12");
        },
    );
    if simd_res.mean_us > 0.0 {
        let speedup = scalar_us / simd_res.mean_us;
        simd_res.note = Some(format!("{speedup:.2}x faster than scalar"));
    }
    results.push(simd_res);

    results
}

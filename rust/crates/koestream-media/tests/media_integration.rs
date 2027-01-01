use std::f64::consts::PI;
use std::sync::{Arc, Mutex};

use koestream_media::*;

fn make_h264_annex_b_frame() -> Vec<u8> {
    let mut out = Vec::new();
    // SPS (NAL type 7)
    out.extend_from_slice(&[0, 0, 0, 1, 0x67, 0x42, 0xE0, 0x1F, 0x95, 0x54]);
    // PPS (NAL type 8)
    out.extend_from_slice(&[0, 0, 0, 1, 0x68, 0xCE, 0x01, 0xA8]);
    // Large IDR slice (NAL type 5, 25 KB)
    out.extend_from_slice(&[0, 0, 0, 1, 0x65]);
    out.extend((0..25_000).map(|i| (i % 251) as u8));
    out
}

fn make_h265_annex_b_frame() -> Vec<u8> {
    let mut out = Vec::new();
    // VPS (type 32 -> 0x40), SPS (type 33 -> 0x42), PPS (type 34 -> 0x44)
    out.extend_from_slice(&[0, 0, 0, 1, 0x40, 0x01, 0x0C, 0x01]);
    out.extend_from_slice(&[0, 0, 0, 1, 0x42, 0x01, 0x01, 0x01]);
    out.extend_from_slice(&[0, 0, 0, 1, 0x44, 0x01, 0xC0, 0xF2]);
    // Large IDR_W_RADL (type 19 -> (19 << 1) = 0x26)
    out.extend_from_slice(&[0, 0, 0, 1, 0x26, 0x01]);
    out.extend((0..25_000).map(|i| ((i * 7) % 251) as u8));
    out
}

#[test]
fn rtp_header_and_codec_packetizers_round_trip() {
    // H.264 FU-A round-trip
    let h264 = H264Packetizer;
    let h264_frame = make_h264_annex_b_frame();
    let pkts = h264.packetize(&h264_frame, 90_000, 0x1122_3344, 10, 1200, true);
    assert!(pkts.len() > 20);
    assert!(pkts.last().unwrap().marker);
    for pkt in &pkts {
        let wire = pkt.encode();
        let decoded = RtpPacket::decode(&wire).unwrap();
        assert_eq!(&decoded, pkt);
    }
    assert_eq!(h264.depacketize(&pkts), h264_frame);

    // STAP-A
    let sps = &[0x67, 0x42, 0xE0, 0x1F];
    let pps = &[0x68, 0xCE, 0x01, 0xA8];
    let stap = h264.build_stap_a(&[sps, pps]);
    let stap_pkt = RtpPacket::new(96, false, 1, 0, 1, stap);
    let recovered = h264.depacketize(&[stap_pkt]);
    assert_eq!(
        recovered,
        [0, 0, 0, 1, 0x67, 0x42, 0xE0, 0x1F, 0, 0, 0, 1, 0x68, 0xCE, 0x01, 0xA8]
    );

    // H.265 FU round-trip
    let h265 = H265Packetizer;
    let h265_frame = make_h265_annex_b_frame();
    let pkts = h265.packetize(&h265_frame, 180_000, 0x5566_7788, 100, 1200, true);
    assert!(pkts.len() > 20);
    assert_eq!(h265.depacketize(&pkts), h265_frame);

    // AV1 OBU fragmentation + orphan continuation drop
    let av1 = Av1Packetizer;
    let av1_obu: Vec<u8> = (0..18_000).map(|i| (i % 253) as u8).collect();
    let pkts = av1.packetize(&av1_obu, 270_000, 0x99AA_BBCC, 500, 1200, true);
    assert!(pkts.len() >= 15);
    assert_eq!(av1.depacketize(&pkts), av1_obu);
    // Dropping the first packet yields an orphan Z=1 fragment which is skipped cleanly.
    let after_orphan = av1.depacketize(&pkts[1..]);
    assert!(after_orphan.is_empty());

    // Opus & PCM L16
    let opus = OpusPacketizer;
    let op_pkts = opus.packetize(b"opus-frame-bytes", 48_000, 1, 1, 1200, false);
    assert_eq!(opus.depacketize(&op_pkts), b"opus-frame-bytes");
    assert!(opus.sdp_attributes(None, 128_000, 30)[0].contains("opus/48000"));

    let pcm = PcmRtpPacketizer { channels: 1 };
    let pcm_bytes: Vec<u8> = (0..1920).map(|i| (i % 256) as u8).collect();
    let pcm_pkts = pcm.packetize(&pcm_bytes, 48_000, 2, 1, 1200, false);
    assert_eq!(pcm_pkts.len(), 2);
    assert_eq!(pcm.depacketize(&pcm_pkts), pcm_bytes);
}

#[test]
fn mpegts_mux_demux_round_trip_with_leading_garbage() {
    let mut muxer = MpegTsMuxer::new(VideoCodec::H264, AudioCodec::Opus, 1);
    let keyframe = EncodedVideoFrame {
        codec: VideoCodec::H264,
        is_keyframe: true,
        pts_us: 1_000_000,
        width: 1280,
        height: 720,
        data: make_h264_annex_b_frame(),
    };
    let delta = EncodedVideoFrame {
        codec: VideoCodec::H264,
        is_keyframe: false,
        pts_us: 1_033_333,
        width: 1280,
        height: 720,
        data: vec![0, 0, 0, 1, 0x41, 0x9A, 0x01, 0x02, 0x03, 0x04],
    };
    let audio = EncodedAudioFrame {
        codec: AudioCodec::Opus,
        sample_rate: 48_000,
        channels: 1,
        pts_us: 1_020_000,
        data: vec![0xFC, 0x11, 0x22, 0x33, 0x44, 0x55],
    };

    let mut stream = vec![0xDE, 0xAD, 0xBE, 0xEF, 0x12]; // Leading garbage bytes
    stream.extend_from_slice(&muxer.mux_video(&keyframe));
    stream.extend_from_slice(&muxer.mux_audio(&audio));
    stream.extend_from_slice(&muxer.mux_video(&delta));

    let mut demuxer = MpegTsDemuxer::new();
    let mut items = demuxer.push_bytes(&stream).unwrap();
    items.extend(demuxer.flush());

    assert_eq!(items.len(), 3);

    // Verify immediate emission of a single bounded 15 KB frame without flush() or next frame.
    let single_15kb = EncodedVideoFrame {
        codec: VideoCodec::H264,
        is_keyframe: true,
        pts_us: 2_000_000,
        width: 1280,
        height: 720,
        data: {
            let mut d = vec![0, 0, 0, 1, 0x65];
            d.extend((0..15_360).map(|i| (0x20 + (i % 96)) as u8));
            d
        },
    };
    let mut mux_single = MpegTsMuxer::new(VideoCodec::H264, AudioCodec::Opus, 1);
    let ts_single = mux_single.mux_video(&single_15kb);
    let mut demux_single = MpegTsDemuxer::new();
    let immediate = demux_single.push_bytes(&ts_single).unwrap();
    assert_eq!(
        immediate.len(),
        1,
        "bounded 15 KB PES must emit immediately without waiting for flush or next frame"
    );
    match &immediate[0] {
        DemuxedPacket::Video(v) => assert_eq!(v.data, single_15kb.data),
        DemuxedPacket::Audio(_) => panic!("expected video packet"),
    }
    let mut videos = Vec::new();
    let mut audios = Vec::new();
    for item in &items {
        match item {
            DemuxedPacket::Video(v) => videos.push(v),
            DemuxedPacket::Audio(a) => audios.push(a),
        }
    }
    assert_eq!(videos.len(), 2);
    assert_eq!(audios.len(), 1);

    let v0 = videos[0];
    assert_eq!(v0.codec, VideoCodec::H264);
    assert!(v0.is_keyframe);
    assert!((v0.pts_us - 1_000_000).abs() <= 20);
    assert_eq!(v0.data, keyframe.data);

    let v1 = videos[1];
    assert_eq!(v1.codec, VideoCodec::H264);
    assert!(!v1.is_keyframe);
    assert!((v1.pts_us - 1_033_333).abs() <= 20);
    assert_eq!(v1.data, delta.data);

    let a0 = audios[0];
    assert_eq!(a0.codec, AudioCodec::Opus);
    assert!((a0.pts_us - 1_020_000).abs() <= 20);
    assert_eq!(a0.data, audio.data);
}

#[test]
fn opus_and_pcm_audio_round_trip() {
    for duration in [AudioFrameDuration::Ms10, AudioFrameDuration::Ms20] {
        let cfg = AudioConfig {
            codec: AudioCodec::Opus,
            sample_rate: 48_000,
            channels: 1,
            bitrate_bps: 128_000,
            frame_duration: duration,
            inband_fec: true,
            expected_packet_loss_pct: 5,
        };
        let n = duration.samples_per_channel();
        let pcm_in: Vec<i16> = (0..n)
            .map(|i| ((2.0 * PI * 440.0 * i as f64 / 48_000.0).sin() * 16_000.0) as i16)
            .collect();

        let mut enc = OpusEncoderWrapper::new(cfg.clone()).unwrap();
        let mut dec = OpusDecoderWrapper::new(&cfg).unwrap();

        // Warm up one frame then check round-trip RMS.
        let pkt = enc.encode(&pcm_in).unwrap();
        assert!(!pkt.is_empty());
        let decoded = dec.decode(&pkt, false).unwrap();
        assert_eq!(decoded.len(), n);

        let pkt2 = enc.encode(&pcm_in).unwrap();
        let decoded2 = dec.decode(&pkt2, false).unwrap();
        assert!(compute_vu_rms(&decoded2) > 0.1);

        let plc = dec.decode_plc().unwrap();
        assert_eq!(plc.len(), n);
    }

    // Lossless PCM 48 kHz passthrough
    let pcm_cfg = AudioConfig {
        codec: AudioCodec::Pcm48k,
        ..AudioConfig::default()
    };
    let samples = vec![0i16, 1000, -1000, 32767, -32768];
    let mut enc = AudioEncoder::new(pcm_cfg.clone()).unwrap();
    let mut dec = AudioDecoder::new(&pcm_cfg).unwrap();
    let bytes = enc.encode(&samples).unwrap();
    assert_eq!(dec.decode(&bytes, false).unwrap(), samples);

    assert_eq!(compute_vu_rms(&[0; 480]), 0.0);
    assert!(compute_vu_rms(&[32_000; 480]) > 0.9);
}

#[test]
fn simd_color_conversion_and_transforms() {
    let w = 64u32;
    let h = 36u32;
    let y_plane: Vec<u8> = (0..(w * h)).map(|i| (16 + (i % 200)) as u8).collect();
    let uv_plane: Vec<u8> = (0..(w * h / 2)).map(|i| (64 + (i % 128)) as u8).collect();

    let mut rgba_simd = vec![0u8; (w * h * 4) as usize];
    let mut rgba_scalar = vec![0u8; (w * h * 4) as usize];

    nv12_to_rgba_simd(&y_plane, w, &uv_plane, w, w, h, &mut rgba_simd).unwrap();
    nv12_to_rgba_scalar(&y_plane, w, &uv_plane, w, w, h, &mut rgba_scalar).unwrap();

    for (a, b) in rgba_simd.iter().zip(rgba_scalar.iter()) {
        assert!(
            (*a as i32 - *b as i32).abs() <= 4,
            "SIMD vs scalar diverged: {a} vs {b}"
        );
    }

    let mut yuyv = vec![0u8; (w * h * 2) as usize];
    rgba_to_yuyv_simd(&rgba_simd, w, h, &mut yuyv).unwrap();
    assert_eq!(yuyv.len(), (w * h * 2) as usize);

    let mut out_y = vec![0u8; (w * h) as usize];
    let mut out_uv = vec![0u8; (w * h / 2) as usize];
    rgba_to_nv12_simd(&rgba_simd, w, h, &mut out_y, &mut out_uv).unwrap();

    // Rotate 90 degrees + mirror
    let mut rotated = vec![0u8; (w * h * 4) as usize];
    let (rw, rh) = transform_rgba(&rgba_simd, w, h, Rotation::Deg90, true, &mut rotated).unwrap();
    assert_eq!((rw, rh), (h, w));

    // Downscale
    let mut scaled = Vec::new();
    let (sw, sh) = downscale_rgba_nearest(&rgba_simd, w, h, 32, 32, &mut scaled).unwrap();
    assert_eq!((sw, sh), (32, 18));
}

#[test]
fn preview_ring_buffer_and_ingress_sink() {
    let preview = PreviewRingBuffer::new(false, 60, 32, 32);
    let rgba = vec![0x80u8; 64 * 36 * 4];
    assert!(!preview.publish_rgba(&rgba, 64, 36, 1000));
    assert!(preview.take_latest().is_none());

    preview.set_enabled(true);
    assert!(preview.publish_rgba(&rgba, 64, 36, 2000));
    let frame = preview.take_latest().unwrap();
    assert_eq!((frame.width, frame.height), (32, 18));
    assert_eq!(frame.pts_us, 2000);

    // Re-enabling preview must reset throttle so the first frame after tab switch arrives immediately.
    let slow_preview = PreviewRingBuffer::new(true, 1, 32, 32);
    assert!(slow_preview.publish_rgba(&rgba, 64, 36, 3000));
    let _ = slow_preview.take_latest();
    assert!(!slow_preview.publish_rgba(&rgba, 64, 36, 3001));
    slow_preview.set_enabled(false);
    slow_preview.set_enabled(true);
    assert!(slow_preview.publish_rgba(&rgba, 64, 36, 3002));

    // MediaIngressSink dispatch
    struct TestSink {
        videos: Mutex<usize>,
        audios: Mutex<usize>,
    }
    impl MediaIngressSink for TestSink {
        fn on_video_nalu(&self, _frame: EncodedVideoFrame) {
            *self.videos.lock().unwrap() += 1;
        }
        fn on_audio_pcm(&self, _pts_us: i64, _sr: u32, _ch: u8, _pcm: &[i16]) {
            *self.audios.lock().unwrap() += 1;
        }
    }

    let sink = Arc::new(TestSink {
        videos: Mutex::new(0),
        audios: Mutex::new(0),
    });
    set_media_ingress_sink(sink.clone());
    dispatch_video_nalu(EncodedVideoFrame {
        codec: VideoCodec::H264,
        is_keyframe: true,
        pts_us: 0,
        width: 1280,
        height: 720,
        data: vec![0, 0, 0, 1, 0x65],
    });
    dispatch_audio_pcm(0, 48_000, 1, &[0i16; 960]);
    clear_media_ingress_sink();

    assert_eq!(*sink.videos.lock().unwrap(), 1);
    assert_eq!(*sink.audios.lock().unwrap(), 1);
}

#[cfg(target_os = "windows")]
#[test]
fn windows_native_cpp_ffi_smoke_test() {
    use koestream_media::platform::windows::{WindowsAudioOutput, WindowsVideoDecoder};
    assert!(WindowsVideoDecoder::is_codec_supported(VideoCodec::H264));
    let outputs = WindowsAudioOutput::list_outputs().expect("WASAPI list_outputs must succeed");
    let _ = outputs;
}

#[test]
fn rtp_video_assembler_handles_in_order_nack_and_incomplete_eviction() {
    let h264 = H264Packetizer;
    let mut frame = vec![0, 0, 0, 1, 0x67, 0x42, 0xE0, 0x1F];
    frame.extend_from_slice(&[0, 0, 0, 1, 0x68, 0xCE, 0x01, 0xA8]);
    frame.extend_from_slice(&[0, 0, 0, 1, 0x65]);
    frame.extend((0..15_360).map(|i| (0x20 + (i % 100)) as u8));

    // 1. In-order multi-packet FU-A reassembly across u16::MAX wraparound.
    let pkts = h264.packetize(&frame, 90_000, 0x1111_2222, u16::MAX - 3, 1200, true);
    assert!(pkts.len() > 10);
    let mut assembler = RtpVideoAssembler::new();
    let mut assembled = None;
    for pkt in &pkts {
        if let Some(done) = assembler.push(pkt.clone(), VideoCodec::H264, &h264) {
            assembled = Some(done);
        }
    }
    let done = assembled.expect("in-order 15 KB frame must reassemble");
    assert!(done.is_keyframe);
    assert_eq!(done.data, frame);

    // 2. Late middle packet arriving AFTER marker (simulating WebRTC NACK/RTX recovery).
    let pkts_nack = h264.packetize(&frame, 180_000, 0x1111_2222, 100, 1200, true);
    let delayed_idx = pkts_nack.len() / 2;
    let mut assembler = RtpVideoAssembler::new();
    for (idx, pkt) in pkts_nack.iter().enumerate() {
        if idx == delayed_idx {
            continue;
        }
        assert!(
            assembler
                .push(pkt.clone(), VideoCodec::H264, &h264)
                .is_none(),
            "incomplete frame must not emit before NACKed packet arrives"
        );
    }
    let recovered = assembler
        .push(pkts_nack[delayed_idx].clone(), VideoCodec::H264, &h264)
        .expect("frame must emit when NACKed packet arrives");
    assert_eq!(recovered.data, frame);
    assert_eq!(assembler.dropped_incomplete_frames(), 0);

    // 3. Incomplete frame (missing FU-A start packet with S=1) is never emitted and gets evicted.
    let mut idr_only = vec![0, 0, 0, 1, 0x65];
    idr_only.extend((0..15_360).map(|i| (0x20 + (i % 100)) as u8));
    let idr_pkts = h264.packetize(&idr_only, 270_000, 0x1111_2222, 300, 1200, true);
    assert!(idr_pkts.len() > 2);
    let mut assembler = RtpVideoAssembler::new();
    for pkt in idr_pkts.iter().skip(1) {
        assert!(assembler
            .push(pkt.clone(), VideoCodec::H264, &h264)
            .is_none());
    }
    // Push 9 subsequent complete small frames to trigger eviction.
    let small = vec![0, 0, 0, 1, 0x41, 0x9A, 0x11, 0x22];
    for i in 1..=9u32 {
        let p = h264.packetize(
            &small,
            180_000 + i * 3000,
            0x1111_2222,
            500 + i as u16,
            1200,
            false,
        );
        assert!(assembler
            .push(p[0].clone(), VideoCodec::H264, &h264)
            .is_some());
    }
    assert!(assembler.dropped_incomplete_frames() >= 1);
}

#[cfg(target_os = "windows")]
#[test]
fn windows_wasapi_vbcable_smoke_test() {
    use koestream_media::platform::windows::WindowsAudioOutput;
    use koestream_media::AudioOutputSink;

    let outputs = WindowsAudioOutput::list_outputs().expect("list_outputs");
    assert!(
        outputs
            .iter()
            .all(|o| !o.name.to_ascii_lowercase().contains("16ch")),
        "16ch virtual endpoints must be excluded from list_outputs"
    );

    if let Some(cable) = outputs
        .iter()
        .find(|o| o.name.to_ascii_lowercase().contains("cable input"))
    {
        let mut out = WindowsAudioOutput;
        out.open(&cable.id, 48_000, 1)
            .expect("open CABLE Input with mono 48kHz PCM");
        let samples = vec![4000i16; 960];
        let vu = out.push_pcm(&samples, 1.0);
        assert!(vu > 0.0);
        out.close();
    }
}

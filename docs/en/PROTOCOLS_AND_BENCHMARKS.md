# KoeStream — Protocols, RTP Codecs & Benchmarks

🌐 **Language:** [**🇬🇧 English**](PROTOCOLS_AND_BENCHMARKS.md) | [**🇪🇸 Español**](../es/PROTOCOLS_AND_BENCHMARKS.md)

## 1. Multi-Protocol Engine (Rust `koestream-transport` + `koestream-media`)

KoeStream's networking, cryptography, media framing, and benchmarking core lives in the Rust workspace (`rust/crates/*`). The transport layer implements **3 real streaming protocols** over a shared `MediaTransport` trait (`rust/crates/koestream-transport/src/traits.rs`), supporting both **Open / External-Compatible Mode** and **Zero-Trust Post-Quantum Encrypted Mode** (`X25519 + ML-KEM-768` hybrid KEM, `TLS 1.3 X25519MLKEM768`, `HMAC-SHA256` challenge-response, and `ChaCha20-Poly1305` AEAD):

| Protocol | Rust Stack | Standard / RFC | Open Mode URI | Zero-Trust PQC URI | Loss Recovery |
| :--- | :--- | :---: | :--- | :--- | :--- |
| **WebRTC** *(WHEP Pull)* | `str0m` (sans-I/O ICE + DTLS-SRTP) | `RFC 8825`, `RFC 8866`, `RFC 8827` | `http://<IP>:8768/whep` | `koestream+webrtc://<IP>:8765` | RTCP NACK + RTX + BWE (`AdaptiveGcc` / `FixedLanBitrate`) |
| **RTSP 1.0 / 2.0** *(Pull & USB)* | Custom Rust state machine + SDP | `RFC 2326`, `RFC 7826`, `RFC 8866` | `rtsp://<IP>:8554/live` | `rtsps://<IP>:8554/live` | UDP Unicast (no ARQ, lowest jitter) / TCP Interleaved `$` (reliable) |
| **SRT** *(Listener Server)* | `srt-tokio` + ISO 13818-1 MPEG-TS | `draft-sharabayko-srt` | `srt://<IP>:9000?mode=caller&latency=40` | `koestream+srt://<IP>:9000` | TSBPD + ARQ NAK + `TLPKTDROP` |

---

## 2. Media Framing & Codecs (`koestream-media`)

All RTP packetizers implement the `RtpPacketizer` trait (`rust/crates/koestream-media/src/rtp.rs`), paired with the bounded, wraparound-safe stateful `RtpVideoAssembler` for multi-packet video frames (including out-of-order / NACK-retransmitted packets arriving after `marker`):

| Codec | Rust Implementation | Standard | Implemented Modes |
| :--- | :--- | :---: | :--- |
| **H.264 (AVC)** | `H264Packetizer` | **RFC 6184** | Single NAL Unit (1–23), `STAP-A` aggregation (24), `FU-A` fragmentation (28) |
| **H.265 (HEVC)** | `H265Packetizer` | **RFC 7798** | 2-byte HEVC header, Single NAL, `AP` (48), `FU` (49) |
| **AV1** | `Av1Packetizer` | **IETF AV1-RTP** | 1-byte aggregation header (`Z`, `Y`, `W`, `N`) + `leb128` OBU framing |
| **Opus Audio** | `OpusPacketizer` + `opus-pure` (MIT) | **RFC 7587** | Fullband 48 kHz, `10 ms` / `20 ms`, `64–256 kbps`, in-band FEC |
| **PCM 48 kHz** | `PcmRtpPacketizer` | **RFC 3551 `L16`** | Uncompressed 48 kHz 16-bit PCM for ultra-low-latency USB/LAN |
| **MPEG-TS** | `MpegTsMuxer` / `MpegTsDemuxer` | **ISO/IEC 13818-1** | 188-byte packets, PAT/PMT with MPEG-2 CRC-32, immediate bounded-PES emission |

---

## 3. Measured Benchmarks (`koestream-bench`)

Raw artifacts: [**latest.md**](../benchmarks/latest.md) | [**latest.json**](../benchmarks/latest.json)

- **Timestamp (UTC):** `2026-12-26T12:08:36.230848900+00:00`
- **Host:** `windows` / `x86_64` (16 logical CPUs)
- **Parameters:** `120` measured frames/scenario @ `30 FPS`, `15360 B`/frame, SRT latency `40 ms`, seed `0x4B4F455354524541`

### 3.1 Microbenchmarks

| Benchmark | Category | Iterations | Mean (µs) | Ops/s | Throughput (MB/s) | Notes |
| :--- | :---: | :---: | :---: | :---: | :---: | :--- |
| `handshake/x25519_only` | crypto | 500 | 63.97 | 15633 | — | — |
| `handshake/hybrid_x25519_mlkem768` | crypto | 300 | 129.18 | 7741 | — | — |
| `tls/tls13_pqc_x25519mlkem768_handshake` | crypto | 100 | 341.31 | 2930 | — | — |
| `auth/hmac_sha256_challenge_sign_verify` | crypto | 2000 | 0.39 | 2586318 | — | — |
| `aead/chacha20poly1305_720p_15kb` | crypto | 1000 | 22.47 | 44498 | 651.8 | — |
| `aead/chacha20poly1305_1080p_50kb` | crypto | 1000 | 72.80 | 13736 | 670.7 | — |
| `rtp/h264_fua_50kb` | media | 500 | 46.58 | 21467 | 1048.2 | — |
| `rtp/h265_fu_50kb` | media | 500 | 38.05 | 26281 | 1283.3 | — |
| `rtp/av1_obu_50kb` | media | 500 | 2.85 | 350312 | 17105.1 | — |
| `mpegts/mux_demux_50kb` | media | 200 | 96.79 | 10332 | 504.5 | — |
| `opus/encode_decode_20ms_48khz` | media | 300 | 55.50 | 18019 | — | — |
| `color/nv12_to_rgba_1080p_scalar` | media | 30 | 3553.92 | 281 | 2225.8 | — |
| `color/nv12_to_rgba_1080p_simd` | media | 60 | 155.11 | 6447 | 50996.5 | 22.91x faster than scalar |

### 3.2 End-to-End Transport Matrix (`127.0.0.1` Loopback)

| Protocol | Security | Loss (%) | Delay / Jitter (ms) | Sent / Recv | Delivery (%) | p50 (ms) | p95 (ms) | p99 (ms) | Jitter (ms) | Throughput (Mbps) |
| :--- | :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| **WebRTC** | `Open` | 0% | 0.0 / ±0.0 | 120 / 120 | 100.0% | 0.24 | 0.35 | 15.64 | 0.86 | 2.64 |
| **WebRTC** | `Open` | 2% | 2.0 / ±1.5 | 120 / 120 | 100.0% | 3.54 | 50.66 | 81.19 | 23.14 | 2.68 |
| **WebRTC** | `Open` | 5% | 4.0 / ±3.0 | 120 / 120 | 100.0% | 68.78 | 362.44 | 388.31 | 16.63 | 2.81 |
| **WebRTC** | `ZeroTrustPqc` | 0% | 0.0 / ±0.0 | 120 / 120 | 100.0% | 0.32 | 0.46 | 15.65 | 0.86 | 2.65 |
| **WebRTC** | `ZeroTrustPqc` | 2% | 2.0 / ±1.5 | 120 / 120 | 100.0% | 3.60 | 65.64 | 94.47 | 11.57 | 2.68 |
| **WebRTC** | `ZeroTrustPqc` | 5% | 4.0 / ±3.0 | 120 / 119 | 99.2% | 156.94 | 430.10 | 452.39 | 21.35 | 2.89 |
| **RTSP-UDP** | `Open` | 0% | 0.0 / ±0.0 | 120 / 120 | 100.0% | 0.20 | 0.28 | 0.34 | 0.05 | 2.64 |
| **RTSP-UDP** | `Open` | 2% | 2.0 / ±1.5 | 120 / 98 | 81.7% | 3.48 | 3.58 | 3.63 | 0.14 | 2.17 |
| **RTSP-UDP** | `Open` | 5% | 4.0 / ±3.0 | 120 / 66 | 55.0% | 6.80 | 7.06 | 7.08 | 0.43 | 1.48 |
| **RTSP-UDP** | `ZeroTrustPqc` | 0% | 0.0 / ±0.0 | 120 / 120 | 100.0% | 0.22 | 0.29 | 0.35 | 0.04 | 2.64 |
| **RTSP-UDP** | `ZeroTrustPqc` | 2% | 2.0 / ±1.5 | 120 / 90 | 75.0% | 3.46 | 3.60 | 3.62 | 0.24 | 1.98 |
| **RTSP-UDP** | `ZeroTrustPqc` | 5% | 4.0 / ±3.0 | 120 / 58 | 48.3% | 6.79 | 7.04 | 7.06 | 0.27 | 1.29 |
| **RTSP-TCP** | `Open` | 0% | 0.0 / ±0.0 | 120 / 120 | 100.0% | 0.16 | 0.23 | 0.26 | 0.04 | 2.64 |
| **RTSP-TCP** | `Open` | 2% | 2.0 / ±1.5 | 120 / 120 | 100.0% | 3.51 | 11.34 | 18.86 | 2.64 | 2.65 |
| **RTSP-TCP** | `Open` | 5% | 4.0 / ±3.0 | 120 / 120 | 100.0% | 9.62 | 23.11 | 33.99 | 6.71 | 2.66 |
| **RTSP-TCP** | `ZeroTrustPqc` | 0% | 0.0 / ±0.0 | 120 / 120 | 100.0% | 0.18 | 0.26 | 0.30 | 0.04 | 2.64 |
| **RTSP-TCP** | `ZeroTrustPqc` | 2% | 2.0 / ±1.5 | 120 / 120 | 100.0% | 3.51 | 10.91 | 11.49 | 4.35 | 2.65 |
| **RTSP-TCP** | `ZeroTrustPqc` | 5% | 4.0 / ±3.0 | 120 / 120 | 100.0% | 7.04 | 22.18 | 26.79 | 5.48 | 2.65 |
| **SRT** | `Open` | 0% | 0.0 / ±0.0 | 120 / 120 | 100.0% | 46.81 | 47.87 | 48.07 | 0.79 | 2.65 |
| **SRT** | `Open` | 2% | 2.0 / ±1.5 | 120 / 116 | 96.7% | 43.38 | 47.74 | 57.51 | 3.68 | 3.02 |
| **SRT** | `Open` | 5% | 4.0 / ±3.0 | 120 / 119 | 99.2% | 44.78 | 58.53 | 59.72 | 5.93 | 3.21 |
| **SRT** | `ZeroTrustPqc` | 0% | 0.0 / ±0.0 | 120 / 120 | 100.0% | 46.80 | 47.59 | 48.09 | 0.80 | 2.65 |
| **SRT** | `ZeroTrustPqc` | 2% | 2.0 / ±1.5 | 120 / 120 | 100.0% | 46.19 | 47.90 | 50.48 | 1.88 | 2.86 |
| **SRT** | `ZeroTrustPqc` | 5% | 4.0 / ±3.0 | 120 / 119 | 99.2% | 44.98 | 55.69 | 59.41 | 2.92 | 3.12 |

---

## 4. Methodology & Reproducibility

- **Scope:** All E2E numbers measure real sender and receiver instances from `koestream-transport` over `127.0.0.1` loopback using synthetic H.264 Annex-B frames stamped with monotonic nanosecond clocks (`1s` GOP, `30 FPS`, `15,360 B`/frame). Camera capture, hardware encoding/decoding, and display scanout are excluded so protocol and cryptographic overhead are isolated cleanly.
- **Impairment Simulation:** Under `2%` and `5%` loss profiles, delay and jitter use the sub-millisecond `DelayedUdpSender` scheduler (avoiding Windows' coarse `15.625 ms` `tokio::time::sleep` timer quantum).
  - **WebRTC (`str0m` NACK/RTX)** and **RTSP-UDP** deterministically drop real SRTP/RTP UDP datagrams on the server transmit path.
  - **SRT (`srt-tokio` ARQ NAK)** routes through `UdpImpairmentProxy`, dropping only SRT Data packets while delivering SRT Control packets (handshake, ACK, NAK) with base propagation delay.
  - **RTSP-TCP Interleaved** emulates reliable TCP retransmission Head-of-Line stalls in a strict FIFO queue (`max(2 * base_delay, 8 ms)` per simulated dropped segment).
- **Reproduce:**

```bash
# Full micro + 24-scenario E2E benchmark matrix
cargo run --release --manifest-path rust/Cargo.toml -p koestream-bench -- --all

# Criterion microbenchmarks (koestream-crypto & koestream-media)
cargo bench --manifest-path rust/Cargo.toml --workspace
```

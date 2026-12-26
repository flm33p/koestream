# KoeStream Benchmark Report

- **Timestamp (UTC):** `2026-12-26T12:08:36.230848900+00:00`
- **Host:** `windows` / `x86_64` (16 logical CPUs)
- **Parameters:** `120` measured frames/scenario @ `30 FPS`, `15360 B`/frame, SRT latency `40 ms`, seed `0x4B4F455354524541`

## Microbenchmarks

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

## End-to-End Transport Matrix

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

## Methodology

All E2E scenarios run real sender and receiver instances from `koestream-transport` over `127.0.0.1` loopback using synthetic H.264 Annex-B frames stamped with monotonic nanosecond clocks (1s GOP, 30 FPS default, 15 KB/frame). Zero-Trust PQC scenarios run the full TLS 1.3 `X25519MLKEM768` + OTP pairing + `X25519+ML-KEM-768` + `HMAC-SHA256` `/api/connect` handshake. Under packet-loss profiles, WebRTC (`str0m` NACK/RTX) and RTSP UDP drop real RTP/SRTP UDP datagrams deterministically; SRT (`srt-tokio` ARQ NAK) routes through `UdpImpairmentProxy` dropping only SRT Data packets (control packets receive base delay); RTSP TCP Interleaved emulates reliable TCP retransmission Head-of-Line stalls inline (`max(2 * base_delay, 8ms)`).

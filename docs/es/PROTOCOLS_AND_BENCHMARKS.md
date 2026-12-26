# KoeStream — Comparativa de Protocolos, Códecs RTP y Benchmarks

🌐 **Idioma:** [**🇪🇸 Español**](PROTOCOLS_AND_BENCHMARKS.md) | [**🇬🇧 English**](../en/PROTOCOLS_AND_BENCHMARKS.md)

## 1. Motor Multi-Protocolo (Rust `koestream-transport` + `koestream-media`)

El núcleo de red, criptografía, empaquetado de medios y benchmarks de KoeStream reside en el workspace de Rust (`rust/crates/*`). La capa de transporte implementa **3 protocolos reales** sobre el trait compartido `MediaTransport` (`rust/crates/koestream-transport/src/traits.rs`), soportando tanto **Modo Abierto / Compatible Externo** como **Modo Zero-Trust Post-Cuántico** (KEM híbrido `X25519 + ML-KEM-768`, `TLS 1.3 X25519MLKEM768`, desafío-respuesta `HMAC-SHA256` y cifrado AEAD `ChaCha20-Poly1305`):

| Protocolo | Stack Rust | Estándar / RFC | URI Modo Abierto | URI Zero-Trust PQC | Recuperación de Pérdidas |
| :--- | :--- | :---: | :--- | :--- | :--- |
| **WebRTC** *(WHEP Pull)* | `str0m` (sans-I/O ICE + DTLS-SRTP) | `RFC 8825`, `RFC 8866`, `RFC 8827` | `http://<IP>:8768/whep` | `koestream+webrtc://<IP>:8765` | RTCP NACK + RTX + BWE (`AdaptiveGcc` / `FixedLanBitrate`) |
| **RTSP 1.0 / 2.0** *(Pull y USB)* | Máquina de estados Rust + SDP | `RFC 2326`, `RFC 7826`, `RFC 8866` | `rtsp://<IP>:8554/live` | `rtsps://<IP>:8554/live` | UDP Unicast (sin ARQ, mínimo jitter) / TCP Interleaved `$` (fiable) |
| **SRT** *(Servidor Listener)* | `srt-tokio` + ISO 13818-1 MPEG-TS | `draft-sharabayko-srt` | `srt://<IP>:9000?mode=caller&latency=40` | `koestream+srt://<IP>:9000` | TSBPD + ARQ NAK + `TLPKTDROP` |

---

## 2. Empaquetado de Medios y Códecs (`koestream-media`)

Todos los empaquetadores RTP implementan el trait `RtpPacketizer` (`rust/crates/koestream-media/src/rtp.rs`), junto con el ensamblador `RtpVideoAssembler` acotado y seguro ante desbordamiento de secuencia (incluyendo paquetes retrasados/retransmitidos vía NACK que llegan tras `marker`):

| Códec | Implementación Rust | Estándar | Modos Implementados |
| :--- | :--- | :---: | :--- |
| **H.264 (AVC)** | `H264Packetizer` | **RFC 6184** | Single NAL Unit (1–23), agregación `STAP-A` (24), fragmentación `FU-A` (28) |
| **H.265 (HEVC)** | `H265Packetizer` | **RFC 7798** | Cabecera HEVC de 2 bytes, Single NAL, `AP` (48), `FU` (49) |
| **AV1** | `Av1Packetizer` | **IETF AV1-RTP** | Cabecera de agregación de 1 byte (`Z`, `Y`, `W`, `N`) + entramado OBU `leb128` |
| **Audio Opus** | `OpusPacketizer` + `opus-pure` (MIT) | **RFC 7587** | Fullband 48 kHz, `10 ms` / `20 ms`, `64–256 kbps`, FEC en banda |
| **PCM 48 kHz** | `PcmRtpPacketizer` | **RFC 3551 `L16`** | PCM sin comprimir 48 kHz 16-bit para ultra-baja latencia USB/LAN |
| **MPEG-TS** | `MpegTsMuxer` / `MpegTsDemuxer` | **ISO/IEC 13818-1** | Paquetes de 188 bytes, PAT/PMT con CRC-32 MPEG-2, emisión inmediata PES acotado |

---

## 3. Benchmarks Medidos (`koestream-bench`)

Artefactos brutos: [**latest.md**](../benchmarks/latest.md) | [**latest.json**](../benchmarks/latest.json)

- **Marca temporal (UTC):** `2026-12-26T12:08:36.230848900+00:00`
- **Equipo:** `windows` / `x86_64` (16 CPUs lógicas)
- **Parámetros:** `120` fotogramas medidos/escenario @ `30 FPS`, `15360 B`/fotograma, latencia SRT `40 ms`, semilla `0x4B4F455354524541`

### 3.1 Microbenchmarks

| Benchmark | Categoría | Iteraciones | Media (µs) | Ops/s | Throughput (MB/s) | Notas |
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

### 3.2 Matriz de Transporte End-to-End (Loopback `127.0.0.1`)

| Protocolo | Seguridad | Pérdida (%) | Retardo / Jitter (ms) | Env / Rec | Entrega (%) | p50 (ms) | p95 (ms) | p99 (ms) | Jitter (ms) | Throughput (Mbps) |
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

## 4. Metodología y Reproducibilidad

- **Alcance:** Todos los resultados E2E miden instancias reales de emisor y receptor de `koestream-transport` sobre loopback `127.0.0.1` usando fotogramas H.264 Annex-B sintéticos con relojes monotónicos en nanosegundos (GOP de `1s`, `30 FPS`, `15.360 B`/fotograma). La captura de cámara, codificación/decodificación hardware y pantalla se excluyen para aislar el coste de protocolo y criptografía.
- **Simulación de Pérdidas:** En los perfiles de `2%` y `5%`, el retardo y el jitter emplean el planificador sub-milisegundo `DelayedUdpSender` (evitando el quantum de `15.625 ms` de `tokio::time::sleep` en Windows).
  - **WebRTC (`str0m` NACK/RTX)** y **RTSP-UDP** descartan datagramas UDP SRTP/RTP reales de forma determinista en el camino de envío del servidor.
  - **SRT (`srt-tokio` ARQ NAK)** pasa por `UdpImpairmentProxy`, descartando únicamente paquetes de datos SRT mientras los paquetes de control (handshake, ACK, NAK) reciben solo el retardo base.
  - **RTSP-TCP Interleaved** emula bloqueos Head-of-Line de retransmisión TCP en una cola FIFO estricta (`max(2 * base_delay, 8 ms)` por segmento descartado simulado).
- **Reproducir:**

```bash
# Matriz completa de microbenchmarks + 24 escenarios E2E
cargo run --release --manifest-path rust/Cargo.toml -p koestream-bench -- --all

# Microbenchmarks Criterion (koestream-crypto y koestream-media)
cargo bench --manifest-path rust/Cargo.toml --workspace
```

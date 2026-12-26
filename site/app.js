/* KoeStream v1.0.0 — Zero-dependency interactive landing & engineering dashboard */
(() => {
  const REPO_OWNER = "flm33p";
  const REPO_NAME = "koestream";
  const REPO_URL = `https://github.com/${REPO_OWNER}/${REPO_NAME}`;
  const RELEASES_PAGE = `${REPO_URL}/releases`;

  const I18N = {
    en: {
      "nav.product": "Product",
      "nav.engineering": "Architecture & Benchmarks",
      "nav.downloads": "Downloads",
      "nav.docs": "Docs",
      "nav.menu": "Menu",
      "hero.title": "Your Android phone as a studio camera & mic. Zero Dart latency.",
      "hero.sub": "Powered by a 5-crate Rust core, hybrid post-quantum encryption (X25519 + ML-KEM-768), and native OS media pipelines across Windows, Linux, and Android.",
      "hero.cta_dl": "Download v1.0.0",
      "hero.cta_eng": "Architecture & Benchmarks →",
      "studio.session": "KoeStream Studio · Live Loopback Snapshot",
      "studio.lbl_lat": "TRANSPORT p50 / p99 (0% LOSS)",
      "studio.lbl_cipher": "CIPHER SUITE (ZERO-TRUST PQC)",
      "studio.lbl_native": "NATIVE DATA-PLANE (0% DART GC)",
      "cap.eyebrow": "PRODUCT CAPABILITIES",
      "cap.title": "Built like a native media engine, designed to stay out of your way.",
      "cap.c1_t": "Three Real Protocols",
      "cap.c1_d": "WebRTC (str0m WHEP + DTLS-SRTP), RTSP 1.0/2.0 (UDP unicast, TCP interleaved, rtsps://), and SRT (srt-tokio + MPEG-TS) for OBS, VLC, FFmpeg, and KoeStream Desktop.",
      "cap.c2_t": "Post-Quantum Zero-Trust",
      "cap.c2_d": "Hybrid X25519 + ML-KEM-768 key agreement, TLS 1.3 X25519MLKEM768, compact QR SHA-256 commitment, 6-digit SAS, and HMAC-SHA256 replay protection.",
      "cap.c3_t": "100% Native Pipelines",
      "cap.c3_d": "Android JNI DirectByteBuffer straight into Rust. Windows C++17 WMF + source-compiled MIT DirectShow filter + WASAPI. Linux VA-API/CPU + v4l2loopback + PipeWire.",
      "cap.c4_t": "LAN Discovery & USB ADB",
      "cap.c4_d": "mDNS (_koestream._tcp.local), UDP broadcast beacons, bounded subnet scanner for AP-isolated WiFi, plus 1-click USB adb forward tunnel.",
      "cap.c5_t": "Always-On E2EE File Share",
      "cap.c5_d": "Chunked SHA-256-verified file and clipboard transfer stays pinned to TLS 1.3 PQC on port :8765 — even when media streams in Open mode.",
      "cap.c6_t": "Mobile Power Resilience",
      "cap.c6_d": "ForegroundService wake/wifi locks paired with an OLED Black Curtain (#000000 at 0.01 brightness) keep Camera2 alive on strict Android 12–15 OEMs.",
      "dl.eyebrow": "RELEASES & DOWNLOADS",
      "dl.title": "Ready for Windows, Linux, and Android.",
      "dl.desc": "Assets are fetched live from GitHub Releases. Every release includes SHA256SUMS.txt.",
      "dl.android_d": "Autonomous Camera2/MediaCodec server APK (API 24–35)",
      "dl.win_d": "Portable Windows x64 ZIP (no admin required, HKCU DirectShow)",
      "dl.lin_d": "Portable Linux x64 tar.gz (VA-API/v4l2loopback/PipeWire)",
      "dl.btn_view": "View Releases on GitHub",
      "dl.btn_dl": "Download Asset",
      "dl.stars": "Stars",
      "dl.downloads": "Downloads",
      "dl.version": "Version",
      "dl.fallback": "No published release found yet or GitHub API rate-limited. Build from source or check Releases directly.",
      "eng_cta.eyebrow": "UNDER THE HOOD",
      "eng_cta.title": "Inspect the architecture diagram and live benchmark telemetry.",
      "eng_cta.desc": "Explore the interactive SVG data-plane diagram, filter 24 real loopback scenarios by packet loss (0% / 2% / 5%), and review every microbenchmark measured by koestream-bench.",
      "eng_cta.btn": "Open Engineering Page →",
      "eng.eyebrow": "SYSTEM ARCHITECTURE & BENCHMARKS",
      "eng.title": "Zero-Dart-GC data-plane, verified with real measurements.",
      "eng.desc": "Click any stage in the SVG diagram to inspect its crates, files, and native boundaries. Benchmark numbers below load directly from latest.json.",
      "arch.title": "Interactive Native Pipeline Diagram",
      "arch.hint": "Select a layer node below to inspect implementation details.",
      "bench.title": "End-to-End Transport Matrix (Loopback)",
      "bench.desc": "Real sender/receiver pairs from koestream-transport over 127.0.0.1 with deterministic packet-loss and sub-millisecond delay/jitter scheduling.",
      "bench.loss": "Packet Loss",
      "bench.mode": "Security Mode",
      "bench.micro_title": "Microbenchmark Highlights",
      "bench.micro_desc": "Measured directly by koestream-bench in release mode.",
      "bench.repro_title": "Methodology & Reproducibility",
      "footer.license": "MIT License · Copyright (c) 2026 flm33p",
    },
    es: {
      "nav.product": "Producto",
      "nav.engineering": "Arquitectura y Benchmarks",
      "nav.downloads": "Descargas",
      "nav.docs": "Docs",
      "nav.menu": "Menú",
      "hero.title": "Tu Android como cámara y micro de estudio. Cero latencia Dart.",
      "hero.sub": "Impulsado por un core Rust de 5 crates, cifrado híbrido post-cuántico (X25519 + ML-KEM-768) y pipelines nativos en Windows, Linux y Android.",
      "hero.cta_dl": "Descargar v1.0.0",
      "hero.cta_eng": "Arquitectura y Benchmarks →",
      "studio.session": "KoeStream Studio · Muestra en Loopback",
      "studio.lbl_lat": "TRANSPORTE p50 / p99 (0% PÉRDIDA)",
      "studio.lbl_cipher": "CIPHER SUITE (ZERO-TRUST PQC)",
      "studio.lbl_native": "DATA-PLANE NATIVO (0% DART GC)",
      "cap.eyebrow": "CAPACIDADES DEL PRODUCTO",
      "cap.title": "Construido como un motor multimedia nativo, pensado para no estorbar.",
      "cap.c1_t": "Tres Protocolos Reales",
      "cap.c1_d": "WebRTC (str0m WHEP + DTLS-SRTP), RTSP 1.0/2.0 (UDP unicast, TCP interleaved, rtsps://) y SRT (srt-tokio + MPEG-TS) para OBS, VLC, FFmpeg y KoeStream Desktop.",
      "cap.c2_t": "Zero-Trust Post-Cuántico",
      "cap.c2_d": "Acuerdo híbrido X25519 + ML-KEM-768, TLS 1.3 X25519MLKEM768, compromiso QR SHA-256 compacto, SAS de 6 dígitos y protección anti-replay HMAC-SHA256.",
      "cap.c3_t": "Pipelines 100% Nativos",
      "cap.c3_d": "Android JNI DirectByteBuffer directo a Rust. Windows C++17 WMF + filtro DirectShow MIT compilado desde fuente + WASAPI. Linux VA-API/CPU + v4l2loopback + PipeWire.",
      "cap.c4_t": "Descubrimiento LAN y USB ADB",
      "cap.c4_d": "mDNS (_koestream._tcp.local), beacons UDP broadcast, escáner de subred para redes aisladas y túnel USB adb forward en 1 clic.",
      "cap.c5_t": "Archivos E2EE Siempre Activos",
      "cap.c5_d": "Transferencia por bloques verificada con SHA-256 fijada a TLS 1.3 PQC en el puerto :8765, incluso cuando el vídeo usa modo Abierto.",
      "cap.c6_t": "Resiliencia Móvil AMOLED",
      "cap.c6_d": "ForegroundService con wake/wifi locks y Cortina Negra OLED (#000000 al 0.01 de brillo) para mantener Camera2 activo en Android 12–15.",
      "dl.eyebrow": "RELEASES Y DESCARGAS",
      "dl.title": "Listo para Windows, Linux y Android.",
      "dl.desc": "Los artefactos se obtienen en vivo desde GitHub Releases. Cada versión incluye SHA256SUMS.txt.",
      "dl.android_d": "APK del servidor autónomo Camera2/MediaCodec (API 24–35)",
      "dl.win_d": "ZIP portable Windows x64 (sin admin, DirectShow en HKCU)",
      "dl.lin_d": "tar.gz portable Linux x64 (VA-API/v4l2loopback/PipeWire)",
      "dl.btn_view": "Ver Releases en GitHub",
      "dl.btn_dl": "Descargar",
      "dl.stars": "Estrellas",
      "dl.downloads": "Descargas",
      "dl.version": "Versión",
      "dl.fallback": "Aún no hay una release publicada o se alcanzó el límite de la API de GitHub. Compila desde fuente o revisa Releases.",
      "eng_cta.eyebrow": "BAJO EL CAPÓ",
      "eng_cta.title": "Explora el diagrama de arquitectura y los benchmarks reales.",
      "eng_cta.desc": "Inspecciona el diagrama SVG interactivo del plano de datos, filtra los 24 escenarios reales por pérdida de paquetes (0% / 2% / 5%) y consulta cada microbenchmark.",
      "eng_cta.btn": "Abrir Página de Ingeniería →",
      "eng.eyebrow": "ARQUITECTURA DEL SISTEMA Y BENCHMARKS",
      "eng.title": "Plano de datos sin GC de Dart, verificado con mediciones reales.",
      "eng.desc": "Pulsa cualquier nodo del diagrama SVG para inspeccionar sus crates, archivos y límites nativos. Las métricas se cargan desde latest.json.",
      "arch.title": "Diagrama Interactivo del Pipeline Nativo",
      "arch.hint": "Selecciona una capa para ver sus detalles de implementación.",
      "bench.title": "Matriz de Transporte E2E (Loopback)",
      "bench.desc": "Pares reales emisor/receptor de koestream-transport en 127.0.0.1 con pérdida determinista y planificador de delay/jitter sub-milisegundo.",
      "bench.loss": "Pérdida",
      "bench.mode": "Modo de Seguridad",
      "bench.micro_title": "Microbenchmarks Destacados",
      "bench.micro_desc": "Medidos directamente por koestream-bench en modo release.",
      "bench.repro_title": "Metodología y Reproducibilidad",
      "footer.license": "Licencia MIT · Copyright (c) 2026 flm33p",
    },
  };

  // Fallback snapshot matching docs/benchmarks/latest.json verbatim
  const STUDIO_PROTOCOLS = {
    "RTSP-TCP": {
      uri: "rtsps://192.168.1.42:8554/live",
      cipher: "TLS1.3-X25519MLKEM768 (Interleaved)",
      p50: "0.18",
      p99: "0.30",
      loss5Delivery: "100.0%",
    },
    WebRTC: {
      uri: "koestream+webrtc://192.168.1.42:8765",
      cipher: "TLS1.3-X25519MLKEM768 + DTLS-SRTP + SFrame ChaCha20-Poly1305",
      p50: "0.32",
      p99: "15.65",
      loss5Delivery: "99.2%",
    },
    SRT: {
      uri: "koestream+srt://192.168.1.42:9000",
      cipher: "SRT AES-256 + PQC ChaCha20-Poly1305",
      p50: "46.80",
      p99: "48.09",
      loss5Delivery: "99.2%",
    },
  };

  const ARCH_NODES = {
    android: {
      title: "Android Sender (Kotlin + JNI DirectByteBuffer)",
      files: "android/app/src/main/kotlin/com/koestream/media/NativeMediaEngine.kt · StreamingForegroundService.kt",
      en: "Captures hardware-encoded H.264/H.265/AV1 Annex-B NALUs via Camera2 + MediaCodec and 48 kHz PCM (NS/AEC) via AudioRecord, pushing straight into Rust through zero-copy JNI DirectByteBuffers with OLED Black Curtain power locks.",
      es: "Captura NALUs H.264/H.265/AV1 por hardware mediante Camera2 + MediaCodec y audio PCM 48 kHz (NS/AEC) con AudioRecord, enviando directamente a Rust vía JNI DirectByteBuffer sin copias y con Cortina Negra OLED.",
    },
    media: {
      title: "koestream-media (RTP · MPEG-TS · Opus · SIMD)",
      files: "rust/crates/koestream-media/src/{rtp,mpegts,audio,color,preview}.rs",
      en: "Implements RFC 6184/7798/AV1-RTP packetizers, ISO 13818-1 MPEG-TS mux/demux, pure-Rust MIT opus-pure (48 kHz FEC) + PCM L16, SIMD NV12→RGBA (22.91× faster than scalar), and throttled preview ring-buffer.",
      es: "Implementa empaquetadores RFC 6184/7798/AV1-RTP, mux/demux MPEG-TS ISO 13818-1, opus-pure (MIT, 48 kHz FEC) + PCM L16, conversión SIMD NV12→RGBA (22.91× frente a escalar) y ring-buffer de preview limitado.",
    },
    crypto: {
      title: "koestream-crypto (Hybrid PQC · Zero-Trust)",
      files: "rust/crates/koestream-crypto/src/{hybrid_pqc,tls,auth,aead,pairing,keystore}.rs",
      en: "Hybrid X25519 + ML-KEM-768 (NIST FIPS 203) with HKDF-SHA256, TLS 1.3 X25519MLKEM768 (rustls + aws-lc-rs), HMAC-SHA256 challenge-response (1,024-nonce replay cache), ChaCha20-Poly1305 AEAD, and OS keystores.",
      es: "KEM híbrido X25519 + ML-KEM-768 (NIST FIPS 203) con HKDF-SHA256, TLS 1.3 X25519MLKEM768 (rustls + aws-lc-rs), desafío-respuesta HMAC-SHA256 (caché de 1.024 nonces), AEAD ChaCha20-Poly1305 y almacenes del SO.",
    },
    transport: {
      title: "koestream-transport (WebRTC · RTSP 1.0/2.0 · SRT)",
      files: "rust/crates/koestream-transport/src/{webrtc,rtsp,srt,control,discovery,usb_adb,file_transfer}.rs",
      en: "Shared MediaTransport trait over str0m (WebRTC/WHEP), RTSP 1.0/2.0 (UDP/TCP interleaved/rtsps://), and srt-tokio (SRT listener). Also manages mDNS/UDP/subnet discovery, USB adb forward, and always-on E2EE file transfer.",
      es: "Trait MediaTransport compartido sobre str0m (WebRTC/WHEP), RTSP 1.0/2.0 (UDP/TCP interleaved/rtsps://) y srt-tokio (listener SRT). Gestiona también descubrimiento mDNS/UDP/subred, USB adb forward y archivos E2EE.",
    },
    ffi: {
      title: "koestream-ffi & Flutter UI (Control Only)",
      files: "rust/crates/koestream-ffi/src/api.rs · lib/features/*",
      en: "flutter_rust_bridge v2 exposes typed async control RPCs, 4 Hz telemetry streams, and visible-only throttled preview frames to modular Flutter screens. Raw NALUs and PCM never enter Dart.",
      es: "flutter_rust_bridge v2 expone RPCs de control tipados, telemetría a 4 Hz y preview limitado solo cuando la pestaña es visible hacia pantallas Flutter modulares. Los NALUs y PCM nunca entran en Dart.",
    },
    windows: {
      title: "Windows Native Pipeline (C++17 · DirectShow · WASAPI)",
      files: "native/video/koestream_video_decoder.cpp · native/audio/koestream_audio.cpp · native/virtual_cam/filter/",
      en: "Compiled from source via build.rs and CMake. Uses Media Foundation decode, SIMD NV12→RGBA, clean-room MIT DirectShow capture filter (HKCU, no admin required), and direct WASAPI virtual microphone routing.",
      es: "Compilado desde código fuente con build.rs y CMake. Usa decodificación Media Foundation, SIMD NV12→RGBA, filtro DirectShow MIT (HKCU, sin admin) y enrutamiento directo WASAPI.",
    },
    linux: {
      title: "Linux Native Pipeline (VA-API · v4l2loopback · PipeWire)",
      files: "rust/crates/koestream-media/src/platform/linux.rs",
      en: "Runtime libloading of libavcodec/libswscale with VA-API/VDPAU hardware decode and CPU fallback, feeding /dev/videoX via v4l2loopback ioctls and virtual microphone routing through PipeWire/PulseAudio.",
      es: "Carga dinámica de libavcodec/libswscale con VA-API/VDPAU y fallback CPU, inyección en /dev/videoX vía ioctl v4l2loopback y micrófono virtual con PipeWire/PulseAudio.",
    },
  };

  let currentLang = (() => {
    const saved = localStorage.getItem("koestream-lang");
    if (saved === "en" || saved === "es") return saved;
    return (navigator.language || "en").toLowerCase().startsWith("es") ? "es" : "en";
  })();

  let benchData = null;
  let selectedLoss = 0;
  let selectedMode = "ZeroTrustPqc";
  let selectedArch = "transport";

  function t(key) {
    return (I18N[currentLang] && I18N[currentLang][key]) || I18N.en[key] || key;
  }

  function applyTranslations() {
    document.documentElement.lang = currentLang;
    document.querySelectorAll("[data-i18n]").forEach((el) => {
      const key = el.getAttribute("data-i18n");
      if (key) el.textContent = t(key);
    });
    const langBtn = document.getElementById("lang-toggle");
    if (langBtn) langBtn.textContent = currentLang === "en" ? "ES / EN" : "EN / ES";
    if (document.getElementById("arch-detail-body")) renderArchDetail(selectedArch);
    if (benchData) renderBenchmarks();
  }

  function setupLanguageToggle() {
    const btn = document.getElementById("lang-toggle");
    if (!btn) return;
    btn.addEventListener("click", () => {
      currentLang = currentLang === "en" ? "es" : "en";
      localStorage.setItem("koestream-lang", currentLang);
      applyTranslations();
    });
  }

  function setupResponsiveNav() {
    const header = document.querySelector(".site-header");
    const menu = document.getElementById("site-menu");
    if (!header || !menu) return;
    const sync = () => {
      const wide = window.innerWidth >= 780;
      header.classList.toggle("is-wide", wide);
      if (wide) {
        menu.removeAttribute("popover");
      } else {
        menu.setAttribute("popover", "auto");
      }
    };
    sync();
    window.addEventListener("resize", sync, { passive: true });
  }

  async function fetchBenchJson() {
    for (const url of ["./latest.json", "../docs/benchmarks/latest.json"]) {
      try {
        const resp = await fetch(url, { cache: "no-store" });
        if (resp.ok) return await resp.json();
      } catch (_) {
        // try next path
      }
    }
    return null;
  }

  // --- Product Page: Interactive Studio Console ---
  function setupStudioConsole() {
    const buttons = document.querySelectorAll("[data-studio-proto]");
    if (!buttons.length) return;

    const render = (proto) => {
      const fallback = STUDIO_PROTOCOLS[proto];
      if (!fallback) return;

      let p50 = fallback.p50;
      let p99 = fallback.p99;
      let cipher = fallback.cipher;
      let loss5 = fallback.loss5Delivery;

      if (benchData && Array.isArray(benchData.e2e)) {
        const clean = benchData.e2e.find(
          (r) => r.protocol === proto && r.security_mode === "ZeroTrustPqc" && r.loss_pct === 0
        );
        const heavy = benchData.e2e.find(
          (r) => r.protocol === proto && r.security_mode === "ZeroTrustPqc" && r.loss_pct === 5
        );
        if (clean) {
          p50 = clean.p50_ms.toFixed(2);
          p99 = clean.p99_ms.toFixed(2);
          cipher = clean.cipher_suite;
        }
        if (heavy) {
          loss5 = `${heavy.recovery_rate_pct.toFixed(1)}%`;
        }
      }

      const uriEl = document.getElementById("studio-uri");
      const latEl = document.getElementById("studio-lat");
      const recEl = document.getElementById("studio-rec");
      const cipEl = document.getElementById("studio-cipher");
      if (uriEl) uriEl.textContent = fallback.uri;
      if (latEl) latEl.textContent = `${p50} ms / ${p99} ms`;
      if (recEl) {
        recEl.textContent =
          currentLang === "es"
            ? `100.0% entrega · 5% pérdida: ${loss5}`
            : `100.0% delivery · 5% loss: ${loss5}`;
      }
      if (cipEl) cipEl.textContent = cipher;

      buttons.forEach((b) => {
        b.setAttribute("aria-selected", String(b.getAttribute("data-studio-proto") === proto));
      });
    };

    buttons.forEach((btn) => {
      btn.addEventListener("click", () => render(btn.getAttribute("data-studio-proto")));
    });

    render("RTSP-TCP");
    window.__refreshStudioConsole = () => {
      const active = document.querySelector('[data-studio-proto][aria-selected="true"]');
      render(active ? active.getAttribute("data-studio-proto") : "RTSP-TCP");
    };
  }

  // --- Product Page: Live GitHub Releases & Repo Stats ---
  async function loadGitHubData() {
    const statusEl = document.getElementById("dl-status");
    const verEl = document.getElementById("stat-version");
    const starsEl = document.getElementById("stat-stars");
    const totalDlEl = document.getElementById("stat-downloads");
    if (!statusEl && !starsEl) return;

    const headers = { Accept: "application/vnd.github+json" };

    try {
      const repoResp = await fetch(`https://api.github.com/repos/${REPO_OWNER}/${REPO_NAME}`, { headers });
      if (repoResp.ok) {
        const repoJson = await repoResp.json();
        if (starsEl && typeof repoJson.stargazers_count === "number") {
          starsEl.textContent = String(repoJson.stargazers_count);
        }
      }
    } catch (_) {
      // ignore gracefully
    }

    try {
      const relListResp = await fetch(
        `https://api.github.com/repos/${REPO_OWNER}/${REPO_NAME}/releases?per_page=20`,
        { headers }
      );
      if (relListResp.ok) {
        const list = await relListResp.json();
        if (Array.isArray(list)) {
          let total = 0;
          list.forEach((rel) => {
            (rel.assets || []).forEach((a) => {
              total += a.download_count || 0;
            });
          });
          if (totalDlEl) totalDlEl.textContent = total.toLocaleString();
        }
      }

      const latestResp = await fetch(
        `https://api.github.com/repos/${REPO_OWNER}/${REPO_NAME}/releases/latest`,
        { headers }
      );
      if (!latestResp.ok) {
        if (statusEl) statusEl.textContent = t("dl.fallback");
        return;
      }

      const latest = await latestResp.json();
      if (verEl && latest.tag_name) verEl.textContent = latest.tag_name;

      const assets = Array.isArray(latest.assets) ? latest.assets : [];
      const findAsset = (pred) => assets.find((a) => pred((a.name || "").toLowerCase()));
      const map = [
        ["dl-android", findAsset((n) => n.endsWith(".apk"))],
        ["dl-windows", findAsset((n) => n.includes("windows") && n.endsWith(".zip"))],
        ["dl-linux", findAsset((n) => n.includes("linux") && (n.endsWith(".tar.gz") || n.endsWith(".tgz")))],
      ];

      map.forEach(([id, asset]) => {
        const link = document.getElementById(id);
        const meta = document.getElementById(`${id}-meta`);
        if (link && asset && asset.browser_download_url) {
          link.href = asset.browser_download_url;
          link.textContent = t("dl.btn_dl");
        }
        if (meta && asset) {
          const mb = (asset.size / (1024 * 1024)).toFixed(1);
          meta.textContent = `${asset.name} · ${mb} MB · ${asset.download_count || 0}↓`;
        }
      });

      if (statusEl) {
        const dateStr = (latest.published_at || "").slice(0, 10);
        statusEl.textContent = `${latest.tag_name}${dateStr ? ` · ${dateStr}` : ""} · ${RELEASES_PAGE}`;
      }
    } catch (_) {
      if (statusEl) statusEl.textContent = t("dl.fallback");
    }
  }

  // --- Engineering Page: Interactive SVG Architecture ---
  function renderArchDetail(id) {
    const data = ARCH_NODES[id];
    const titleEl = document.getElementById("arch-detail-title");
    const filesEl = document.getElementById("arch-detail-files");
    const bodyEl = document.getElementById("arch-detail-body");
    if (!data || !titleEl || !filesEl || !bodyEl) return;

    selectedArch = id;
    titleEl.textContent = data.title;
    filesEl.textContent = data.files;
    bodyEl.textContent = data[currentLang] || data.en;

    document.querySelectorAll(".arch-node").forEach((n) => {
      n.classList.toggle("is-active", n.getAttribute("data-node") === id);
    });
  }

  function setupArchDiagram() {
    const nodes = document.querySelectorAll(".arch-node");
    if (!nodes.length) return;
    nodes.forEach((node) => {
      const id = node.getAttribute("data-node");
      node.addEventListener("click", () => renderArchDetail(id));
      node.addEventListener("keydown", (e) => {
        if (e.key === "Enter" || e.key === " ") {
          e.preventDefault();
          renderArchDetail(id);
        }
      });
    });
    renderArchDetail(selectedArch);
  }

  // --- Engineering Page: Benchmarks Dashboard ---
  function setupBenchmarkControls() {
    const lossBtns = document.querySelectorAll("[data-loss]");
    const modeBtns = document.querySelectorAll("[data-mode]");
    if (!lossBtns.length) return;

    lossBtns.forEach((btn) => {
      btn.addEventListener("click", () => {
        selectedLoss = Number(btn.getAttribute("data-loss"));
        lossBtns.forEach((b) => b.setAttribute("aria-pressed", String(b === btn)));
        if (benchData) renderBenchmarks();
      });
    });

    modeBtns.forEach((btn) => {
      btn.addEventListener("click", () => {
        selectedMode = btn.getAttribute("data-mode");
        modeBtns.forEach((b) => b.setAttribute("aria-pressed", String(b === btn)));
        if (benchData) renderBenchmarks();
      });
    });
  }

  function renderBenchmarks() {
    if (!benchData) return;

    const metaEl = document.getElementById("bench-meta");
    if (metaEl && benchData.environment && benchData.config) {
      const e = benchData.environment;
      const c = benchData.config;
      metaEl.textContent = `${e.os}/${e.arch} · ${e.logical_cpus} CPUs · ${c.frames} frames @ ${c.fps} FPS (${c.frame_bytes} B/frame) · SRT ${c.srt_latency_ms} ms · ${e.timestamp_utc}`;
    }

    const methodEl = document.getElementById("bench-methodology");
    if (methodEl && benchData.methodology) {
      methodEl.textContent = benchData.methodology;
    }

    // Filter E2E rows
    const rows = (benchData.e2e || []).filter(
      (r) => r.loss_pct === selectedLoss && r.security_mode === selectedMode
    );
    const maxP99 = Math.max(1, ...rows.map((r) => r.p99_ms));

    const barList = document.getElementById("bench-bars");
    if (barList) {
      barList.innerHTML = "";
      rows.forEach((r) => {
        const p50Pct = Math.min(100, (r.p50_ms / maxP99) * 100);
        const p99Pct = Math.min(100, (r.p99_ms / maxP99) * 100);
        const goodDelivery = r.recovery_rate_pct >= 98;

        const row = document.createElement("div");
        row.className = "bar-row";
        row.innerHTML = `
          <div class="bar-head">
            <div class="bar-name">
              <span>${r.protocol}</span>
              <span class="badge ${goodDelivery ? "badge-green" : "badge-coral"}">${r.recovery_rate_pct.toFixed(1)}% delivery</span>
            </div>
            <div class="bar-metrics">
              <span>p50: <strong>${r.p50_ms.toFixed(2)} ms</strong></span>
              <span>p95: ${r.p95_ms.toFixed(2)} ms</span>
              <span>p99: ${r.p99_ms.toFixed(2)} ms</span>
              <span>jitter: ${r.jitter_ms.toFixed(2)} ms</span>
            </div>
          </div>
          <div class="bar-track" aria-hidden="true">
            <div class="bar-fill-p99" style="inline-size: ${Math.max(2, p99Pct).toFixed(1)}%"></div>
            <div class="bar-fill-p50" style="inline-size: ${Math.max(1.5, p50Pct).toFixed(1)}%"></div>
          </div>
        `;
        barList.appendChild(row);
      });
    }

    const tbody = document.getElementById("bench-e2e-body");
    if (tbody) {
      tbody.innerHTML = "";
      rows.forEach((r) => {
        const tr = document.createElement("tr");
        tr.innerHTML = `
          <th>${r.protocol}</th>
          <td data-label="Delivery">${r.frames_received}/${r.frames_sent} (${r.recovery_rate_pct.toFixed(1)}%)</td>
          <td data-label="p50 (ms)">${r.p50_ms.toFixed(2)}</td>
          <td data-label="p95 (ms)">${r.p95_ms.toFixed(2)}</td>
          <td data-label="p99 (ms)">${r.p99_ms.toFixed(2)}</td>
          <td data-label="Jitter (ms)">${r.jitter_ms.toFixed(2)}</td>
          <td data-label="Mbps">${r.effective_throughput_mbps.toFixed(2)}</td>
        `;
        tbody.appendChild(tr);
      });
    }

    // Microbenchmark spotlights
    const micro = benchData.micro || [];
    const byName = (name) => micro.find((m) => m.name === name);
    const simd = byName("color/nv12_to_rgba_1080p_simd");
    const scalar = byName("color/nv12_to_rgba_1080p_scalar");
    const hybrid = byName("handshake/hybrid_x25519_mlkem768");
    const aead = byName("aead/chacha20poly1305_1080p_50kb");
    const tls = byName("tls/tls13_pqc_x25519mlkem768_handshake");

    const setText = (id, value) => {
      const el = document.getElementById(id);
      if (el && value) el.textContent = value;
    };
    if (simd && scalar) {
      setText("kpi-simd-val", `${(scalar.mean_us / simd.mean_us).toFixed(2)}×`);
      setText("kpi-simd-sub", `${simd.mean_us.toFixed(1)} µs vs ${scalar.mean_us.toFixed(0)} µs scalar`);
    }
    if (hybrid) {
      setText("kpi-pqc-val", `${hybrid.mean_us.toFixed(1)} µs`);
      setText("kpi-pqc-sub", `${Math.round(hybrid.ops_per_sec).toLocaleString()} ops/s`);
    }
    if (aead) {
      setText("kpi-aead-val", `${aead.throughput_mb_s.toFixed(1)} MB/s`);
      setText("kpi-aead-sub", `${aead.mean_us.toFixed(1)} µs / 50 KB 1080p`);
    }
    if (tls) {
      setText("kpi-tls-val", `${tls.mean_us.toFixed(1)} µs`);
      setText("kpi-tls-sub", `${Math.round(tls.ops_per_sec).toLocaleString()} handshakes/s`);
    }

    const microBody = document.getElementById("bench-micro-body");
    if (microBody) {
      microBody.innerHTML = "";
      micro.forEach((m) => {
        const tr = document.createElement("tr");
        tr.innerHTML = `
          <th>${m.name}</th>
          <td data-label="Category">${m.category}</td>
          <td data-label="Mean (µs)">${m.mean_us.toFixed(2)}</td>
          <td data-label="Ops/s">${Math.round(m.ops_per_sec).toLocaleString()}</td>
          <td data-label="MB/s">${m.throughput_mb_s ? m.throughput_mb_s.toFixed(1) : "—"}</td>
          <td data-label="Note">${m.note || "—"}</td>
        `;
        microBody.appendChild(tr);
      });
    }
  }

  document.addEventListener("DOMContentLoaded", async () => {
    setupResponsiveNav();
    setupLanguageToggle();
    setupStudioConsole();
    setupArchDiagram();
    setupBenchmarkControls();
    applyTranslations();

    benchData = await fetchBenchJson();
    if (benchData) {
      if (typeof window.__refreshStudioConsole === "function") {
        window.__refreshStudioConsole();
      }
      renderBenchmarks();
    }

    loadGitHubData();
  });
})();

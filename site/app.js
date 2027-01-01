/* KoeStream — Zero-dependency interactive landing & engineering dashboard */
(() => {
  const REPO_OWNER = "flm33p";
  const REPO_NAME = "koestream";
  const REPO_URL = `https://github.com/${REPO_OWNER}/${REPO_NAME}`;
  const RELEASES_PAGE = `${REPO_URL}/releases`;
  const LATEST_DL_BASE = `${REPO_URL}/releases/latest/download`;
  const DIRECT_DOWNLOADS = {
    windows: `${LATEST_DL_BASE}/koestream-windows-x64-setup.exe`,
    windowsZip: `${LATEST_DL_BASE}/koestream-windows-x64.zip`,
    android: `${LATEST_DL_BASE}/koestream-android.apk`,
    linux: `${LATEST_DL_BASE}/koestream-linux-x64.tar.gz`,
  };

  const I18N = {
    en: {
      "nav.product": "Product",
      "nav.engineering": "Architecture & Benchmarks",
      "nav.downloads": "Downloads",
      "nav.docs": "Docs",
      "nav.menu": "Menu",
      "hero.title": "Use your Android phone as a webcam & microphone on your PC.",
      "hero.sub": "Connect your Android phone to your PC over Wi-Fi or USB cable and use it as a webcam for video calls and/or as a microphone for your apps. No accounts, no cloud, end-to-end encrypted with minimal latency. Plus, you can share files.",
      "hero.cta_dl": "Download Latest",
      "hero.cta_win": "Download for Windows (.exe)",
      "hero.cta_android": "Download Android APK",
      "hero.cta_linux": "Download for Linux (.tar.gz)",
      "hero.cta_eng": "Architecture & Benchmarks →",
      "studio.session": "KoeStream · Connection Modes",
      "studio.lbl_lat": "WI-FI LATENCY",
      "studio.lbl_cipher": "PROTECTION",
      "studio.cipher_val": "Zero-Trust Post-Quantum",
      "studio.cipher_sub": "Local encryption, no cloud · Your devices only",
      "studio.lbl_native": "BEST FOR",
      "cap.eyebrow": "WHAT IT DOES",
      "cap.title": "Simple to use, fast under the hood, and private by default.",
      "cap.c1_t": "Works with Your Apps",
      "cap.c1_d": "Use your phone as a camera and microphone in Discord, Zoom, Meet, OBS, VLC, or the browser — plus optional 100% offline voice dictation on Windows & Linux with no virtual cable required.",
      "cap.c2_t": "Zero-Trust Post-Quantum",
      "cap.c2_d": "Your video, audio, and files stay encrypted end-to-end inside your local network. Pair only the devices you approve via QR or 6-digit PIN.",
      "cap.c3_t": "Native Speed, Low CPU",
      "cap.c3_d": "Video and audio are processed natively on Android, Windows, and Linux for smooth 1080p streaming without heating up your phone or bogging down your PC.",
      "cap.c4_t": "Wi-Fi or USB Cable",
      "cap.c4_d": "Finds your phone automatically on local Wi-Fi, or plug in a USB cable for rock-solid streaming with minimal delay.",
      "cap.c5_t": "Send Files & Clipboard",
      "cap.c5_d": "Share photos, folders, or copied text between phone and PC over the same encrypted direct connection — even when you're not streaming video.",
      "cap.c6_t": "Ready for Long Calls",
      "cap.c6_d": "Keeps running reliably in the background and includes an optional black screen mode to save battery on OLED phones during long sessions.",
      "shots.eyebrow": "REAL APP SCREENSHOTS",
      "shots.title": "Inside KoeStream on desktop and mobile.",
      "shots.desc": "Unedited captures straight from the Windows desktop receiver and Android sender.",
      "shots.desktop_cap": "Windows Desktop — Devices, USB ADB tunnel & QR pairing",
      "shots.android_home_cap": "Android — Server control, Camera/Audio mode & quick actions",
      "dl.eyebrow": "RELEASES & DOWNLOADS",
      "dl.title": "Ready for Windows, Linux, and Android.",
      "dl.desc": "Downloads come directly from GitHub Releases with SHA-256 checksums and built-in 1-click in-app updates.",
      "dl.android_d": "Android app (APK) — turns your phone into a camera & mic",
      "dl.win_d": "1-click installer (.exe) — no admin required; portable .zip also available",
      "dl.win_mic_note": "Virtual camera & offline dictation work out of the box. For a virtual mic in Discord/Zoom/Meet on Windows, install free VB-CABLE (3-step guide built in).",
      "dl.lin_d": "Portable Linux x64 (.tar.gz) — ready to extract and run",
      "dl.btn_view": "View Releases on GitHub",
      "dl.btn_dl": "Download",
      "dl.btn_dl_installer": "Download Installer (.exe)",
      "dl.btn_portable": "Or download portable .zip",
      "dl.stars": "Stars",
      "dl.downloads": "Downloads",
      "dl.version": "Version",
      "dl.fallback": "No published release found yet or GitHub API rate-limited. Build from source or check Releases directly.",
      "eng_cta.eyebrow": "UNDER THE HOOD",
      "eng_cta.title": "Want the technical details and real numbers?",
      "eng_cta.desc": "Explore how KoeStream works internally, compare the three streaming modes, and inspect the measured benchmark results.",
      "eng_cta.btn": "Open Engineering Page →",
      "eng.eyebrow": "SYSTEM ARCHITECTURE & BENCHMARKS",
      "eng.title": "Zero-Dart-GC data-plane, verified on real devices.",
      "eng.desc": "Select any stage in the pipeline below to inspect its crates, files, and native boundaries. Benchmark results load directly from latest.json.",
      "eng.cta_bench": "Jump to Benchmarks",
      "eng.cta_proto": "Compare Protocols",
      "arch.title": "Interactive Native Pipeline",
      "arch.hint": "Select a layer to inspect its implementation, crates, and source files.",
      "arch.col_capture": "01 · CAPTURE",
      "arch.col_core": "02 · RUST 5-CRATE CORE (rust/crates/*)",
      "arch.col_output": "03 · NATIVE OUTPUT",
      "arch.control_tag": "CONTROL PLANE (NO RAW MEDIA IN DART)",
      "guide.eyebrow": "PLAIN-LANGUAGE GUIDE",
      "proto.title": "Which protocol should you pick?",
      "proto.desc": "All three protocols are built into KoeStream and work in both Open and Zero-Trust PQC modes.",
      "proto.webrtc_t": "Best default for Wi-Fi calls",
      "proto.webrtc_d": "Handles packet loss with NACK/RTX and works directly in browsers via WHEP. Ideal for Discord, Meet, and everyday wireless streaming.",
      "proto.rtsp_t": "Lowest latency on LAN or USB",
      "proto.rtsp_d": "Direct RTP delivery over TCP interleaved or USB ADB tunnel. Minimal overhead and universal support in OBS Studio, VLC, and FFmpeg.",
      "proto.srt_t": "Most predictable on noisy Wi-Fi",
      "proto.srt_d": "Uses a small fixed buffer (40 ms TSBPD) with ARQ recovery to keep latency steady even when the Wi-Fi signal fluctuates.",
      "glossary.eyebrow": "HOW TO READ THESE METRICS",
      "glossary.p50_t": "p50 / p99 Latency",
      "glossary.p50_d": "p50 is the typical delay for half of your frames. p99 reveals rare worst-case spikes caused by retransmissions or congestion.",
      "glossary.rtt_t": "RTT (Round-Trip Time)",
      "glossary.rtt_d": "Time in milliseconds for a control ping to travel from PC to phone and back. Lower means snappier response.",
      "glossary.jitter_t": "Jitter",
      "glossary.jitter_d": "How much the arrival timing varies between packets. Low jitter keeps audio and video smooth without stutters.",
      "glossary.fps_t": "FPS & Bitrate",
      "glossary.fps_d": "Real frames per second delivered and average data rate (Mbps) measured live from Camera2 → MediaCodec → PC.",
      "legend.p50": "RTT p50 (typical)",
      "legend.p99": "RTT p99 (spike)",
      "legend.jitter": "Jitter (mean)",
      "real.eyebrow": "ANDROID → WINDOWS · REAL WI-FI LAN",
      "real.title": "Real-Device Benchmark Results",
      "real.desc": "Verified live telemetry captured directly from an Android phone to PC (2 s warm-up + 10 s measurement per scenario, zero simulated values).",
      "real.empty": "Pending real-device captures. Connect your Android phone to KoeStream Desktop, open the A/V Monitor tab, and click \"Measure 10s (Benchmark)\".",
      "bench.micro_eyebrow": "RUST CORE · KOESTREAM-BENCH",
      "bench.micro_title": "Core Engine Highlights",
      "bench.micro_toggle": "View full microbenchmark suite (13 measurements)",
      "bench.repro_title": "Reproducibility",
      "bench.repro_desc": "Run real phone-to-PC measurements directly inside KoeStream Desktop (A/V Monitor → Measure 10s), or reproduce Rust core microbenchmarks with:",
      "footer.license": "MIT License · Copyright (c) 2026 flm33p",
    },
    es: {
      "nav.product": "Producto",
      "nav.engineering": "Arquitectura y Benchmarks",
      "nav.downloads": "Descargas",
      "nav.docs": "Docs",
      "nav.menu": "Menú",
      "hero.title": "Usa tu móvil Android como webcam y micrófono en tu PC.",
      "hero.sub": "Conecta tu móvil Android al PC por Wi-Fi o cable USB y úsalo como webcam para videollamadas y/o como micrófono para tus programas. Sin cuentas, sin nube, con cifrado de extremo a extremo y mínima latencia. Además, puedes compartir archivos.",
      "hero.cta_dl": "Descargar última versión",
      "hero.cta_win": "Descargar para Windows (.exe)",
      "hero.cta_android": "Descargar APK Android",
      "hero.cta_linux": "Descargar para Linux (.tar.gz)",
      "hero.cta_eng": "Arquitectura y Benchmarks →",
      "studio.session": "KoeStream · Modos de conexión",
      "studio.lbl_lat": "LATENCIA EN WI-FI",
      "studio.lbl_cipher": "PROTECCIÓN",
      "studio.cipher_val": "Zero-Trust Post-Cuántico",
      "studio.cipher_sub": "Cifrado local sin nube · Solo tus dispositivos",
      "studio.lbl_native": "IDEAL PARA",
      "cap.eyebrow": "QUÉ INCLUYE",
      "cap.title": "Sencillo de usar, rápido por dentro y privado por defecto.",
      "cap.c1_t": "Compatible con tus apps",
      "cap.c1_d": "Usa el móvil como cámara y micrófono en Discord, Zoom, Meet, OBS, VLC o el navegador, además de dictado por voz 100 % offline opcional en Windows y Linux sin necesitar cable virtual.",
      "cap.c2_t": "Zero-Trust Post-Cuántico",
      "cap.c2_d": "Tu vídeo, audio y archivos viajan cifrados de extremo a extremo dentro de tu red local. Solo se conectan los dispositivos que tú autorizas por QR o PIN.",
      "cap.c3_t": "Rendimiento nativo y ligero",
      "cap.c3_d": "El vídeo y el audio se procesan de forma nativa en Android, Windows y Linux para emitir en 1080p con fluidez y bajo consumo.",
      "cap.c4_t": "Por Wi-Fi o cable USB",
      "cap.c4_d": "Detecta el móvil automáticamente en tu Wi-Fi local o conéctalo por cable USB para una señal estable y con mínima latencia.",
      "cap.c5_t": "Envía archivos y portapapeles",
      "cap.c5_d": "Pasa fotos, carpetas o texto copiado entre el móvil y el PC por la misma conexión directa y cifrada, incluso sin emitir vídeo.",
      "cap.c6_t": "Pensado para sesiones largas",
      "cap.c6_d": "Se mantiene estable en segundo plano e incluye un modo opcional de pantalla negra para ahorrar batería en móviles OLED.",
      "shots.eyebrow": "CAPTURAS REALES",
      "shots.title": "Así se ve KoeStream en escritorio y móvil.",
      "shots.desc": "Capturas sin retocar directamente desde la app de Windows y Android.",
      "shots.desktop_cap": "Windows Desktop — Dispositivos, túnel USB ADB y vinculación QR",
      "shots.android_home_cap": "Android — Control del servidor, modo Cámara/Audio y accesos rápidos",
      "dl.eyebrow": "VERSIONES Y DESCARGAS",
      "dl.title": "Listo para Windows, Linux y Android.",
      "dl.desc": "Las descargas salen directamente de GitHub Releases con verificación SHA-256 y actualizaciones en 1 clic desde la propia app.",
      "dl.android_d": "App Android (APK) — convierte tu móvil en cámara y micro",
      "dl.win_d": "Instalador en 1 clic (.exe) — sin admin; también disponible en .zip portable",
      "dl.win_mic_note": "Cámara virtual y dictado offline funcionan sin instalar nada extra. Para usar el micrófono en Discord/Zoom/Meet en Windows, instala VB-CABLE gratis (guía de 3 pasos integrada).",
      "dl.lin_d": "Linux x64 portable (.tar.gz) — descomprimir y usar",
      "dl.btn_view": "Ver Releases en GitHub",
      "dl.btn_dl": "Descargar",
      "dl.btn_dl_installer": "Descargar Instalador (.exe)",
      "dl.btn_portable": "O descargar .zip portable",
      "dl.stars": "Estrellas",
      "dl.downloads": "Descargas",
      "dl.version": "Versión",
      "dl.fallback": "Aún no hay una release publicada o se alcanzó el límite de la API de GitHub. Compila desde fuente o revisa Releases.",
      "eng_cta.eyebrow": "MÁS DETALLES",
      "eng_cta.title": "¿Quieres ver cómo funciona por dentro y las pruebas?",
      "eng_cta.desc": "Consulta el diagrama de arquitectura, compara los tres modos de conexión y revisa los resultados medidos en laboratorio.",
      "eng_cta.btn": "Abrir página de ingeniería →",
      "eng.eyebrow": "ARQUITECTURA DEL SISTEMA Y BENCHMARKS",
      "eng.title": "Plano de datos sin GC de Dart, verificado en dispositivos reales.",
      "eng.desc": "Selecciona cualquier etapa del pipeline para inspeccionar sus crates, archivos y límites nativos. Las métricas se cargan desde latest.json.",
      "eng.cta_bench": "Ir a Benchmarks",
      "eng.cta_proto": "Comparar Protocolos",
      "arch.title": "Pipeline Nativo Interactivo",
      "arch.hint": "Selecciona una capa para inspeccionar su implementación, crates y archivos.",
      "arch.col_capture": "01 · CAPTURA",
      "arch.col_core": "02 · NÚCLEO RUST 5 CRATES (rust/crates/*)",
      "arch.col_output": "03 · SALIDA NATIVA",
      "arch.control_tag": "PLANO DE CONTROL (SIN VÍDEO EN DART)",
      "guide.eyebrow": "GUÍA EN LENGUAJE CLARO",
      "proto.title": "¿Qué protocolo elegir?",
      "proto.desc": "Los tres protocolos están integrados en KoeStream y funcionan tanto en modo Abierto como en Zero-Trust PQC.",
      "proto.webrtc_t": "La mejor opción por defecto en Wi-Fi",
      "proto.webrtc_d": "Recupera pérdidas con NACK/RTX y funciona en navegador vía WHEP. Ideal para Discord, Meet y llamadas inalámbricas diarias.",
      "proto.rtsp_t": "La menor latencia en LAN o USB",
      "proto.rtsp_d": "Envío RTP directo sobre TCP intercalado o túnel USB ADB. Mínima sobrecarga y soporte universal en OBS Studio, VLC y FFmpeg.",
      "proto.srt_t": "El más estable con Wi-Fi inestable",
      "proto.srt_d": "Usa un buffer fijo pequeño (40 ms TSBPD) con recuperación ARQ para mantener una latencia predecible aunque la señal Wi-Fi fluctúe.",
      "glossary.eyebrow": "CÓMO LEER ESTAS MÉTRICAS",
      "glossary.p50_t": "Latencia p50 / p99",
      "glossary.p50_d": "p50 es el retraso típico en la mitad de los fotogramas. p99 muestra los picos raros causados por retransmisiones o congestión.",
      "glossary.rtt_t": "RTT (Ida y Vuelta)",
      "glossary.rtt_d": "Tiempo en milisegundos que tarda un ping de control en ir del PC al móvil y volver. Cuanto más bajo, más ágil se siente.",
      "glossary.jitter_t": "Jitter (Estabilidad)",
      "glossary.jitter_d": "Variación en el tiempo de llegada entre paquetes. Un jitter bajo mantiene el audio y el vídeo fluidos sin tirones.",
      "glossary.fps_t": "FPS y Bitrate",
      "glossary.fps_d": "Fotogramas por segundo reales recibidos y tasa media de datos (Mbps) medidos en vivo de Camera2 → MediaCodec → PC.",
      "legend.p50": "RTT p50 (típico)",
      "legend.p99": "RTT p99 (pico)",
      "legend.jitter": "Jitter (medio)",
      "real.eyebrow": "ANDROID → WINDOWS · WI-FI LAN REAL",
      "real.title": "Resultados Reales en Dispositivo",
      "real.desc": "Telemetría real capturada en vivo de móvil Android a PC (2 s warm-up + 10 s de medición por escenario, sin datos simulados).",
      "real.empty": "Pendiente de capturas con dispositivo real. Conecta tu móvil Android a KoeStream Desktop, abre Monitor A/V y pulsa «Medir 10s (Benchmark)».",
      "bench.micro_eyebrow": "NÚCLEO RUST · KOESTREAM-BENCH",
      "bench.micro_title": "Rendimiento del Núcleo",
      "bench.micro_toggle": "Ver suite completa de microbenchmarks (13 mediciones)",
      "bench.repro_title": "Reproducibilidad",
      "bench.repro_desc": "Ejecuta mediciones reales móvil→PC dentro de KoeStream Desktop (Monitor A/V → Medir 10s), o reproduce los microbenchmarks de Rust con:",
      "footer.license": "Licencia MIT · Copyright (c) 2026 flm33p",
    },
  };

  // Plain-language protocol preview cards (latency backed by real_device 1080p@30)
  const STUDIO_PROTOCOLS = {
    WebRTC: {
      benchKey: "WebRTC",
      fallbackRtt: "18.2",
      best_en: "Discord, Zoom, Meet & Wi-Fi calls",
      best_es: "Discord, Zoom, Meet y llamadas por Wi-Fi",
      sub_en: "Recovers smoothly if Wi-Fi fluctuates",
      sub_es: "Se adapta bien si la señal Wi-Fi fluctúa",
    },
    RTSP: {
      benchKey: "RTSP-TCP",
      fallbackRtt: "16.1",
      best_en: "USB cable, OBS Studio & VLC",
      best_es: "Cable USB, OBS Studio y VLC",
      sub_en: "Lowest delay on clean networks or USB",
      sub_es: "Mínimo retraso en red local o cable USB",
    },
    SRT: {
      benchKey: "SRT",
      fallbackRtt: "16.5",
      best_en: "Unstable Wi-Fi & live streaming",
      best_es: "Wi-Fi inestable y directos",
      sub_en: "Steady video with built-in error recovery",
      sub_es: "Vídeo estable con recuperación automática",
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
  let realMedium = "All";
  let realMode = "ZeroTrustPqc";
  let realRes = "1920x1080@30";

  function t(key) {
    return (I18N[currentLang] && I18N[currentLang][key]) || I18N.en[key] || key;
  }

  function detectVisitorPlatform() {
    const plat = (navigator.userAgentData && navigator.userAgentData.platform) || "";
    const ua = `${plat} ${navigator.userAgent || ""}`.toLowerCase();
    if (ua.includes("android")) return "android";
    if (ua.includes("win")) return "windows";
    if (ua.includes("linux") && !ua.includes("cros")) return "linux";
    return "other";
  }

  function updateHeroDownloadCta() {
    const heroBtn = document.getElementById("hero-cta-dl");
    if (!heroBtn) return;
    const os = detectVisitorPlatform();
    if (os === "windows") {
      heroBtn.href = DIRECT_DOWNLOADS.windows;
      heroBtn.textContent = t("hero.cta_win");
    } else if (os === "android") {
      heroBtn.href = DIRECT_DOWNLOADS.android;
      heroBtn.textContent = t("hero.cta_android");
    } else if (os === "linux") {
      heroBtn.href = DIRECT_DOWNLOADS.linux;
      heroBtn.textContent = t("hero.cta_linux");
    } else {
      heroBtn.href = "#downloads";
      heroBtn.textContent = t("hero.cta_dl");
    }
  }

  function applyTranslations() {
    document.documentElement.lang = currentLang;
    document.querySelectorAll("[data-i18n]").forEach((el) => {
      const key = el.getAttribute("data-i18n");
      if (key) el.textContent = t(key);
    });
    updateHeroDownloadCta();
    const langBtn = document.getElementById("lang-toggle");
    if (langBtn) langBtn.textContent = currentLang === "en" ? "ES / EN" : "EN / ES";
    if (typeof window.__refreshStudioConsole === "function") {
      window.__refreshStudioConsole();
    }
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
      const info = STUDIO_PROTOCOLS[proto];
      if (!info) return;

      let rtt = info.fallbackRtt;
      let fps = "30";

      if (benchData && Array.isArray(benchData.real_device)) {
        const real = benchData.real_device.find(
          (r) =>
            r.protocol === info.benchKey &&
            r.security_mode === "ZeroTrustPqc" &&
            r.resolution === "1920x1080@30"
        );
        if (real) {
          rtt = Number(real.rtt_p50_ms).toFixed(0);
          fps = Number(real.fps_avg).toFixed(0);
        }
      }

      const latEl = document.getElementById("studio-lat");
      const recEl = document.getElementById("studio-rec");
      const cipEl = document.getElementById("studio-cipher");
      const cipSubEl = document.getElementById("studio-cipher-sub");
      const bestEl = document.getElementById("studio-best");
      const bestSubEl = document.getElementById("studio-best-sub");

      if (latEl) latEl.textContent = `~${Math.round(Number(rtt))} ms`;
      if (recEl) {
        recEl.textContent =
          currentLang === "es"
            ? `1080p · ${fps} fps · Sin cortes`
            : `1080p · ${fps} fps · Smooth`;
      }
      if (cipEl) cipEl.textContent = t("studio.cipher_val");
      if (cipSubEl) cipSubEl.textContent = t("studio.cipher_sub");
      if (bestEl) bestEl.textContent = currentLang === "es" ? info.best_es : info.best_en;
      if (bestSubEl) bestSubEl.textContent = currentLang === "es" ? info.sub_es : info.sub_en;

      buttons.forEach((b) => {
        b.setAttribute("aria-selected", String(b.getAttribute("data-studio-proto") === proto));
      });
    };

    buttons.forEach((btn) => {
      btn.addEventListener("click", () => render(btn.getAttribute("data-studio-proto")));
    });

    render("WebRTC");
    window.__refreshStudioConsole = () => {
      const active = document.querySelector('[data-studio-proto][aria-selected="true"]');
      render(active ? active.getAttribute("data-studio-proto") : "WebRTC");
    };
  }

  // --- Product Page: Live GitHub Releases & Repo Stats ---
  async function loadGitHubData() {
    const statusEl = document.getElementById("dl-status");
    const verEl = document.getElementById("stat-version");
    const starsEl = document.getElementById("stat-stars");
    const totalDlEl = document.getElementById("stat-downloads");
    const brandVers = document.querySelectorAll(".brand-ver");
    if (!statusEl && !starsEl && brandVers.length === 0) return;

    const headers = { Accept: "application/vnd.github+json" };

    if (starsEl) {
      try {
        const repoResp = await fetch(`https://api.github.com/repos/${REPO_OWNER}/${REPO_NAME}`, { headers });
        if (repoResp.ok) {
          const repoJson = await repoResp.json();
          if (typeof repoJson.stargazers_count === "number") {
            starsEl.textContent = String(repoJson.stargazers_count);
          }
        }
      } catch (_) {
        // ignore gracefully
      }
    }

    try {
      if (totalDlEl) {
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
            totalDlEl.textContent = total.toLocaleString();
          }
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
      if (latest.tag_name) {
        if (verEl) verEl.textContent = latest.tag_name;
        brandVers.forEach((el) => {
          el.textContent = latest.tag_name;
        });
        document.title = document.title.replace(/v\d+\.\d+\.\d+/, latest.tag_name);
      }

      const assets = Array.isArray(latest.assets) ? latest.assets : [];
      const findAsset = (pred) => assets.find((a) => pred((a.name || "").toLowerCase()));
      const androidAsset = findAsset((n) => n.endsWith(".apk"));
      const winSetupAsset = findAsset((n) => n.includes("windows") && n.endsWith(".exe"));
      const winZipAsset = findAsset((n) => n.includes("windows") && n.endsWith(".zip"));
      const linuxAsset = findAsset((n) => n.includes("linux") && (n.endsWith(".tar.gz") || n.endsWith(".tgz")));

      if (androidAsset && androidAsset.browser_download_url) {
        DIRECT_DOWNLOADS.android = androidAsset.browser_download_url;
      }
      if (winSetupAsset && winSetupAsset.browser_download_url) {
        DIRECT_DOWNLOADS.windows = winSetupAsset.browser_download_url;
      } else if (winZipAsset && winZipAsset.browser_download_url) {
        DIRECT_DOWNLOADS.windows = winZipAsset.browser_download_url;
      }
      if (winZipAsset && winZipAsset.browser_download_url) {
        DIRECT_DOWNLOADS.windowsZip = winZipAsset.browser_download_url;
      }
      if (linuxAsset && linuxAsset.browser_download_url) {
        DIRECT_DOWNLOADS.linux = linuxAsset.browser_download_url;
      }

      const map = [
        ["dl-android", androidAsset, "dl.btn_dl"],
        ["dl-windows", winSetupAsset || winZipAsset, winSetupAsset ? "dl.btn_dl_installer" : "dl.btn_dl"],
        ["dl-linux", linuxAsset, "dl.btn_dl"],
      ];

      map.forEach(([id, asset, labelKey]) => {
        const link = document.getElementById(id);
        const meta = document.getElementById(`${id}-meta`);
        if (link && asset && asset.browser_download_url) {
          link.href = asset.browser_download_url;
          link.textContent = t(labelKey);
        }
        if (meta && asset) {
          const mb = (asset.size / (1024 * 1024)).toFixed(1);
          meta.textContent = `${asset.name} · ${mb} MB · ${asset.download_count || 0}↓`;
        }
      });

      const zipLink = document.getElementById("dl-windows-zip");
      if (zipLink && winZipAsset && winZipAsset.browser_download_url) {
        zipLink.href = winZipAsset.browser_download_url;
        const zipMb = (winZipAsset.size / (1024 * 1024)).toFixed(1);
        zipLink.textContent = `${t("dl.btn_portable")} (${zipMb} MB)`;
      }

      updateHeroDownloadCta();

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

  // --- Engineering Page: Benchmarks Dashboard (Real Device + Microbenchmarks) ---
  function renderBenchmarks() {
    if (!benchData) return;

    const metaEl = document.getElementById("bench-meta");
    if (metaEl && benchData.real_device_meta) {
      const m = benchData.real_device_meta;
      const count = Array.isArray(benchData.real_device) ? benchData.real_device.length : 0;
      metaEl.textContent = `${m.medium} · ${count} scenarios · ${m.warmup_s}s warm-up + ${m.measure_s}s measure @ 4 Hz · ${m.generated_utc}`;
    } else if (metaEl && benchData.environment) {
      const e = benchData.environment;
      metaEl.textContent = `${e.os}/${e.arch} · ${e.logical_cpus} CPUs · ${e.timestamp_utc}`;
    }

    // Real-device captures (strictly from latest.json real_device; never fabricated)
    const realContainer = document.getElementById("real-device-bench");
    if (realContainer) {
      const allReal = Array.isArray(benchData.real_device) ? benchData.real_device : [];
      if (!allReal.length) {
        realContainer.innerHTML = `<div class="real-empty-state"><p>${t("real.empty")}</p></div>`;
      } else {
        const mediums = ["All", ...new Set(allReal.map((x) => x.medium).filter(Boolean))];
        const modes = ["All", ...new Set(allReal.map((x) => x.security_mode).filter(Boolean))];
        const resolutions = ["All", ...new Set(allReal.map((x) => x.resolution).filter(Boolean))];
        if (!mediums.includes(realMedium)) realMedium = "All";
        if (!modes.includes(realMode)) realMode = "All";
        if (!resolutions.includes(realRes)) realRes = "All";

        const filtered = allReal.filter(
          (x) =>
            x.status !== "failed" &&
            x.status !== "timeout" &&
            (realMedium === "All" || x.medium === realMedium) &&
            (realMode === "All" || x.security_mode === realMode) &&
            (realRes === "All" || x.resolution === realRes)
        );

        const makeGroup = (label, values, active, onPick) => {
          const wrap = document.createElement("div");
          wrap.className = "bench-control-group";
          const lbl = document.createElement("span");
          lbl.className = "control-label";
          lbl.textContent = label;
          const seg = document.createElement("div");
          seg.className = "segmented";
          values.forEach((v) => {
            const btn = document.createElement("button");
            btn.type = "button";
            btn.className = "seg-btn";
            btn.textContent = v;
            btn.setAttribute("aria-pressed", String(v === active));
            btn.addEventListener("click", () => {
              onPick(v);
              renderBenchmarks();
            });
            seg.appendChild(btn);
          });
          wrap.appendChild(lbl);
          wrap.appendChild(seg);
          return wrap;
        };

        realContainer.innerHTML = "";
        const toolbar = document.createElement("div");
        toolbar.className = "bench-toolbar";
        toolbar.appendChild(
          makeGroup(currentLang === "es" ? "Medio" : "Medium", mediums, realMedium, (v) => {
            realMedium = v;
          })
        );
        toolbar.appendChild(
          makeGroup(currentLang === "es" ? "Seguridad" : "Security", modes, realMode, (v) => {
            realMode = v;
          })
        );
        if (resolutions.length > 2) {
          toolbar.appendChild(
            makeGroup(currentLang === "es" ? "Resolución" : "Resolution", resolutions, realRes, (v) => {
              realRes = v;
            })
          );
        }
        realContainer.appendChild(toolbar);

        const maxRealP99 = Math.max(1, ...filtered.map((x) => Number(x.rtt_p99_ms) || 0));
        const maxRealJit = Math.max(0.5, ...filtered.map((x) => Number(x.jitter_mean_ms) || 0));
        const list = document.createElement("div");
        list.className = "bar-list";
        filtered.forEach((x) => {
          const p50 = Number(x.rtt_p50_ms) || 0;
          const p99 = Number(x.rtt_p99_ms) || 0;
          const jit = Number(x.jitter_mean_ms) || 0;
          const fps = Number(x.fps_avg) || 0;
          const mbps = (Number(x.bitrate_kbps_avg) || 0) / 1000;
          const p50Pct = Math.min(100, (p50 / maxRealP99) * 100);
          const p99Pct = Math.min(100, (p99 / maxRealP99) * 100);
          const jitPct = Math.min(100, (jit / maxRealJit) * 100);
          const row = document.createElement("div");
          row.className = "bar-row";
          row.innerHTML = `
            <div class="bar-head">
              <div class="bar-name">
                <span>${x.protocol || "Stream"}</span>
                <span class="badge badge-teal">${x.security_mode || "—"}</span>
                ${x.medium ? `<span class="badge">${x.medium}</span>` : ""}
                ${x.resolution && x.resolution !== "current" ? `<span class="badge">${x.resolution}</span>` : ""}
              </div>
              <div class="bar-metrics">
                <span><strong>${fps.toFixed(0)}</strong> fps</span>
                <span>${mbps.toFixed(2)} Mbps</span>
              </div>
            </div>
            <div class="bar-subgrid">
              <div class="bar-metric-block">
                <div class="bar-metric-caption">
                  <span>RTT p50 / p99</span>
                  <span><strong>${p50.toFixed(1)}</strong> / ${p99.toFixed(1)} ms</span>
                </div>
                <div class="bar-track" aria-hidden="true">
                  <div class="bar-fill-p99" style="inline-size: ${Math.max(2, p99Pct).toFixed(1)}%"></div>
                  <div class="bar-fill-p50" style="inline-size: ${Math.max(1.5, p50Pct).toFixed(1)}%"></div>
                </div>
              </div>
              <div class="bar-metric-block">
                <div class="bar-metric-caption">
                  <span>Jitter</span>
                  <strong>${jit.toFixed(2)} ms</strong>
                </div>
                <div class="bar-track" aria-hidden="true">
                  <div class="bar-fill-jitter" style="inline-size: ${Math.max(2, jitPct).toFixed(1)}%"></div>
                </div>
              </div>
            </div>
          `;
          list.appendChild(row);
        });
        realContainer.appendChild(list);

        const wrap = document.createElement("div");
        wrap.className = "table-wrapper";
        wrap.tabIndex = 0;
        wrap.setAttribute("role", "region");
        wrap.setAttribute("aria-label", "Real-device benchmark results");
        const tbl = document.createElement("table");
        tbl.className = "bench-table";
        tbl.innerHTML = `
          <caption>${currentLang === "es" ? "Resultados reales Android → PC (10 s por escenario, 2 s warm-up)" : "Real Android → PC results (10 s per scenario, 2 s warm-up)"}</caption>
          <thead>
            <tr>
              <th>Protocol</th>
              <th>Security</th>
              <th>Res</th>
              <th>Connect (ms)</th>
              <th>RTT p50 (ms)</th>
              <th>RTT p99 (ms)</th>
              <th>Jitter (ms)</th>
              <th>FPS</th>
              <th>Mbps</th>
            </tr>
          </thead>
          <tbody></tbody>
        `;
        const tb = tbl.querySelector("tbody");
        filtered.forEach((x) => {
          const tr = document.createElement("tr");
          const mbps = (Number(x.bitrate_kbps_avg) || 0) / 1000;
          tr.innerHTML = `
            <th>${x.protocol || "—"}</th>
            <td data-label="Security">${x.security_mode || "—"}</td>
            <td data-label="Res">${x.resolution || "—"}</td>
            <td data-label="Connect (ms)">${x.connect_ms ?? "—"}</td>
            <td data-label="RTT p50 (ms)">${(Number(x.rtt_p50_ms) || 0).toFixed(2)}</td>
            <td data-label="RTT p99 (ms)">${(Number(x.rtt_p99_ms) || 0).toFixed(2)}</td>
            <td data-label="Jitter (ms)">${(Number(x.jitter_mean_ms) || 0).toFixed(2)}</td>
            <td data-label="FPS">${(Number(x.fps_avg) || 0).toFixed(1)}</td>
            <td data-label="Mbps">${mbps.toFixed(2)}</td>
          `;
          tb.appendChild(tr);
        });
        wrap.appendChild(tbl);
        realContainer.appendChild(wrap);
      }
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
    applyTranslations();

    benchData = await fetchBenchJson();
    if (benchData) {
      if (typeof window.__refreshStudioConsole === "function") {
        window.__refreshStudioConsole();
      }
      renderBenchmarks();
    } else {
      const realContainer = document.getElementById("real-device-bench");
      if (realContainer) {
        realContainer.innerHTML = `<div class="real-empty-state"><p>${t("real.empty")}</p></div>`;
      }
    }

    loadGitHubData();
  });
})();

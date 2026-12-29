import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

// C-FFI Typedefs for native koestream_audio.cpp (pure dart:ffi, zero external packages)
typedef _AudioListOutputsC = Int32 Function(Pointer<Uint8> outJson, Int32 maxLen);
typedef _AudioListOutputsDart = int Function(Pointer<Uint8> outJson, int maxLen);

typedef _AudioOpenOutputC = Int32 Function(
    Pointer<Uint8> deviceId, Int32 sampleRate, Int32 channels);
typedef _AudioOpenOutputDart = int Function(
    Pointer<Uint8> deviceId, int sampleRate, int channels);

typedef _AudioPushPcmC = Double Function(
    Pointer<Int16> pcmSamples, Int32 sampleCount, Double volumeGain);
typedef _AudioPushPcmDart = double Function(
    Pointer<Int16> pcmSamples, int sampleCount, double volumeGain);

typedef _AudioCloseOutputC = Void Function();
typedef _AudioCloseOutputDart = void Function();

typedef _MallocC = Pointer<Void> Function(IntPtr size);
typedef _MallocDart = Pointer<Void> Function(int size);
typedef _FreeC = Void Function(Pointer<Void> ptr);
typedef _FreeDart = void Function(Pointer<Void> ptr);

/// Native C-FFI Bridge to `native/audio/koestream_audio.cpp` (Windows Core Audio WASAPI).
class NativeWasapiBridge {
  static final NativeWasapiBridge instance = NativeWasapiBridge._();

  _AudioListOutputsDart? _listOutputs;
  _AudioOpenOutputDart? _openOutput;
  _AudioPushPcmDart? _pushPcm;
  _AudioCloseOutputDart? _closeOutput;
  _MallocDart? _malloc;
  _FreeDart? _free;

  Pointer<Int16>? _pcmBuffer;
  int _pcmBufferCapacitySamples = 0;

  NativeWasapiBridge._() {
    if (!Platform.isWindows) return;
    try {
      final exe = DynamicLibrary.executable();
      _listOutputs = exe.lookupFunction<_AudioListOutputsC, _AudioListOutputsDart>(
          'koestream_audio_list_outputs');
      _openOutput = exe.lookupFunction<_AudioOpenOutputC, _AudioOpenOutputDart>(
          'koestream_audio_open_output');
      _pushPcm = exe.lookupFunction<_AudioPushPcmC, _AudioPushPcmDart>(
          'koestream_audio_push_pcm');
      _closeOutput = exe.lookupFunction<_AudioCloseOutputC, _AudioCloseOutputDart>(
          'koestream_audio_close_output');

      final msvcrt = DynamicLibrary.open('msvcrt.dll');
      _malloc = msvcrt.lookupFunction<_MallocC, _MallocDart>('malloc');
      _free = msvcrt.lookupFunction<_FreeC, _FreeDart>('free');
    } catch (_) {
      _listOutputs = null;
      _openOutput = null;
      _pushPcm = null;
      _closeOutput = null;
    }
  }

  bool get isSupported =>
      Platform.isWindows &&
      _listOutputs != null &&
      _openOutput != null &&
      _pushPcm != null &&
      _malloc != null &&
      _free != null;

  /// Lists all active Windows WASAPI render endpoints (`[{"id":"...","name":"..."}]`).
  List<Map<String, String>> listOutputDevices() {
    if (!isSupported) return const [];
    const maxLen = 16384;
    final ptr = _malloc!(maxLen).cast<Uint8>();
    if (ptr == nullptr) return const [];
    try {
      final written = _listOutputs!(ptr, maxLen);
      if (written <= 2) return const [];
      final jsonStr = utf8.decode(ptr.asTypedList(written), allowMalformed: true);
      final decoded = json.decode(jsonStr);
      if (decoded is! List) return const [];
      return decoded
          .whereType<Map>()
          .map((m) => {
                'id': (m['id'] ?? '').toString(),
                'name': (m['name'] ?? '').toString(),
              })
          .toList();
    } catch (_) {
      return const [];
    } finally {
      _free!(ptr.cast<Void>());
    }
  }

  /// Opens the target WASAPI output endpoint (`CABLE Input`, physical speaker, or `'default'`).
  bool openOutput({
    required String deviceId,
    int sampleRate = 48000,
    int channels = 1,
  }) {
    if (!isSupported) return false;
    final utf8Bytes = utf8.encode(deviceId);
    final ptr = _malloc!(utf8Bytes.length + 1).cast<Uint8>();
    if (ptr == nullptr) return false;
    try {
      final list = ptr.asTypedList(utf8Bytes.length + 1);
      list.setRange(0, utf8Bytes.length, utf8Bytes);
      list[utf8Bytes.length] = 0;
      return _openOutput!(ptr, sampleRate, channels) == 0;
    } catch (_) {
      return false;
    } finally {
      _free!(ptr.cast<Void>());
    }
  }

  /// Pushes 16-bit little-endian PCM samples directly to the active WASAPI render client
  /// and returns the real-time RMS VU audio level (`0.0 .. 1.0`).
  double pushPcm16Bytes(Uint8List pcmBytes, {double volumeGain = 1.0}) {
    if (pcmBytes.length < 2) return 0.0;
    final sampleCount = pcmBytes.length ~/ 2;

    if (!isSupported) {
      // Compute pure-Dart RMS VU level when running in unit tests or non-Windows
      final bd = ByteData.sublistView(pcmBytes);
      var sumSq = 0.0;
      for (var i = 0; i < sampleCount; i++) {
        final s = bd.getInt16(i * 2, Endian.little) / 32768.0;
        sumSq += s * s;
      }
      final rms = sqrt(sumSq / sampleCount);
      return (rms * 10.0).clamp(0.0, 1.0);
    }

    if (_pcmBuffer == null || _pcmBufferCapacitySamples < sampleCount) {
      if (_pcmBuffer != null) {
        _free!(_pcmBuffer!.cast<Void>());
      }
      _pcmBuffer = _malloc!(sampleCount * 2).cast<Int16>();
      _pcmBufferCapacitySamples = _pcmBuffer != nullptr ? sampleCount : 0;
    }
    if (_pcmBuffer == null || _pcmBuffer == nullptr) return 0.0;

    final byteView = _pcmBuffer!.cast<Uint8>().asTypedList(sampleCount * 2);
    byteView.setRange(0, sampleCount * 2, pcmBytes);
    return _pushPcm!(_pcmBuffer!, sampleCount, volumeGain).clamp(0.0, 1.0);
  }

  void closeOutput() {
    if (!isSupported) return;
    try {
      _closeOutput?.call();
    } catch (_) {}
  }
}

class VirtualAudioEndpoint {
  final String id;
  final String name;
  final String driverType; // 'VB-CABLE', 'Virtual-Cables', 'VoiceMeeter', 'Sonar', 'Wave Link', 'Voicemod', 'VAC', 'Steam', 'PipeWire', 'Virtual'

  const VirtualAudioEndpoint({
    required this.id,
    required this.name,
    required this.driverType,
  });

  /// Returns the matching recording/microphone name that users should pick in
  /// Discord, Zoom, Google Meet, or OBS for this virtual audio output endpoint.
  String get recommendedCaptureName {
    switch (driverType) {
      case 'VB-CABLE':
        return 'CABLE Output (VB-Audio Virtual Cable)';
      case 'Virtual-Cables':
        return name;
      case 'VoiceMeeter':
        return 'VoiceMeeter Output (VB-Audio VoiceMeeter VAIO)';
      case 'Sonar':
        return 'SteelSeries Sonar - Microphone';
      case 'Wave Link':
        return 'Wave Link Stream / MicrophoneFX';
      case 'Voicemod':
        return 'Voicemod Virtual Audio Device';
      case 'VAC':
        return 'Line 1 (Virtual Audio Cable)';
      case 'Steam':
        return 'Steam Streaming Microphone';
      case 'PipeWire':
        return 'KoeStream_Virtual_Mic';
      default:
        return name;
    }
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is VirtualAudioEndpoint &&
          runtimeType == other.runtimeType &&
          id == other.id;

  @override
  int get hashCode => id.hashCode;
}

class _VirtualAudioDriverRule {
  final List<String> keywords;
  final String driverType;
  final int priority;

  const _VirtualAudioDriverRule({
    required this.keywords,
    required this.driverType,
    required this.priority,
  });
}

/// Abstract Object-Oriented base class for OS-specific Virtual Microphone routing.
///
/// Implements the **Strategy & Template Method** patterns:
/// - Subclasses ([WindowsWasapiAudioRouter], [LinuxPipeWireAudioRouter]) encapsulate
///   OS-specific audio environment preparation, virtual cable endpoint discovery, and
///   dynamic virtual microphone creation/cleanup.
abstract class VirtualAudioRouter {
  /// Target operating system identifier (`'windows'` or `'linux'`).
  String get platformId;

  /// Human-readable description of the underlying audio subsystem.
  String get audioSubsystemName;

  const VirtualAudioRouter();

  /// Prepares the host operating system's audio environment prior to streaming
  /// (e.g., disabling Windows Communications Audio Ducking).
  Future<void> prepareAudioEnvironment() async {}

  /// Enumerates and prioritizes virtual audio cable endpoints available on the host.
  Future<List<VirtualAudioEndpoint>> detectEndpoints();

  /// Initializes or dynamically creates the virtual microphone device if required by the OS.
  Future<bool> initializeVirtualMic() async => true;

  /// Releases or unloads dynamically created virtual microphone modules on exit.
  Future<void> disposeVirtualMic() async {}

  /// Template helper that sorts discovered endpoints using [driverPriority].
  List<VirtualAudioEndpoint> prioritizeEndpoints(
    List<VirtualAudioEndpoint> endpoints,
  ) {
    final sorted = List<VirtualAudioEndpoint>.from(endpoints);
    sorted.sort(
      (a, b) => WindowsWasapiAudioRouter.driverPriority(a.driverType)
          .compareTo(WindowsWasapiAudioRouter.driverPriority(b.driverType)),
    );
    return sorted;
  }
}

/// Concrete **Windows WASAPI** Virtual Audio Router.
///
/// - Disables Windows Communications Audio Ducking (`UserDuckingPreference = 3`) so
///   system audio is never attenuated by 80% when the virtual mic is active.
/// - Enumerates `VB-CABLE`, `Virtual-Cables`, `VoiceMeeter`, `SteelSeries Sonar`,
///   `Elgato Wave Link`, `Voicemod`, `VAC`, and `Steam Streaming Microphone` via native
///   C++ WASAPI `IMMDeviceEnumerator` FFI with a PowerShell `Win32_SoundDevice` fallback.
/// - Returns an empty list when no virtual audio driver is installed so KoeStream
///   never routes microphone audio into physical speakers by accident.
class WindowsWasapiAudioRouter extends VirtualAudioRouter {
  static const List<_VirtualAudioDriverRule> _driverRules = [
    _VirtualAudioDriverRule(
      keywords: ['cable input', 'vb-audio point', 'vb-audio virtual'],
      driverType: 'VB-CABLE',
      priority: 0,
    ),
    _VirtualAudioDriverRule(
      keywords: ['virtual cable'],
      driverType: 'Virtual-Cables',
      priority: 1,
    ),
    _VirtualAudioDriverRule(
      keywords: ['voicemeeter'],
      driverType: 'VoiceMeeter',
      priority: 2,
    ),
    _VirtualAudioDriverRule(
      keywords: ['sonar'],
      driverType: 'Sonar',
      priority: 3,
    ),
    _VirtualAudioDriverRule(
      keywords: ['wave link'],
      driverType: 'Wave Link',
      priority: 4,
    ),
    _VirtualAudioDriverRule(
      keywords: ['voicemod'],
      driverType: 'Voicemod',
      priority: 5,
    ),
    _VirtualAudioDriverRule(
      keywords: ['line 1', 'virtual audio cable'],
      driverType: 'VAC',
      priority: 6,
    ),
    _VirtualAudioDriverRule(
      keywords: ['steam'],
      driverType: 'Steam',
      priority: 7,
    ),
    _VirtualAudioDriverRule(
      keywords: ['vb-audio', 'cable', 'virtual'],
      driverType: 'Virtual',
      priority: 8,
    ),
  ];

  final List<Map<String, String>> Function()? outputDevicesProvider;
  final Future<List<String>> Function()? cimDeviceNamesProvider;
  final bool? isWindowsOverride;

  const WindowsWasapiAudioRouter({
    this.outputDevicesProvider,
    this.cimDeviceNamesProvider,
    this.isWindowsOverride,
  });

  /// Classifies a WASAPI/sound device name into a known virtual audio driver type,
  /// or returns `null` for physical speakers/headphones or 16ch Hi-Fi endpoints.
  static String? classifyEndpointName(String rawName) {
    final label = rawName.toLowerCase();
    // Exclude 16-channel Hi-Fi cable endpoint ('cable in 16ch') which does not feed standard CABLE Output
    if (label.isEmpty || label.contains('16ch')) return null;
    for (final rule in _driverRules) {
      for (final kw in rule.keywords) {
        if (label.contains(kw)) {
          return rule.driverType;
        }
      }
    }
    return null;
  }

  /// Returns true if [rawName] corresponds to a supported virtual audio endpoint.
  static bool isSupportedVirtualEndpointName(String rawName) =>
      classifyEndpointName(rawName) != null;

  /// Sort order priority for known virtual audio driver types.
  static int driverPriority(String driverType) {
    for (final rule in _driverRules) {
      if (rule.driverType == driverType) return rule.priority;
    }
    return 99;
  }

  @override
  String get platformId => 'windows';

  @override
  String get audioSubsystemName => 'Windows WASAPI Direct Endpoint Router';

  @override
  Future<void> prepareAudioEnvironment() async {
    if (!(isWindowsOverride ?? Platform.isWindows)) return;
    if (outputDevicesProvider != null || cimDeviceNamesProvider != null) return;
    try {
      await Process.run('reg', [
        'add',
        r'HKCU\Software\Microsoft\Multimedia\Audio',
        '/v',
        'UserDuckingPreference',
        '/t',
        'REG_DWORD',
        '/d',
        '3',
        '/f',
      ]);
    } catch (_) {}
  }

  @override
  Future<List<VirtualAudioEndpoint>> detectEndpoints() async {
    await prepareAudioEnvironment();
    final endpoints = <VirtualAudioEndpoint>[];
    final seenIds = <String>{};

    if (isWindowsOverride ?? Platform.isWindows) {
      try {
        final devices = outputDevicesProvider != null
            ? outputDevicesProvider!()
            : NativeWasapiBridge.instance.listOutputDevices();
        for (final d in devices) {
          final id = d['id'] ?? '';
          final rawName = d['name'] ?? '';
          final driverType = classifyEndpointName(rawName);
          if (driverType == null || id.isEmpty || !seenIds.add(id)) continue;
          endpoints.add(
            VirtualAudioEndpoint(
              id: id,
              name: rawName.isNotEmpty ? rawName : id,
              driverType: driverType,
            ),
          );
        }
      } catch (_) {}

      // Fallback inspection via PowerShell CIM only when WASAPI FFI is unavailable (e.g., tests)
      if (endpoints.isEmpty &&
          (cimDeviceNamesProvider != null || !NativeWasapiBridge.instance.isSupported)) {
        try {
          final deviceNames = cimDeviceNamesProvider != null
              ? await cimDeviceNamesProvider!()
              : (await Process.run('powershell', [
                  '-NoProfile',
                  '-Command',
                  'Get-CimInstance Win32_SoundDevice | Select-Object -ExpandProperty Name',
                ]))
                  .stdout
                  .toString()
                  .split(RegExp(r'\r?\n'));
          for (final rawLine in deviceNames) {
            final name = rawLine.trim();
            final driverType = classifyEndpointName(name);
            if (driverType == null) continue;
            final syntheticId =
                'cim_${driverType.toLowerCase().replaceAll(' ', '_')}';
            if (!seenIds.add(syntheticId)) continue;
            endpoints.add(
              VirtualAudioEndpoint(
                id: syntheticId,
                name: name,
                driverType: driverType,
              ),
            );
          }
        } catch (_) {}
      }
    }

    return prioritizeEndpoints(endpoints);
  }
}

/// Concrete **Linux PipeWire / PulseAudio** Virtual Audio Router.
///
/// Dynamically creates and tears down a zero-driver `KoeStream Virtual Mic` using
/// `pactl load-module module-null-sink` + `module-remap-source`.
class LinuxPipeWireAudioRouter extends VirtualAudioRouter {
  int? _nullSinkModuleId;
  int? _remapSourceModuleId;

  LinuxPipeWireAudioRouter();

  @override
  String get platformId => 'linux';

  @override
  String get audioSubsystemName => 'Linux PipeWire / PulseAudio Null-Sink';

  @override
  Future<List<VirtualAudioEndpoint>> detectEndpoints() async {
    return const [
      VirtualAudioEndpoint(
        id: 'pipewire_koestream_sink',
        name: 'KoeStream Virtual Mic (PipeWire / PulseAudio)',
        driverType: 'PipeWire',
      ),
    ];
  }

  @override
  Future<bool> initializeVirtualMic() async {
    if (!Platform.isLinux) return true;
    try {
      final sinkRes = await Process.run('pactl', [
        'load-module',
        'module-null-sink',
        'sink_name=KoeStream_Sink',
        'sink_properties=device.description="KoeStream_Audio_Bridge"',
      ]);
      if (sinkRes.exitCode == 0) {
        _nullSinkModuleId = int.tryParse(sinkRes.stdout.toString().trim());
      }
      final sourceRes = await Process.run('pactl', [
        'load-module',
        'module-remap-source',
        'master=KoeStream_Sink.monitor',
        'source_name=KoeStream_Virtual_Mic',
        'source_properties=device.description="KoeStream_Virtual_Mic"',
      ]);
      if (sourceRes.exitCode == 0) {
        _remapSourceModuleId = int.tryParse(sourceRes.stdout.toString().trim());
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> disposeVirtualMic() async {
    if (!Platform.isLinux) return;
    try {
      if (_remapSourceModuleId != null) {
        await Process.run(
          'pactl',
          ['unload-module', '$_remapSourceModuleId'],
        );
      }
      if (_nullSinkModuleId != null) {
        await Process.run(
          'pactl',
          ['unload-module', '$_nullSinkModuleId'],
        );
      }
    } catch (_) {}
  }
}

/// Factory that resolves the polymorphic [VirtualAudioRouter] for the active OS
/// or an explicit target platform.
class VirtualAudioRouterFactory {
  static VirtualAudioRouter createForHost() {
    if (Platform.isLinux) {
      return LinuxPipeWireAudioRouter();
    }
    return const WindowsWasapiAudioRouter();
  }

  static VirtualAudioRouter createForPlatform(String platformId) {
    if (platformId.toLowerCase() == 'linux') {
      return LinuxPipeWireAudioRouter();
    }
    return const WindowsWasapiAudioRouter();
  }
}

/// Cross-Platform Virtual Microphone Routing Service (Context in the Strategy Pattern).
///
/// Delegates OS-specific audio environment preparation, endpoint detection, and
/// PipeWire/WASAPI lifecycle operations polymorphically to [router].
class VirtualAudioService {
  final VirtualAudioRouter router;
  VirtualAudioEndpoint? _selectedEndpoint;
  List<VirtualAudioEndpoint> _detectedEndpoints = const [];

  VirtualAudioService({VirtualAudioRouter? router})
      : router = router ?? VirtualAudioRouterFactory.createForHost();

  VirtualAudioEndpoint? get selectedEndpoint => _selectedEndpoint;
  List<VirtualAudioEndpoint> get detectedEndpoints => _detectedEndpoints;
  bool get hasVirtualMicDriver => _detectedEndpoints.isNotEmpty;

  void selectEndpoint(VirtualAudioEndpoint endpoint) {
    _selectedEndpoint = endpoint;
  }

  /// Prepares the OS audio environment (disables Windows audio ducking on Windows).
  Future<void> disableWindowsAudioDucking() =>
      router.prepareAudioEnvironment();

  /// Detects installed virtual audio cable endpoints via the polymorphic [router].
  Future<List<VirtualAudioEndpoint>> detectVirtualAudioEndpoints() async {
    final endpoints = await router.detectEndpoints();
    _detectedEndpoints = List.unmodifiable(endpoints);
    if (endpoints.isEmpty) {
      _selectedEndpoint = null;
    } else if (_selectedEndpoint == null ||
        !endpoints.any((e) => e.id == _selectedEndpoint!.id)) {
      _selectedEndpoint = endpoints.first;
    } else {
      _selectedEndpoint = endpoints.firstWhere(
        (e) => e.id == _selectedEndpoint!.id,
      );
    }
    return endpoints;
  }

  /// Initializes the virtual microphone device via the polymorphic [router].
  Future<bool> ensureLinuxVirtualMicCreated() => router.initializeVirtualMic();

  /// Releases dynamically created virtual microphone modules via the polymorphic [router].
  Future<void> disposeLinuxVirtualMic() => router.disposeVirtualMic();
}

import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

enum VirtualCamBackend {
  unityCapture('KoeStream Virtual Camera (DirectShow 1080p - Sin parpadeo)'),
  obsSharedMemory('OBS Virtual Camera (Legado)'),
  linuxV4l2Loopback('Linux v4l2loopback (/dev/video2)'),
  none('None / External Stream URL Only');

  final String label;
  const VirtualCamBackend(this.label);
}

/// Abstract Object-Oriented base class for all Virtual Camera drivers.
///
/// Implements the **Strategy & Template Method** patterns:
/// - Subclasses ([ObsSharedMemoryVirtualCamDriver], [LinuxV4l2LoopbackDriver],
///   [NoOpVirtualCamDriver]) inherit the 12-byte binary frame header framing
///   (`packFramePacket`) and define their own OS detection and shared-memory /
///   loopback injection logic.
abstract class VirtualCamDriver {
  static const int defaultBridgePort = 8768;

  /// The enum identifier associated with this driver.
  VirtualCamBackend get backend;

  /// Human-readable driver name.
  String get driverName => backend.label;

  /// Target operating system identifier (`'windows'`, `'linux'`, `'any'`).
  String get targetPlatform;

  /// Whether this driver is currently active and accepting frames.
  bool get isActive;

  /// Probes the host operating system to determine if this virtual camera driver is installed.
  Future<bool> isAvailableOnHost();

  /// Starts the virtual camera pipeline at the given resolution and frame rate.
  Future<bool> start({
    required int width,
    required int height,
    required int fps,
  });

  /// Template method that packs a raw RGB24/RGBA32 pixel buffer with its 12-byte
  /// Big-Endian metadata header (`[payloadLength (4B), width (4B), height (4B)]`).
  Uint8List packFramePacket(Uint8List pixelBuffer, int width, int height) {
    final len = pixelBuffer.length;
    final packet = Uint8List(12 + len);
    final bd = ByteData.sublistView(packet);
    bd.setUint32(0, len, Endian.big);
    bd.setUint32(4, width, Endian.big);
    bd.setUint32(8, height, Endian.big);
    packet.setRange(12, packet.length, pixelBuffer);
    return packet;
  }

  /// Pushes a decoded frame to the virtual camera driver.
  void pushFrame(Uint8List pixelBuffer, int width, int height);

  /// Stops the virtual camera driver and releases OS handles/sockets.
  Future<void> stop();
}

/// Abstract intermediate OOP class for Windows DirectShow / Shared-Memory drivers.
abstract class WindowsBridgeVirtualCamDriver extends VirtualCamDriver {
  bool _active = false;
  Process? _bridgeProcess;
  Socket? _bridgeSocket;
  bool _isConnectingSocket = false;
  final int bridgePort;

  WindowsBridgeVirtualCamDriver({
    this.bridgePort = VirtualCamDriver.defaultBridgePort,
  });

  @override
  String get targetPlatform => 'windows';

  @override
  bool get isActive => _active;

  String? _resolveBridgeScriptPath() {
    final candidates = [
      'scripts/koestream_vcam_bridge.py',
      'koestream_vcam_bridge.py',
      '${File(Platform.resolvedExecutable).parent.path}/scripts/koestream_vcam_bridge.py',
      '${File(Platform.resolvedExecutable).parent.path}/data/flutter_assets/scripts/koestream_vcam_bridge.py',
    ];
    for (final p in candidates) {
      if (File(p).existsSync()) return p;
    }
    return null;
  }

  Future<void> _ensureSocketConnected() async {
    if (!_active || _bridgeSocket != null || _isConnectingSocket) return;
    _isConnectingSocket = true;
    for (var i = 0; i < 8; i++) {
      if (!_active) break;
      try {
        final s = await Socket.connect('127.0.0.1', bridgePort,
            timeout: const Duration(milliseconds: 600));
        s.setOption(SocketOption.tcpNoDelay, true);
        _bridgeSocket = s;
        break;
      } catch (_) {
        await Future.delayed(const Duration(milliseconds: 350));
      }
    }
    _isConnectingSocket = false;
  }

  @override
  Future<bool> start({
    required int width,
    required int height,
    required int fps,
  }) async {
    await stop();
    _active = true;
    if (!Platform.isWindows) return _active;

    final scriptPath = _resolveBridgeScriptPath();
    if (scriptPath != null) {
      for (final pyExec in ['python', 'python3', 'py']) {
        try {
          _bridgeProcess = await Process.start(pyExec, [
            scriptPath,
            '--width',
            '$width',
            '--height',
            '$height',
            '--fps',
            '$fps',
            '--port',
            '$bridgePort',
          ]);
          break;
        } catch (_) {}
      }
    }

    _ensureSocketConnected();
    return _active;
  }

  @override
  void pushFrame(Uint8List pixelBuffer, int width, int height) {
    if (!_active) return;
    if (_bridgeSocket == null) {
      _ensureSocketConnected();
      return;
    }
    try {
      final packet = packFramePacket(pixelBuffer, width, height);
      _bridgeSocket?.add(packet);
    } catch (_) {
      _bridgeSocket = null;
      _ensureSocketConnected();
    }
  }

  @override
  Future<void> stop() async {
    _active = false;
    _isConnectingSocket = false;
    try {
      await _bridgeSocket?.close();
    } catch (_) {}
    _bridgeSocket = null;
    try {
      _bridgeProcess?.kill();
    } catch (_) {}
    _bridgeProcess = null;
  }
}

// C-FFI Typedefs for native koestream_vcam (pure dart:ffi, zero external packages)
typedef _VcamOpenC = Int32 Function(
    Int32 width, Int32 height, Int32 fps, Int32 backendType);
typedef _VcamOpenDart = int Function(
    int width, int height, int fps, int backendType);

typedef _VcamGetBufC = Pointer<Uint8> Function(Int32 byteSize);
typedef _VcamGetBufDart = Pointer<Uint8> Function(int byteSize);

typedef _VcamPushC = Int32 Function(
    Pointer<Uint8> pixelData, Int32 srcW, Int32 srcH);
typedef _VcamPushDart = int Function(
    Pointer<Uint8> pixelData, int srcW, int srcH);

typedef _VcamPushChannelsC = Int32 Function(
    Pointer<Uint8> pixelData, Int32 srcW, Int32 srcH, Int32 channels);
typedef _VcamPushChannelsDart = int Function(
    Pointer<Uint8> pixelData, int srcW, int srcH, int channels);

typedef _VcamCloseC = Void Function();
typedef _VcamCloseDart = void Function();

/// Concrete Windows driver targeting **KoeStream Virtual Camera (UnityCapture DirectShow filter)**
/// (`CLSID {5C2CD55C-92AD-4999-8666-912BD3E70010}`).
///
/// Uses high-performance native C++ Shared Memory FFI (`UnityCapture_Data`) with Win32 Mutex & Events.
/// Zero-conversion RGBA32 pipeline with native Hold-Last-Frame semantics (100% flicker-free in Google Meet / Zoom / Discord).
class UnityCaptureVirtualCamDriver extends VirtualCamDriver {
  bool _nativeFfiActive = false;
  _VcamOpenDart? _nativeOpen;
  _VcamGetBufDart? _nativeGetBuf;
  _VcamPushDart? _nativePush;
  _VcamPushChannelsDart? _nativePushChannels;
  _VcamCloseDart? _nativeClose;

  UnityCaptureVirtualCamDriver() {
    _bindNativeFfi();
  }

  void _bindNativeFfi() {
    if (!Platform.isWindows) return;
    try {
      final lib = DynamicLibrary.executable();
      _nativeOpen =
          lib.lookupFunction<_VcamOpenC, _VcamOpenDart>('koestream_vcam_open');
      _nativeGetBuf = lib.lookupFunction<_VcamGetBufC, _VcamGetBufDart>(
          'koestream_vcam_get_input_buffer');
      _nativePush = lib.lookupFunction<_VcamPushC, _VcamPushDart>(
          'koestream_vcam_push_frame');
      try {
        _nativePushChannels = lib.lookupFunction<_VcamPushChannelsC,
            _VcamPushChannelsDart>('koestream_vcam_push_frame_channels');
      } catch (_) {
        _nativePushChannels = null;
      }
      _nativeClose = lib
          .lookupFunction<_VcamCloseC, _VcamCloseDart>('koestream_vcam_close');
    } catch (_) {
      _nativeOpen = null;
      _nativeGetBuf = null;
      _nativePush = null;
      _nativePushChannels = null;
      _nativeClose = null;
    }
  }

  @override
  VirtualCamBackend get backend => VirtualCamBackend.unityCapture;

  @override
  String get targetPlatform => 'windows';

  @override
  bool get isActive => _nativeFfiActive;

  @override
  Future<bool> isAvailableOnHost() async {
    return Platform.isWindows;
  }

  @override
  Future<bool> start({
    required int width,
    required int height,
    required int fps,
  }) async {
    if (Platform.isWindows && _nativeOpen != null) {
      try {
        // Backend type 2 = UnityCapture / KoeStream Virtual Camera DirectShow Filter
        final res = _nativeOpen!(
          width > 0 ? width : 1920,
          height > 0 ? height : 1080,
          fps > 0 ? fps : 30,
          2,
        );
        if (res == 0) {
          _nativeFfiActive = true;
          return true;
        }
      } catch (_) {}
    }
    return false;
  }

  @override
  void pushFrame(Uint8List pixelBuffer, int width, int height) {
    if (_nativeFfiActive &&
        _nativeGetBuf != null &&
        (_nativePushChannels != null || _nativePush != null)) {
      try {
        final ptr = _nativeGetBuf!(pixelBuffer.length);
        if (ptr != nullptr) {
          ptr
              .asTypedList(pixelBuffer.length)
              .setRange(0, pixelBuffer.length, pixelBuffer);
          final channels = (width > 0 &&
                  height > 0 &&
                  pixelBuffer.length >= width * height * 3)
              ? (pixelBuffer.length == width * height * 3 ? 3 : 4)
              : 4;
          if (_nativePushChannels != null) {
            _nativePushChannels!(ptr, width, height, channels);
          } else {
            _nativePush!(ptr, width, height);
          }
        }
      } catch (_) {}
    }
  }

  @override
  Future<void> stop() async {
    if (_nativeFfiActive) {
      _nativeFfiActive = false;
      try {
        _nativeClose?.call();
      } catch (_) {}
    }
  }
}

/// Concrete Windows driver targeting **OBS Virtual Camera**
/// (`CLSID {A3FCE0F5-3493-419F-958A-ABA1250EC20B}`).
///
/// Uses high-performance native C++ Shared Memory FFI (`OBSVirtualCamVideo`)
/// following OBS Studio's exact `shared-memory-queue.c` specification (`write_idx` + `read_idx`),
/// with **zero external dependencies**.
class ObsSharedMemoryVirtualCamDriver extends WindowsBridgeVirtualCamDriver {
  static const String obsClsidRegistryPath =
      r'HKLM\SOFTWARE\Classes\CLSID\{A3FCE0F5-3493-419F-958A-ABA1250EC20B}';

  bool _nativeFfiActive = false;
  _VcamOpenDart? _nativeOpen;
  _VcamGetBufDart? _nativeGetBuf;
  _VcamPushDart? _nativePush;
  _VcamPushChannelsDart? _nativePushChannels;
  _VcamCloseDart? _nativeClose;

  ObsSharedMemoryVirtualCamDriver({super.bridgePort}) {
    _bindNativeFfi();
  }

  void _bindNativeFfi() {
    if (!Platform.isWindows) return;
    try {
      final lib = DynamicLibrary.executable();
      _nativeOpen =
          lib.lookupFunction<_VcamOpenC, _VcamOpenDart>('koestream_vcam_open');
      _nativeGetBuf = lib.lookupFunction<_VcamGetBufC, _VcamGetBufDart>(
          'koestream_vcam_get_input_buffer');
      _nativePush = lib.lookupFunction<_VcamPushC, _VcamPushDart>(
          'koestream_vcam_push_frame');
      try {
        _nativePushChannels = lib.lookupFunction<_VcamPushChannelsC,
            _VcamPushChannelsDart>('koestream_vcam_push_frame_channels');
      } catch (_) {
        _nativePushChannels = null;
      }
      _nativeClose = lib
          .lookupFunction<_VcamCloseC, _VcamCloseDart>('koestream_vcam_close');
    } catch (_) {
      _nativeOpen = null;
      _nativeGetBuf = null;
      _nativePush = null;
      _nativePushChannels = null;
      _nativeClose = null;
    }
  }

  @override
  VirtualCamBackend get backend => VirtualCamBackend.obsSharedMemory;

  @override
  bool get isActive => _nativeFfiActive || super.isActive;

  @override
  Future<bool> isAvailableOnHost() async {
    return Platform.isWindows;
  }

  @override
  Future<bool> start({
    required int width,
    required int height,
    required int fps,
  }) async {
    if (Platform.isWindows && _nativeOpen != null) {
      try {
        // Always open OBSVirtualCamVideo at 1920x1080 @ 30fps so DirectShow clients
        // never see a shared-memory resize/re-creation while streaming.
        final res = _nativeOpen!(1920, 1080, fps > 0 ? fps : 30, 1);
        if (res == 0) {
          _nativeFfiActive = true;
          return true;
        }
      } catch (_) {}
    }
    return super.start(width: width, height: height, fps: fps);
  }

  @override
  void pushFrame(Uint8List pixelBuffer, int width, int height) {
    if (_nativeFfiActive &&
        _nativeGetBuf != null &&
        (_nativePushChannels != null || _nativePush != null)) {
      try {
        final ptr = _nativeGetBuf!(pixelBuffer.length);
        if (ptr != nullptr) {
          ptr
              .asTypedList(pixelBuffer.length)
              .setRange(0, pixelBuffer.length, pixelBuffer);
          final channels = (width > 0 &&
                  height > 0 &&
                  pixelBuffer.length >= width * height * 3)
              ? (pixelBuffer.length == width * height * 3 ? 3 : 4)
              : 4;
          if (_nativePushChannels != null) {
            _nativePushChannels!(ptr, width, height, channels);
          } else {
            _nativePush!(ptr, width, height);
          }
          return;
        }
      } catch (_) {}
    }
    super.pushFrame(pixelBuffer, width, height);
  }

  @override
  Future<void> stop() async {
    if (_nativeFfiActive) {
      _nativeFfiActive = false;
      try {
        _nativeClose?.call();
      } catch (_) {}
    }
    await super.stop();
  }
}

/// Concrete Linux driver targeting **`v4l2loopback` (`/dev/video2`)**.
class LinuxV4l2LoopbackDriver extends VirtualCamDriver {
  final String devicePath;
  bool _active = false;
  RandomAccessFile? _deviceFile;

  LinuxV4l2LoopbackDriver({this.devicePath = '/dev/video2'});

  @override
  VirtualCamBackend get backend => VirtualCamBackend.linuxV4l2Loopback;

  @override
  String get targetPlatform => 'linux';

  @override
  bool get isActive => _active;

  @override
  Future<bool> isAvailableOnHost() async {
    if (!Platform.isLinux) return false;
    return await Directory('/sys/devices/virtual/video4linux').exists() ||
        await File(devicePath).exists();
  }

  @override
  Future<bool> start({
    required int width,
    required int height,
    required int fps,
  }) async {
    await stop();
    _active = true;
    if (Platform.isLinux && await File(devicePath).exists()) {
      try {
        _deviceFile =
            await File(devicePath).open(mode: FileMode.writeOnlyAppend);
      } catch (_) {}
    }
    return _active;
  }

  @override
  void pushFrame(Uint8List pixelBuffer, int width, int height) {
    if (!_active) return;
    try {
      _deviceFile?.writeFromSync(pixelBuffer);
    } catch (_) {}
  }

  @override
  Future<void> stop() async {
    _active = false;
    try {
      await _deviceFile?.close();
    } catch (_) {}
    _deviceFile = null;
  }
}

/// **Null-Object Pattern** implementation for [VirtualCamBackend.none].
class NoOpVirtualCamDriver extends VirtualCamDriver {
  @override
  VirtualCamBackend get backend => VirtualCamBackend.none;

  @override
  String get targetPlatform => 'any';

  @override
  bool get isActive => false;

  @override
  Future<bool> isAvailableOnHost() async => true;

  @override
  Future<bool> start({
    required int width,
    required int height,
    required int fps,
  }) async =>
      false;

  @override
  void pushFrame(Uint8List pixelBuffer, int width, int height) {}

  @override
  Future<void> stop() async {}
}

/// Factory resolving the polymorphic [VirtualCamDriver] for any [VirtualCamBackend].
class VirtualCamDriverFactory {
  static VirtualCamDriver create(VirtualCamBackend backend) {
    switch (backend) {
      case VirtualCamBackend.unityCapture:
        return UnityCaptureVirtualCamDriver();
      case VirtualCamBackend.obsSharedMemory:
        return ObsSharedMemoryVirtualCamDriver();
      case VirtualCamBackend.linuxV4l2Loopback:
        return LinuxV4l2LoopbackDriver();
      case VirtualCamBackend.none:
        return NoOpVirtualCamDriver();
    }
  }

  static List<VirtualCamDriver> allDrivers() => [
        UnityCaptureVirtualCamDriver(),
        ObsSharedMemoryVirtualCamDriver(),
        LinuxV4l2LoopbackDriver(),
        NoOpVirtualCamDriver(),
      ];
}

/// Cross-platform Virtual Camera Service orchestrator (Context in the Strategy Pattern).
class VirtualCamService {
  static const int bridgePort = VirtualCamDriver.defaultBridgePort;

  VirtualCamDriver _activeDriver = NoOpVirtualCamDriver();

  VirtualCamBackend get activeBackend => _activeDriver.backend;
  VirtualCamDriver get activeDriver => _activeDriver;
  bool get isActive => _activeDriver.isActive;

  Future<List<VirtualCamBackend>> detectAvailableBackends() async {
    final available = <VirtualCamBackend>[];
    for (final driver in VirtualCamDriverFactory.allDrivers()) {
      if (await driver.isAvailableOnHost()) {
        available.add(driver.backend);
      }
    }
    if (available.isEmpty) {
      available.add(VirtualCamBackend.none);
    }
    _activeDriver = VirtualCamDriverFactory.create(available.first);
    return available;
  }

  Future<bool> startVirtualCamera({
    required int width,
    required int height,
    required int fps,
    VirtualCamBackend? preferredBackend,
  }) async {
    if (preferredBackend != null && _activeDriver.backend != preferredBackend) {
      await stopVirtualCamera();
      _activeDriver = VirtualCamDriverFactory.create(preferredBackend);
    } else if (_activeDriver.backend == VirtualCamBackend.none) {
      await detectAvailableBackends();
    }
    return _activeDriver.start(width: width, height: height, fps: fps);
  }

  void pushFrame(Uint8List pixelBuffer, int width, int height) {
    _activeDriver.pushFrame(pixelBuffer, width, height);
  }

  Future<void> stopVirtualCamera() async {
    await _activeDriver.stop();
  }
}

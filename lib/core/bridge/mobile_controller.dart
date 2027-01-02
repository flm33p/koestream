import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import '../i18n/app_localizations.dart';
import '../updater/update_controller.dart';
import 'koestream_client.dart';

/// ChangeNotifier controller backing the Android Mobile Server UI.
/// Uses `koestream-ffi` for networking/crypto/discovery/file-transfer and
/// `MethodChannel('com.koestream.server/native')` strictly for Android SDK hardware APIs.
class MobileController extends ChangeNotifier {
  static const MethodChannel _nativeChannel =
      MethodChannel('com.koestream.server/native');

  final KoeStreamBackend backend;
  final Duration standbyGracePeriod;

  bool _initialized = false;
  bool _serverRunning = false;
  bool _standbyWhenIdle = true;
  bool _captureActive = false;
  bool _oledCurtainActive = false;
  bool _confirmIncomingTransfers = true;
  String _localIp = '127.0.0.1';
  String _activeUri = '';
  String _cipherSuite = '';
  int _connectedClients = 0;
  int _lastActiveClients = 0;
  BigInt _lastKeyframeRequests = BigInt.zero;
  Timer? _keyframeRetryTimer;
  Timer? _idleStandbyTimer;
  String? _lastError;

  StreamPreset _activePreset = StreamPreset.videoCall;
  String? _activeCustomPresetId;
  final List<CustomStreamPreset> _customPresets = [];
  Set<FfiVideoCodec> _supportedVideoCodecs = const {
    FfiVideoCodec.h264,
    FfiVideoCodec.h265,
  };
  FfiStreamConfig _config = StreamConfigHelpers.fromPreset(StreamPreset.videoCall);
  FfiNodeIdentityInfo? _identity;
  List<FfiTrustedPeer> _trustedPeers = const [];
  FfiTransferProgress? _activeTransfer;
  FfiTransferProgress? _lastCompletedTransfer;
  String? _lastSavedDisplayPath;
  int _completedTransferSeq = 0;
  FfiClipboardNotice? _lastClipboardNotice;
  int _clipboardNoticeSeq = 0;
  FfiStreamTelemetry? _telemetry;
  late final UpdateController updateController = UpdateController(
    onPersist: (_, __) => unawaited(_saveSettings()),
  );

  final List<StreamSubscription<dynamic>> _subs = [];

  MobileController({
    required this.backend,
    this.standbyGracePeriod = const Duration(seconds: 5),
  }) {
    _activeUri = StreamConfigHelpers.buildActiveUri(_config, _localIp);
  }

  bool get initialized => _initialized;
  bool get serverRunning => _serverRunning;
  bool get standbyWhenIdle => _standbyWhenIdle;
  bool get captureActive => _captureActive;
  bool get isInStandby => _serverRunning && !_captureActive;
  bool get oledCurtainActive => _oledCurtainActive;
  bool get confirmIncomingTransfers => _confirmIncomingTransfers;
  String get localIp => _localIp;
  String get activeUri => _activeUri;
  String get cipherSuite => _cipherSuite;
  int get connectedClients => _connectedClients;
  String? get lastError => _lastError;
  StreamPreset get activePreset => _activePreset;
  String? get activeCustomPresetId => _activeCustomPresetId;
  List<CustomStreamPreset> get customPresets =>
      List.unmodifiable(_customPresets);
  Set<FfiVideoCodec> get supportedVideoCodecs => _supportedVideoCodecs;
  CustomStreamPreset? get activeCustomPreset {
    final id = _activeCustomPresetId;
    if (id == null) return null;
    for (final p in _customPresets) {
      if (p.id == id) return p;
    }
    return null;
  }
  FfiStreamConfig get config => _config;
  FfiNodeIdentityInfo? get identity => _identity;
  List<FfiTrustedPeer> get trustedPeers => _trustedPeers;
  FfiTransferProgress? get activeTransfer => _activeTransfer;
  FfiTransferProgress? get lastCompletedTransfer => _lastCompletedTransfer;
  String? get lastSavedDisplayPath => _lastSavedDisplayPath;
  int get completedTransferSeq => _completedTransferSeq;
  FfiClipboardNotice? get lastClipboardNotice => _lastClipboardNotice;
  int get clipboardNoticeSeq => _clipboardNoticeSeq;
  FfiStreamTelemetry? get telemetry => _telemetry;
  bool get canShareFiles => _trustedPeers.isNotEmpty || _connectedClients > 0;
  String? get fileShareTargetLabel => _trustedPeers.isNotEmpty
      ? _trustedPeers.first.computerName
      : (_connectedClients > 0 ? 'PC' : null);

  Future<void> initialize() async {
    if (_initialized) return;
    try {
      if (!kIsWeb && Platform.isAndroid) {
        await AndroidAppPaths.resolveFilesDir();
      }
      await backend.initialize();
      await _loadSettings();
      final info = await backend.initNode(
        peerId: '',
        displayName: 'KoeStream Mobile',
      );
      _identity = info;
      if (info.localIps.isNotEmpty) {
        _localIp = info.localIps.first;
      }
      _trustedPeers = await backend.listTrustedPeers();
      _activeUri = await backend.computeActiveUri(
        config: _config,
        advertisedIp: _localIp,
      );

      _subs.add(backend.subscribeTelemetry().listen((t) {
        final clientJoined = t.activeClients > _lastActiveClients;
        final kfRequested = t.keyframeRequests > _lastKeyframeRequests;
        _lastActiveClients = t.activeClients;
        _lastKeyframeRequests = t.keyframeRequests;

        _telemetry = t;
        _connectedClients = t.activeClients;
        if (t.activeUri.isNotEmpty) _activeUri = t.activeUri;
        if (t.cipherSuite.isNotEmpty) _cipherSuite = t.cipherSuite;
        if (_serverRunning) {
          var wokeFromStandby = false;
          if (t.activeClients > 0) {
            _idleStandbyTimer?.cancel();
            _idleStandbyTimer = null;
            if (!_captureActive) {
              _startNativeCapture();
              wokeFromStandby = true;
            }
          } else if (_standbyWhenIdle && _captureActive && _idleStandbyTimer == null) {
            _idleStandbyTimer = Timer(standbyGracePeriod, () {
              _idleStandbyTimer = null;
              if (_serverRunning &&
                  _standbyWhenIdle &&
                  _connectedClients == 0 &&
                  _captureActive) {
                _stopNativeCapture();
                notifyListeners();
              }
            });
          }

          if (!_config.audioOnly &&
              (clientJoined || kfRequested || wokeFromStandby)) {
            _requestNativeKeyFrame();
            if (clientJoined || wokeFromStandby) {
              _keyframeRetryTimer?.cancel();
              _keyframeRetryTimer = Timer(const Duration(milliseconds: 400), () {
                if (_serverRunning && _captureActive && !_config.audioOnly) {
                  _requestNativeKeyFrame();
                }
              });
            }
          }

          final cap = backend.takeRemoteCaptureConfig();
          if (cap != null) {
            _config = StreamConfigHelpers.copyWith(
              _config,
              width: cap.width,
              height: cap.height,
              fps: cap.fps,
            );
            if (_captureActive || !_standbyWhenIdle || _connectedClients > 0) {
              _startNativeCapture();
            }
          }
        }
        notifyListeners();
      }));
      _subs.add(backend.subscribeTransferProgress().listen((p) async {
        if (p == null) {
          _activeTransfer = null;
          notifyListeners();
          return;
        }
        if (p.state == 'completed') {
          _activeTransfer = null;
          _lastCompletedTransfer = p;
          if (p.direction == 'receiving' &&
              p.savedFilePath != null &&
              p.savedFilePath!.isNotEmpty &&
              !kIsWeb &&
              Platform.isAndroid &&
              !Platform.environment.containsKey('FLUTTER_TEST')) {
            try {
              final saved = await _nativeChannel.invokeMethod<String>(
                'saveFileToDownloads',
                {
                  'path': p.savedFilePath,
                  'fileName': p.currentFileName,
                },
              );
              _lastSavedDisplayPath = saved ?? p.savedFilePath;
            } catch (_) {
              _lastSavedDisplayPath = p.savedFilePath;
            }
          } else {
            _lastSavedDisplayPath = p.savedFilePath;
          }
          _completedTransferSeq++;
          notifyListeners();
          return;
        }
        _activeTransfer = p;
        notifyListeners();
      }));
      await backend.setConfirmIncomingTransfers(
        enabled: _confirmIncomingTransfers,
      );
      _subs.add(backend.subscribeClipboardNotices().listen((notice) {
        _lastClipboardNotice = notice;
        _clipboardNoticeSeq++;
        Clipboard.setData(ClipboardData(text: notice.text)).catchError((_) {});
        notifyListeners();
      }));

      _initialized = true;
      await _loadCustomPresets();
      await _loadSupportedVideoCodecs();
      updateController.maybeAutoCheck();
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<void> applyPreset(StreamPreset preset) async {
    _activePreset = preset;
    _activeCustomPresetId = null;
    final next = StreamConfigHelpers.fromPreset(preset);
    await updateConfig(next);
  }

  Future<void> applyCustomPreset(CustomStreamPreset preset) async {
    _activeCustomPresetId = preset.id;
    await updateConfig(preset.config);
  }

  Future<void> saveCurrentAsCustomPreset(String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return;
    final preset = CustomStreamPreset(
      id: DateTime.now().microsecondsSinceEpoch.toString(),
      name: trimmed,
      config: _config,
    );
    _customPresets.add(preset);
    _activeCustomPresetId = preset.id;
    await _persistCustomPresets();
    notifyListeners();
  }

  Future<void> deleteCustomPreset(String id) async {
    _customPresets.removeWhere((p) => p.id == id);
    if (_activeCustomPresetId == id) {
      _activeCustomPresetId = null;
    }
    await _persistCustomPresets();
    notifyListeners();
  }

  Future<void> _loadSupportedVideoCodecs() async {
    if (kIsWeb ||
        !Platform.isAndroid ||
        Platform.environment.containsKey('FLUTTER_TEST')) {
      return;
    }
    try {
      final raw = await _nativeChannel
          .invokeMethod<List<dynamic>>('getSupportedVideoCodecs');
      if (raw == null) return;
      final parsed = <FfiVideoCodec>{FfiVideoCodec.h264};
      for (final item in raw) {
        switch (item?.toString().toLowerCase()) {
          case 'h265':
          case 'hevc':
            parsed.add(FfiVideoCodec.h265);
          case 'av1':
          case 'av01':
            parsed.add(FfiVideoCodec.av1);
        }
      }
      _supportedVideoCodecs = Set.unmodifiable(parsed);
      if (!_supportedVideoCodecs.contains(_config.videoCodec)) {
        _config = StreamConfigHelpers.copyWith(
          _config,
          videoCodec: FfiVideoCodec.h264,
        );
        unawaited(_saveSettings());
      }
    } catch (_) {}
  }

  File? _customPresetsFile() {
    if (kIsWeb || Platform.environment.containsKey('FLUTTER_TEST')) {
      return null;
    }
    if (Platform.isAndroid) {
      final base =
          AndroidAppPaths.cachedFilesDir ?? '/data/user/0/com.koestream/files';
      return File('$base/custom_presets.json');
    }
    final home = Platform.environment['APPDATA'] ?? Platform.environment['HOME'];
    if (home == null || home.isEmpty) return null;
    return File('$home${Platform.pathSeparator}.koestream${Platform.pathSeparator}custom_presets.json');
  }

  Future<void> _loadCustomPresets() async {
    try {
      final file = _customPresetsFile();
      if (file == null || !await file.exists()) return;
      final raw = json.decode(await file.readAsString());
      if (raw is List) {
        _customPresets.clear();
        for (final item in raw) {
          if (item is Map<String, dynamic>) {
            final parsed = CustomStreamPreset.fromJson(item);
            if (parsed != null) _customPresets.add(parsed);
          }
        }
      }
    } catch (_) {}
  }

  Future<void> _persistCustomPresets() async {
    try {
      final file = _customPresetsFile();
      if (file == null) return;
      await file.parent.create(recursive: true);
      final encoded =
          json.encode(_customPresets.map((p) => p.toJson()).toList());
      await file.writeAsString(encoded);
    } catch (_) {}
  }

  Future<void> updateConfig(FfiStreamConfig next) async {
    final prev = _config;
    final captureChanged = prev.audioOnly != next.audioOnly ||
        prev.micEnabled != next.micEnabled ||
        prev.noiseSuppression != next.noiseSuppression ||
        prev.videoCodec != next.videoCodec ||
        prev.width != next.width ||
        prev.height != next.height ||
        prev.fps != next.fps ||
        prev.videoBitrateBps != next.videoBitrateBps ||
        prev.cameraLens != next.cameraLens ||
        prev.torchEnabled != next.torchEnabled ||
        prev.gopSeconds != next.gopSeconds ||
        prev.audioFrameDuration != next.audioFrameDuration;

    _config = next;
    _activeUri = StreamConfigHelpers.buildActiveUri(next, _localIp);
    unawaited(_saveSettings());
    notifyListeners();
    try {
      if (_serverRunning) {
        _activeUri = await backend.updateServerConfig(config: next);
        if (captureChanged && (_captureActive || !_standbyWhenIdle)) {
          _startNativeCapture();
        }
      } else {
        _activeUri = await backend.computeActiveUri(
          config: next,
          advertisedIp: _localIp,
        );
      }
    } catch (_) {}
    notifyListeners();
  }

  Future<void> toggleServer() async {
    _lastError = null;
    if (_serverRunning) {
      await stopServer();
    } else {
      await startServer();
    }
  }

  Future<void> startServer() async {
    try {
      _idleStandbyTimer?.cancel();
      _idleStandbyTimer = null;
      _keyframeRetryTimer?.cancel();
      _keyframeRetryTimer = null;
      _lastActiveClients = 0;
      _lastKeyframeRequests = BigInt.zero;
      _captureActive = false;
      final uri = await backend.startMobileServer(config: _config);
      _activeUri = uri;
      _serverRunning = true;
      _nativeChannel
          .invokeMethod<void>('startForegroundStreamService')
          .catchError((_) {});
      if (!_standbyWhenIdle) {
        _startNativeCapture();
      }
    } catch (e) {
      _lastError = e.toString();
    }
    notifyListeners();
  }

  void setStandbyWhenIdle(bool enabled) {
    if (_standbyWhenIdle == enabled) return;
    _standbyWhenIdle = enabled;
    unawaited(_saveSettings());
    if (_serverRunning) {
      if (!enabled) {
        _idleStandbyTimer?.cancel();
        _idleStandbyTimer = null;
        if (!_captureActive) {
          _startNativeCapture();
        }
      } else if (_connectedClients == 0 && _captureActive) {
        _idleStandbyTimer?.cancel();
        _idleStandbyTimer = null;
        _stopNativeCapture();
      }
    }
    notifyListeners();
  }

  void _requestNativeKeyFrame() {
    _nativeChannel.invokeMethod<void>('requestKeyFrame').catchError((_) {});
  }

  void _startNativeCapture() {
    _captureActive = true;
    _nativeChannel.invokeMethod<void>('startNativeCapture', {
      'audioOnly': _config.audioOnly,
      'micEnabled': _config.micEnabled,
      'noiseSuppression': _config.noiseSuppression,
      'videoCodec': _config.videoCodec.name,
      'width': _config.width,
      'height': _config.height,
      'fps': _config.fps,
      'videoBitrateBps': _config.videoBitrateBps,
      'cameraLens': _config.cameraLens,
      'torchEnabled': _config.torchEnabled,
      'gopSeconds': _config.gopSeconds.round(),
      'audioFrameMs':
          _config.audioFrameDuration == FfiAudioFrameDuration.ms10 ? 10 : 20,
    }).catchError((_) {});
  }

  void _stopNativeCapture() {
    _captureActive = false;
    _nativeChannel.invokeMethod<void>('stopNativeCapture').catchError((_) {});
  }

  /// Restarts native Camera2/AudioRecord capture after leaving the QR scanner.
  void resumeNativeCaptureIfRunning() {
    if (_serverRunning && (_captureActive || !_standbyWhenIdle)) {
      _startNativeCapture();
    }
  }

  Future<void> stopServer() async {
    _idleStandbyTimer?.cancel();
    _idleStandbyTimer = null;
    _keyframeRetryTimer?.cancel();
    _keyframeRetryTimer = null;
    _lastActiveClients = 0;
    _lastKeyframeRequests = BigInt.zero;
    _captureActive = false;
    try {
      await backend.stopMobileServer();
      _nativeChannel.invokeMethod<void>('stopNativeCapture').catchError((_) {});
      _nativeChannel
          .invokeMethod<void>('stopForegroundStreamService')
          .catchError((_) {});
    } catch (e) {
      _lastError = e.toString();
    }
    _serverRunning = false;
    _connectedClients = 0;
    notifyListeners();
  }

  void setOledCurtain(bool active) {
    _oledCurtainActive = active;
    _nativeChannel
        .invokeMethod<void>('setOledDimmer', {'enabled': active})
        .catchError((_) {});
    notifyListeners();
  }

  Future<bool> pairWithQrUri(String rawUri) async {
    _lastError = null;
    try {
      await backend.pairWithRemotePc(qrUri: rawUri);
      _trustedPeers = await backend.listTrustedPeers();
      notifyListeners();
      return true;
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return false;
    }
  }

  Future<bool> authorizePin(String pin) async {
    _lastError = null;
    try {
      await backend.authorizePairingOtp(otp: pin);
      _trustedPeers = await backend.listTrustedPeers();
      notifyListeners();
      return true;
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return false;
    }
  }

  Future<void> revokePeer(String peerId) async {
    await backend.revokeTrustedPeer(peerId: peerId);
    _trustedPeers = await backend.listTrustedPeers();
    notifyListeners();
  }

  Future<String?> sendFiles(List<String> paths) async {
    if (paths.isEmpty) return '';
    _lastError = null;
    try {
      await backend.sendFilesToPeer(filePaths: paths);
      return null;
    } catch (e) {
      final msg = e.toString();
      _lastError = msg;
      notifyListeners();
      return msg;
    }
  }

  /// Launches Android's native multi-file document picker and sends selected files.
  Future<String?> pickAndSendFiles() async {
    if (kIsWeb || Platform.environment.containsKey('FLUTTER_TEST')) {
      return '';
    }
    try {
      final raw = await _nativeChannel.invokeMethod<List<dynamic>>('pickFiles');
      final paths = raw
              ?.map((e) => e?.toString().trim() ?? '')
              .where((s) => s.isNotEmpty)
              .toList() ??
          const [];
      if (paths.isEmpty) return '';
      return await sendFiles(paths);
    } catch (e) {
      return e.toString();
    }
  }

  /// Launches Android's native folder tree picker and sends the materialized folder.
  Future<String?> pickAndSendFolder() async {
    if (kIsWeb || Platform.environment.containsKey('FLUTTER_TEST')) {
      return '';
    }
    try {
      final dir = await _nativeChannel.invokeMethod<String>('pickDirectory');
      if (dir == null || dir.trim().isEmpty) return '';
      return await sendFiles([dir.trim()]);
    } catch (e) {
      return e.toString();
    }
  }

  Future<String?> sendClipboard(String text) async {
    _lastError = null;
    try {
      await backend.sendClipboardToPeer(text: text);
      return null;
    } catch (e) {
      final msg = e.toString();
      _lastError = msg;
      notifyListeners();
      return msg;
    }
  }

  void setConfirmIncomingTransfers(bool value) {
    _confirmIncomingTransfers = value;
    backend.setConfirmIncomingTransfers(enabled: value).catchError((_) {});
    unawaited(_saveSettings());
    notifyListeners();
  }

  /// Consumes any files or text shared to KoeStream via Android's Share Sheet.
  Future<String?> consumePendingPairUri() async {
    if (kIsWeb ||
        !Platform.isAndroid ||
        Platform.environment.containsKey('FLUTTER_TEST')) {
      return null;
    }
    try {
      final raw =
          await _nativeChannel.invokeMethod<String>('consumePendingPairUri');
      return (raw != null && raw.trim().isNotEmpty) ? raw.trim() : null;
    } catch (_) {
      return null;
    }
  }

  Future<({List<String> files, String text})> consumeSharedItems() async {
    if (kIsWeb ||
        !Platform.isAndroid ||
        Platform.environment.containsKey('FLUTTER_TEST')) {
      return (files: const <String>[], text: '');
    }
    try {
      final raw =
          await _nativeChannel.invokeMethod<Map<dynamic, dynamic>>('consumeSharedItems');
      if (raw == null) return (files: const <String>[], text: '');
      final rawFiles = raw['files'];
      final files = rawFiles is List
          ? rawFiles
              .map((e) => e?.toString().trim() ?? '')
              .where((s) => s.isNotEmpty)
              .toList()
          : const <String>[];
      final text = raw['text']?.toString() ?? '';
      return (files: files, text: text);
    } catch (_) {
      return (files: const <String>[], text: '');
    }
  }

  File? _settingsFile() {
    if (kIsWeb || Platform.environment.containsKey('FLUTTER_TEST')) {
      return null;
    }
    if (Platform.isAndroid) {
      final base =
          AndroidAppPaths.cachedFilesDir ?? '/data/user/0/com.koestream/files';
      return File('$base/mobile_settings.json');
    }
    final home = Platform.environment['APPDATA'] ?? Platform.environment['HOME'];
    if (home == null || home.isEmpty) return null;
    return File(
      '$home${Platform.pathSeparator}.koestream${Platform.pathSeparator}mobile_settings.json',
    );
  }

  Future<void> _loadSettings() async {
    try {
      final file = _settingsFile();
      if (file == null || !await file.exists()) return;
      final map = json.decode(await file.readAsString());
      if (map is! Map<String, dynamic>) return;
      _confirmIncomingTransfers =
          map['confirmIncomingTransfers'] as bool? ?? _confirmIncomingTransfers;
      _standbyWhenIdle = map['standbyWhenIdle'] as bool? ?? _standbyWhenIdle;
      updateController.hydratePreferences(
        autoCheckEnabled: map['autoCheckUpdates'] as bool?,
        lastCheckIso: map['lastUpdateCheckIso']?.toString(),
      );
      final presetIdx = (map['activePreset'] as num?)?.toInt();
      if (presetIdx != null &&
          presetIdx >= 0 &&
          presetIdx < StreamPreset.values.length) {
        _activePreset = StreamPreset.values[presetIdx];
      }
      _activeCustomPresetId = map['activeCustomPresetId']?.toString();
      final cfg = map['config'];
      if (cfg is Map<String, dynamic>) {
        T enumAt<T>(List<T> values, dynamic raw, T fallback) {
          if (raw is int && raw >= 0 && raw < values.length) return values[raw];
          return fallback;
        }

        _config = FfiStreamConfig(
          protocol: enumAt(
            FfiStreamingProtocol.values,
            cfg['protocol'],
            _config.protocol,
          ),
          securityMode: enumAt(
            FfiSecurityMode.values,
            cfg['securityMode'],
            _config.securityMode,
          ),
          controlPort: _config.controlPort,
          rtspPort: _config.rtspPort,
          srtPort: _config.srtPort,
          whepHttpPort: _config.whepHttpPort,
          videoCodec: enumAt(
            FfiVideoCodec.values,
            cfg['videoCodec'],
            _config.videoCodec,
          ),
          width: (cfg['width'] as num?)?.toInt() ?? _config.width,
          height: (cfg['height'] as num?)?.toInt() ?? _config.height,
          fps: (cfg['fps'] as num?)?.toInt() ?? _config.fps,
          videoBitrateBps: (cfg['videoBitrateBps'] as num?)?.toInt() ??
              _config.videoBitrateBps,
          gopSeconds:
              (cfg['gopSeconds'] as num?)?.toDouble() ?? _config.gopSeconds,
          cameraLens: cfg['cameraLens']?.toString() ?? _config.cameraLens,
          torchEnabled: cfg['torchEnabled'] as bool? ?? _config.torchEnabled,
          mirrorHorizontal:
              cfg['mirrorHorizontal'] as bool? ?? _config.mirrorHorizontal,
          audioOnly: cfg['audioOnly'] as bool? ?? _config.audioOnly,
          micEnabled: cfg['micEnabled'] as bool? ?? _config.micEnabled,
          noiseSuppression:
              cfg['noiseSuppression'] as bool? ?? _config.noiseSuppression,
          audioCodec: enumAt(
            FfiAudioCodec.values,
            cfg['audioCodec'],
            _config.audioCodec,
          ),
          audioFrameDuration: enumAt(
            FfiAudioFrameDuration.values,
            cfg['audioFrameDuration'],
            _config.audioFrameDuration,
          ),
          audioBitrateBps: (cfg['audioBitrateBps'] as num?)?.toInt() ??
              _config.audioBitrateBps,
          audioInbandFec:
              cfg['audioInbandFec'] as bool? ?? _config.audioInbandFec,
          isUsbSession: _config.isUsbSession,
          requirePqcOverUsb: _config.requirePqcOverUsb,
          webrtcCc: enumAt(
            FfiWebRtcCongestionControl.values,
            cfg['webrtcCc'],
            _config.webrtcCc,
          ),
          webrtcNackPli: cfg['webrtcNackPli'] as bool? ?? _config.webrtcNackPli,
          webrtcJitter: enumAt(
            FfiWebRtcJitterTarget.values,
            cfg['webrtcJitter'],
            _config.webrtcJitter,
          ),
          webrtcSframePqc:
              cfg['webrtcSframePqc'] as bool? ?? _config.webrtcSframePqc,
          webrtcHostOnlyIce: _config.webrtcHostOnlyIce,
          rtspTransport: enumAt(
            FfiRtspTransportMode.values,
            cfg['rtspTransport'],
            _config.rtspTransport,
          ),
          rtspVersionPolicy: enumAt(
            FfiRtspVersionPolicy.values,
            cfg['rtspVersionPolicy'],
            _config.rtspVersionPolicy,
          ),
          rtspStreamPath: _config.rtspStreamPath,
          rtspOpenAuthEnabled: cfg['rtspOpenAuthEnabled'] as bool? ??
              _config.rtspOpenAuthEnabled,
          rtspOpenAuthUser: _config.rtspOpenAuthUser,
          rtspOpenAuthPass: _config.rtspOpenAuthPass,
          srtLatencyMs:
              (cfg['srtLatencyMs'] as num?)?.toInt() ?? _config.srtLatencyMs,
          srtArqOverheadPct: (cfg['srtArqOverheadPct'] as num?)?.toInt() ??
              _config.srtArqOverheadPct,
          srtTlpktdrop: cfg['srtTlpktdrop'] as bool? ?? _config.srtTlpktdrop,
          srtOpenPassphrase:
              cfg['srtOpenPassphrase']?.toString() ?? _config.srtOpenPassphrase,
        );
      }
    } catch (_) {}
  }

  Future<void> _saveSettings() async {
    try {
      final file = _settingsFile();
      if (file == null) return;
      await file.parent.create(recursive: true);
      final encoded = json.encode({
        'confirmIncomingTransfers': _confirmIncomingTransfers,
        'standbyWhenIdle': _standbyWhenIdle,
        'autoCheckUpdates': updateController.autoCheckEnabled,
        'lastUpdateCheckIso': updateController.lastCheckAt?.toIso8601String(),
        'activePreset': _activePreset.index,
        'activeCustomPresetId': _activeCustomPresetId,
        'config': {
          'protocol': _config.protocol.index,
          'securityMode': _config.securityMode.index,
          'videoCodec': _config.videoCodec.index,
          'width': _config.width,
          'height': _config.height,
          'fps': _config.fps,
          'videoBitrateBps': _config.videoBitrateBps,
          'gopSeconds': _config.gopSeconds,
          'cameraLens': _config.cameraLens,
          'torchEnabled': _config.torchEnabled,
          'mirrorHorizontal': _config.mirrorHorizontal,
          'audioOnly': _config.audioOnly,
          'micEnabled': _config.micEnabled,
          'noiseSuppression': _config.noiseSuppression,
          'audioCodec': _config.audioCodec.index,
          'audioFrameDuration': _config.audioFrameDuration.index,
          'audioBitrateBps': _config.audioBitrateBps,
          'audioInbandFec': _config.audioInbandFec,
          'webrtcCc': _config.webrtcCc.index,
          'webrtcNackPli': _config.webrtcNackPli,
          'webrtcJitter': _config.webrtcJitter.index,
          'webrtcSframePqc': _config.webrtcSframePqc,
          'rtspTransport': _config.rtspTransport.index,
          'rtspVersionPolicy': _config.rtspVersionPolicy.index,
          'rtspOpenAuthEnabled': _config.rtspOpenAuthEnabled,
          'srtLatencyMs': _config.srtLatencyMs,
          'srtArqOverheadPct': _config.srtArqOverheadPct,
          'srtTlpktdrop': _config.srtTlpktdrop,
          'srtOpenPassphrase': _config.srtOpenPassphrase,
        },
      });
      await file.writeAsString(encoded);
    } catch (_) {}
  }

  Future<void> respondIncomingTransfer(String transferId, bool accept) async {
    try {
      await backend.respondIncomingTransfer(
        transferId: transferId,
        accept: accept,
      );
    } catch (_) {}
    if (!accept) {
      _activeTransfer = null;
      notifyListeners();
    }
  }

  void dismissLastCompletedTransfer() {
    _lastCompletedTransfer = null;
    _lastSavedDisplayPath = null;
    notifyListeners();
  }

  Future<void> openDownloadsFolder() async {
    if (kIsWeb || Platform.environment.containsKey('FLUTTER_TEST')) return;
    try {
      await _nativeChannel.invokeMethod<void>('openDownloadsFolder');
    } catch (_) {}
  }

  Future<void> cancelTransfer() async {
    try {
      await backend.cancelActiveTransfer();
    } catch (_) {}
  }

  @override
  void dispose() {
    _idleStandbyTimer?.cancel();
    _idleStandbyTimer = null;
    _keyframeRetryTimer?.cancel();
    _keyframeRetryTimer = null;
    updateController.dispose();
    for (final s in _subs) {
      s.cancel();
    }
    super.dispose();
  }
}

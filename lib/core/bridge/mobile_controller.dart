import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'koestream_client.dart';

/// ChangeNotifier controller backing the Android Mobile Server UI.
/// Uses `koestream-ffi` for networking/crypto/discovery/file-transfer and
/// `MethodChannel('com.koestream.server/native')` strictly for Android SDK hardware APIs.
class MobileController extends ChangeNotifier {
  static const MethodChannel _nativeChannel =
      MethodChannel('com.koestream.server/native');

  final KoeStreamBackend backend;

  bool _initialized = false;
  bool _serverRunning = false;
  bool _oledCurtainActive = false;
  String _localIp = '127.0.0.1';
  String _activeUri = '';
  String _cipherSuite = '';
  int _connectedClients = 0;
  String? _lastError;

  StreamPreset _activePreset = StreamPreset.videoCall;
  FfiStreamConfig _config = StreamConfigHelpers.fromPreset(StreamPreset.videoCall);
  FfiNodeIdentityInfo? _identity;
  List<FfiTrustedPeer> _trustedPeers = const [];
  FfiTransferProgress? _activeTransfer;
  FfiStreamTelemetry? _telemetry;

  final List<StreamSubscription<dynamic>> _subs = [];

  MobileController({required this.backend}) {
    _activeUri = StreamConfigHelpers.buildActiveUri(_config, _localIp);
  }

  bool get initialized => _initialized;
  bool get serverRunning => _serverRunning;
  bool get oledCurtainActive => _oledCurtainActive;
  String get localIp => _localIp;
  String get activeUri => _activeUri;
  String get cipherSuite => _cipherSuite;
  int get connectedClients => _connectedClients;
  String? get lastError => _lastError;
  StreamPreset get activePreset => _activePreset;
  FfiStreamConfig get config => _config;
  FfiNodeIdentityInfo? get identity => _identity;
  List<FfiTrustedPeer> get trustedPeers => _trustedPeers;
  FfiTransferProgress? get activeTransfer => _activeTransfer;
  FfiStreamTelemetry? get telemetry => _telemetry;

  Future<void> initialize() async {
    if (_initialized) return;
    try {
      await backend.initialize();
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
        _telemetry = t;
        _connectedClients = t.activeClients;
        if (t.activeUri.isNotEmpty) _activeUri = t.activeUri;
        if (t.cipherSuite.isNotEmpty) _cipherSuite = t.cipherSuite;
        notifyListeners();
      }));
      _subs.add(backend.subscribeTransferProgress().listen((p) {
        _activeTransfer = p;
        notifyListeners();
      }));

      _initialized = true;
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<void> applyPreset(StreamPreset preset) async {
    _activePreset = preset;
    final next = StreamConfigHelpers.fromPreset(preset);
    await updateConfig(StreamConfigHelpers.copyWith(
      next,
      securityMode: _config.securityMode,
    ));
  }

  Future<void> updateConfig(FfiStreamConfig next) async {
    _config = next;
    _activeUri = StreamConfigHelpers.buildActiveUri(next, _localIp);
    notifyListeners();
    try {
      if (_serverRunning) {
        _activeUri = await backend.updateServerConfig(config: next);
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
      final uri = await backend.startMobileServer(config: _config);
      _activeUri = uri;
      _serverRunning = true;
      _nativeChannel.invokeMethod<void>('startForegroundStreamService').catchError((_) {});
    } catch (e) {
      _lastError = e.toString();
    }
    notifyListeners();
  }

  Future<void> stopServer() async {
    try {
      await backend.stopMobileServer();
      _nativeChannel.invokeMethod<void>('stopForegroundStreamService').catchError((_) {});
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

  Future<void> sendFiles(List<String> paths) async {
    try {
      await backend.sendFilesToPeer(filePaths: paths);
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<void> sendClipboard(String text) async {
    try {
      await backend.sendClipboardToPeer(text: text);
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<void> cancelTransfer() async {
    try {
      await backend.cancelActiveTransfer();
    } catch (_) {}
  }

  @override
  void dispose() {
    for (final s in _subs) {
      s.cancel();
    }
    super.dispose();
  }
}

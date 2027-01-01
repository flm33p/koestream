import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import '../version/app_version.dart';
import 'update_service.dart';

enum UpdateCheckState {
  idle,
  checking,
  available,
  upToDate,
  downloading,
  verifying,
  readyToInstall,
  permissionRequired,
  error,
}

/// Manages daily non-blocking update checks, SHA-256 verified downloads, and install launches.
class UpdateController extends ChangeNotifier {
  static const Duration checkInterval = Duration(hours: 24);
  static const MethodChannel _androidChannel =
      MethodChannel('com.koestream.server/native');

  final UpdateService service;
  final String currentVersion;
  final void Function(bool autoCheck, DateTime? lastCheck)? onPersist;

  UpdateCheckState _state = UpdateCheckState.idle;
  UpdateReleaseInfo? _availableRelease;
  UpdateDownloadProgress? _progress;
  String? _errorCode;
  String? _verifiedFilePath;
  bool _autoCheckEnabled = true;
  bool _bannerDismissed = false;
  DateTime? _lastCheckAt;

  UpdateController({
    this.service = const UpdateService(),
    this.currentVersion = kKoeStreamAppVersion,
    this.onPersist,
  });

  UpdateCheckState get state => _state;
  UpdateReleaseInfo? get availableRelease => _availableRelease;
  UpdateDownloadProgress? get progress => _progress;
  String? get errorCode => _errorCode;
  String? get verifiedFilePath => _verifiedFilePath;
  bool get autoCheckEnabled => _autoCheckEnabled;
  bool get bannerDismissed => _bannerDismissed;
  DateTime? get lastCheckAt => _lastCheckAt;

  bool get shouldShowBanner =>
      !_bannerDismissed &&
      (_state == UpdateCheckState.available ||
          _state == UpdateCheckState.downloading ||
          _state == UpdateCheckState.verifying ||
          _state == UpdateCheckState.readyToInstall ||
          _state == UpdateCheckState.permissionRequired);

  void hydratePreferences({
    bool? autoCheckEnabled,
    String? lastCheckIso,
  }) {
    if (autoCheckEnabled != null) {
      _autoCheckEnabled = autoCheckEnabled;
    }
    if (lastCheckIso != null && lastCheckIso.isNotEmpty) {
      _lastCheckAt = DateTime.tryParse(lastCheckIso);
    }
  }

  void setAutoCheckEnabled(bool value) {
    _autoCheckEnabled = value;
    onPersist?.call(_autoCheckEnabled, _lastCheckAt);
    notifyListeners();
  }

  void dismissBanner() {
    _bannerDismissed = true;
    notifyListeners();
  }

  /// Checks once every 24 hours in the background when enabled (no-op in tests).
  void maybeAutoCheck() {
    if (!_autoCheckEnabled ||
        kIsWeb ||
        Platform.environment.containsKey('FLUTTER_TEST')) {
      return;
    }
    if (!shouldPerformAutoCheck(
      enabled: _autoCheckEnabled,
      lastCheckAt: _lastCheckAt,
      now: DateTime.now(),
    )) {
      return;
    }
    unawaited(checkNow(silent: true));
  }

  /// Pure throttle helper tested directly in unit tests.
  static bool shouldPerformAutoCheck({
    required bool enabled,
    required DateTime? lastCheckAt,
    required DateTime now,
  }) {
    if (!enabled) return false;
    if (lastCheckAt == null) return true;
    return now.difference(lastCheckAt) >= checkInterval;
  }

  String _platformName() {
    if (Platform.isWindows) return 'windows';
    if (Platform.isAndroid) return 'android';
    return 'linux';
  }

  Future<Directory> _resolveCacheDir() async {
    if (!kIsWeb && Platform.isAndroid) {
      try {
        final cache = await _androidChannel.invokeMethod<String>('getAppCacheDir');
        if (cache != null && cache.isNotEmpty) {
          return Directory('$cache/updates');
        }
      } catch (_) {}
    }
    return Directory('${Directory.systemTemp.path}${Platform.pathSeparator}koestream_updates');
  }

  Future<void> checkNow({bool silent = false}) async {
    if (_state == UpdateCheckState.checking ||
        _state == UpdateCheckState.downloading ||
        _state == UpdateCheckState.verifying) {
      return;
    }
    _errorCode = null;
    if (!silent) {
      _state = UpdateCheckState.checking;
      notifyListeners();
    }
    try {
      final isPortable = !kIsWeb &&
          Platform.isWindows &&
          detectWindowsPortableInstall(Platform.resolvedExecutable);
      final release = await service.checkForUpdate(
        currentVersion: currentVersion,
        targetPlatform: _platformName(),
        isPortableWindows: isPortable,
      );
      _lastCheckAt = DateTime.now().toUtc();
      onPersist?.call(_autoCheckEnabled, _lastCheckAt);
      if (release != null) {
        _availableRelease = release;
        _bannerDismissed = false;
        _state = UpdateCheckState.available;
      } else {
        _availableRelease = null;
        if (!silent) {
          _state = UpdateCheckState.upToDate;
        }
      }
    } on UpdateException catch (e) {
      _errorCode = e.code;
      if (!silent) {
        _state = UpdateCheckState.error;
      }
    } catch (_) {
      _errorCode = 'network_error';
      if (!silent) {
        _state = UpdateCheckState.error;
      }
    }
    notifyListeners();
  }

  Future<void> downloadAndInstall() async {
    final release = _availableRelease;
    if (release == null) return;
    if (_state == UpdateCheckState.downloading ||
        _state == UpdateCheckState.verifying) {
      return;
    }
    _errorCode = null;
    _progress = const UpdateDownloadProgress(
      receivedBytes: 0,
      totalBytes: 0,
      phase: 'downloading',
    );
    _state = UpdateCheckState.downloading;
    notifyListeners();

    try {
      final dir = await _resolveCacheDir();
      final verified = await service.downloadAndVerifyUpdate(
        release,
        destinationDir: dir,
        onProgress: (p) {
          _progress = p;
          _state = p.phase == 'verifying'
              ? UpdateCheckState.verifying
              : UpdateCheckState.downloading;
          notifyListeners();
        },
      );
      _verifiedFilePath = verified.path;
      final apply = await service.applyVerifiedUpdate(
        release,
        verified,
        androidChannel: _androidChannel,
      );
      switch (apply) {
        case UpdateApplyResult.restarting:
          _state = UpdateCheckState.readyToInstall;
          notifyListeners();
          await Future<void>.delayed(const Duration(milliseconds: 300));
          exit(0);
        case UpdateApplyResult.androidPermissionRequired:
          _state = UpdateCheckState.permissionRequired;
          notifyListeners();
        case UpdateApplyResult.launchedAndroidInstaller:
        case UpdateApplyResult.downloadedPortable:
        case UpdateApplyResult.downloadedManual:
          _state = UpdateCheckState.readyToInstall;
          notifyListeners();
      }
    } on UpdateException catch (e) {
      _errorCode = e.code;
      _state = UpdateCheckState.error;
      notifyListeners();
    } catch (_) {
      _errorCode = 'download_failed';
      _state = UpdateCheckState.error;
      notifyListeners();
    }
  }
}

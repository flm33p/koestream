import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import '../bridge/koestream_client.dart';
import 'desktop_text_injector.dart';
import 'stt_catalog.dart';
import 'stt_downloader.dart';

/// Live state of the optional offline dictation engine.
enum DictationState {
  idle,
  downloading,
  loading,
  ready,
  listening,
  error,
}

/// Single dictated utterance stored in the in-app transcript panel.
class DictationEntry {
  final String text;
  final DateTime timestamp;

  const DictationEntry({required this.text, required this.timestamp});
}

/// Manages optional offline speech-to-text packs, live audio tapping, and cursor typing.
class DictationController extends ChangeNotifier {
  final KoeStreamBackend backend;
  final SttDownloader downloader;
  final DesktopTextInjector injector;
  final Directory? storageRootOverride;
  final void Function()? onPersist;

  String _selectedModelId = kSttModelCatalog.first.id;
  bool _typeIntoActiveWindow = true;
  bool _globalHotkeyEnabled = true;
  bool _hotkeyRegistered = false;
  int _hotkeyModifiers = 0x0003; // Ctrl + Alt
  int _hotkeyVk = 0x44; // VK_D
  bool _runtimeInstalled = false;
  final Set<String> _installedModelIds = {};
  DictationState _state = DictationState.idle;
  bool _busyTranscribing = false;
  SttDownloadProgress? _downloadProgress;
  bool _cancelRequested = false;
  String? _loadedModelId;
  String? _errorCode;
  String? _errorDetail;
  bool _copiedFallbackNotice = false;
  final List<DictationEntry> _entries = [];
  Timer? _pollTimer;

  DictationController({
    required this.backend,
    SttDownloader? downloader,
    DesktopTextInjector? injector,
    this.storageRootOverride,
    this.onPersist,
  })  : downloader = downloader ?? const SttDownloader(),
        injector = injector ?? NativeDesktopTextInjector();

  Directory get _rootDir => storageRootOverride ?? sttStorageRootDir();

  String get selectedModelId => _selectedModelId;
  SttModelDescriptor get selectedModel => findSttModel(_selectedModelId);
  bool get typeIntoActiveWindow => _typeIntoActiveWindow;
  bool get globalHotkeyEnabled => _globalHotkeyEnabled;
  bool get hotkeyRegistered => _hotkeyRegistered;
  bool get runtimeInstalled => _runtimeInstalled;
  Set<String> get installedModelIds => Set.unmodifiable(_installedModelIds);
  bool get isSelectedModelInstalled =>
      _installedModelIds.contains(_selectedModelId) && _runtimeInstalled;
  DictationState get state => _state;
  bool get isListening => _state == DictationState.listening;
  bool get busyTranscribing => _busyTranscribing;
  SttDownloadProgress? get downloadProgress => _downloadProgress;
  String? get errorCode => _errorCode;
  String? get errorDetail => _errorDetail;
  bool get copiedFallbackNotice => _copiedFallbackNotice;
  List<DictationEntry> get entries => List.unmodifiable(_entries);
  String get fullTranscript => _entries.map((e) => e.text).join(' ');

  void hydratePreferences({
    String? modelId,
    bool? typeIntoActiveWindow,
    bool? globalHotkeyEnabled,
  }) {
    if (modelId != null && modelId.isNotEmpty) {
      _selectedModelId = findSttModel(modelId).id;
    }
    if (typeIntoActiveWindow != null) {
      _typeIntoActiveWindow = typeIntoActiveWindow;
    }
    if (globalHotkeyEnabled != null) {
      _globalHotkeyEnabled = globalHotkeyEnabled;
    }
  }

  Future<void> initialize() async {
    if (storageRootOverride == null &&
        (kIsWeb || Platform.environment.containsKey('FLUTTER_TEST'))) {
      return;
    }
    _scanInstalledPacks();
    if (_globalHotkeyEnabled && isSelectedModelInstalled) {
      _hotkeyRegistered = injector.registerGlobalHotkey(
        modifiers: _hotkeyModifiers,
        vk: _hotkeyVk,
      );
    }
    notifyListeners();
  }

  void _scanInstalledPacks() {
    _installedModelIds.clear();
    _runtimeInstalled = downloader.isRuntimeInstalled(_rootDir);
    for (final m in kSttModelCatalog) {
      if (downloader.isModelInstalled(_rootDir, m)) {
        _installedModelIds.add(m.id);
      }
    }
    if (isSelectedModelInstalled && _state == DictationState.idle) {
      _state = DictationState.ready;
    }
  }

  Future<void> selectModel(String modelId) async {
    final target = findSttModel(modelId);
    if (_selectedModelId == target.id) return;
    if (_state == DictationState.listening) {
      await stopListening();
    }
    _selectedModelId = target.id;
    _errorCode = null;
    _errorDetail = null;
    if (_loadedModelId != null && _loadedModelId != target.id) {
      await backend.unloadSttModel();
      _loadedModelId = null;
    }
    if (isSelectedModelInstalled) {
      _state = DictationState.ready;
    } else if (_state != DictationState.downloading) {
      _state = DictationState.idle;
    }
    onPersist?.call();
    notifyListeners();
  }

  void setTypeIntoActiveWindow(bool enabled) {
    _typeIntoActiveWindow = enabled;
    onPersist?.call();
    notifyListeners();
  }

  void setGlobalHotkeyEnabled(bool enabled) {
    _globalHotkeyEnabled = enabled;
    if (enabled && isSelectedModelInstalled) {
      _hotkeyRegistered = injector.registerGlobalHotkey(
        modifiers: _hotkeyModifiers,
        vk: _hotkeyVk,
      );
    } else if (!enabled && _hotkeyRegistered) {
      injector.unregisterGlobalHotkey();
      _hotkeyRegistered = false;
    }
    onPersist?.call();
    notifyListeners();
  }

  /// Updates the Win32 global dictation hotkey binding and re-registers immediately when active.
  void updateHotkeyBinding({required int modifiers, required int vk}) {
    _hotkeyModifiers = modifiers;
    _hotkeyVk = vk;
    if (_globalHotkeyEnabled && isSelectedModelInstalled) {
      _hotkeyRegistered = injector.registerGlobalHotkey(
        modifiers: _hotkeyModifiers,
        vk: _hotkeyVk,
      );
    }
    notifyListeners();
  }

  void cancelDownload() {
    _cancelRequested = true;
  }

  void clearTranscript() {
    _entries.clear();
    _copiedFallbackNotice = false;
    notifyListeners();
  }

  /// Downloads ONNX Runtime (if needed) + selected model pack, verifies SHA-256,
  /// and loads the model into the Rust STT worker thread.
  Future<void> downloadAndActivate([String? modelId]) async {
    if (_state == DictationState.downloading || _state == DictationState.loading) {
      return;
    }
    if (modelId != null) {
      _selectedModelId = findSttModel(modelId).id;
      onPersist?.call();
    }
    final model = selectedModel;
    _cancelRequested = false;
    _errorCode = null;
    _errorDetail = null;
    _state = DictationState.downloading;
    _downloadProgress = null;
    notifyListeners();

    try {
      await downloader.ensureRuntimeInstalled(
        _rootDir,
        onProgress: (p) {
          _downloadProgress = p;
          notifyListeners();
        },
        isCancelled: () => _cancelRequested,
      );
      _runtimeInstalled = true;

      await downloader.downloadModel(
        _rootDir,
        model,
        onProgress: (p) {
          _downloadProgress = p;
          notifyListeners();
        },
        isCancelled: () => _cancelRequested,
      );
      _installedModelIds.add(model.id);
      _downloadProgress = null;

      await _ensureModelLoaded(model);
      if (_globalHotkeyEnabled && !_hotkeyRegistered) {
        _hotkeyRegistered = injector.registerGlobalHotkey(
          modifiers: _hotkeyModifiers,
          vk: _hotkeyVk,
        );
      }
      _state = DictationState.ready;
    } on SttDownloadException catch (e) {
      _downloadProgress = null;
      if (e.code == 'cancelled') {
        _state = isSelectedModelInstalled
            ? DictationState.ready
            : DictationState.idle;
      } else {
        _state = DictationState.error;
        _errorCode = e.code;
        _errorDetail = e.message;
      }
    } catch (e) {
      _downloadProgress = null;
      _state = DictationState.error;
      _errorCode = 'load_failed';
      _errorDetail = e.toString();
    }
    notifyListeners();
  }

  Future<bool> _ensureModelLoaded(SttModelDescriptor model) async {
    if (_loadedModelId == model.id) return true;
    _state = DictationState.loading;
    notifyListeners();
    final err = await backend.loadSttModel(
      engineKind: model.engineKind,
      ortLibraryPath: downloader.runtimeLibraryPath(_rootDir),
      modelDir: downloader.modelDir(_rootDir, model).path,
    );
    if (err != null) {
      _state = DictationState.error;
      _errorCode = 'load_failed';
      _errorDetail = err;
      notifyListeners();
      return false;
    }
    _loadedModelId = model.id;
    _state = DictationState.ready;
    return true;
  }

  Future<void> toggleListening() async {
    if (_state == DictationState.listening) {
      await stopListening();
    } else {
      await startListening();
    }
  }

  Future<void> startListening() async {
    if (!isSelectedModelInstalled) {
      return;
    }
    _errorCode = null;
    _errorDetail = null;
    _copiedFallbackNotice = false;
    final loaded = await _ensureModelLoaded(selectedModel);
    if (!loaded) return;
    final ok = await backend.setSttListening(enabled: true);
    if (!ok) {
      _state = DictationState.error;
      _errorCode = 'load_failed';
      _errorDetail = backend.getSttLastError() ?? 'Failed to start listening';
      notifyListeners();
      return;
    }
    _state = DictationState.listening;
    _startPolling();
    notifyListeners();
  }

  Future<void> stopListening() async {
    if (_state != DictationState.listening) return;
    await backend.setSttListening(enabled: false);
    _state = DictationState.ready;
    // Keep polling briefly to drain the flushed utterance.
    unawaited(pollTranscripts());
    notifyListeners();
  }

  Future<void> removeSelectedModel() async {
    final model = selectedModel;
    if (_state == DictationState.listening) {
      await stopListening();
    }
    if (_loadedModelId == model.id) {
      await backend.unloadSttModel();
      _loadedModelId = null;
    }
    await downloader.deleteModel(_rootDir, model);
    _installedModelIds.remove(model.id);
    if (_installedModelIds.isEmpty && _hotkeyRegistered) {
      injector.unregisterGlobalHotkey();
      _hotkeyRegistered = false;
    }
    _state = DictationState.idle;
    _errorCode = null;
    _errorDetail = null;
    notifyListeners();
  }

  void _startPolling() {
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(
      const Duration(milliseconds: 120),
      (_) => unawaited(pollTranscripts()),
    );
  }

  /// Drains completed transcripts and status bits from the Rust STT worker.
  Future<void> pollTranscripts() async {
    final bits = backend.getSttStateBits();
    final busy = (bits & (1 << 2)) != 0;
    final hasTranscript = (bits & (1 << 3)) != 0;
    final hasError = (bits & (1 << 4)) != 0;

    var changed = false;
    if (busy != _busyTranscribing) {
      _busyTranscribing = busy;
      changed = true;
    }

    if (hasTranscript) {
      while (true) {
        final raw = backend.takeSttTranscript();
        if (raw == null || raw.trim().isEmpty) break;
        final text = raw.trim();
        _entries.add(DictationEntry(text: text, timestamp: DateTime.now()));
        changed = true;
        if (_typeIntoActiveWindow && !injector.isAppForeground()) {
          final injected = await injector.injectText('$text ');
          if (!injected && Platform.isLinux) {
            _copiedFallbackNotice = true;
          }
        }
      }
    }

    if (hasError) {
      final err = backend.getSttLastError();
      if (err != null && err.isNotEmpty) {
        _errorCode = 'inference_failed';
        _errorDetail = err;
        changed = true;
      }
    }

    if (_state != DictationState.listening && !busy && !hasTranscript) {
      _pollTimer?.cancel();
      _pollTimer = null;
    }

    if (changed) {
      notifyListeners();
    }
  }

  /// Checks whether the OS global hotkey was pressed and toggles dictation.
  Future<void> pollGlobalHotkey() async {
    if (!_globalHotkeyEnabled || !_hotkeyRegistered) return;
    final presses = injector.takeHotkeyPresses();
    if (presses > 0) {
      await toggleListening();
    }
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    if (_hotkeyRegistered) {
      injector.unregisterGlobalHotkey();
      _hotkeyRegistered = false;
    }
    super.dispose();
  }
}

import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Abstraction for OS global hotkey registration and Unicode text typing into the active app.
abstract class DesktopTextInjector {
  bool get supportsGlobalHotkey;
  bool registerGlobalHotkey();
  void unregisterGlobalHotkey();
  int takeHotkeyPresses();
  bool isAppForeground();

  /// Types [text] at the current cursor position.
  /// Returns `true` if injected into another app, `false` if clipboard fallback was used.
  Future<bool> injectText(String text);
}

/// Win32 (`RegisterHotKey` + `SendInput`) / Linux (`wtype`/`xdotool`) text injector.
class NativeDesktopTextInjector implements DesktopTextInjector {
  // Ctrl (0x0002) | Alt (0x0001) + VK_D (0x44)
  static const int _modAltCtrl = 0x0001 | 0x0002;
  static const int _vkD = 0x44;

  int Function(int, int)? _regHotkey;
  void Function()? _unregHotkey;
  int Function()? _takePresses;
  int Function()? _isForeground;
  int Function(ffi.Pointer<ffi.Uint8>, int)? _injectUtf8;
  bool _bound = false;

  bool get _isRealWindows =>
      !kIsWeb &&
      Platform.isWindows &&
      !Platform.environment.containsKey('FLUTTER_TEST');

  void _ensureBound() {
    if (_bound || !_isRealWindows) return;
    _bound = true;
    try {
      final exe = ffi.DynamicLibrary.executable();
      _regHotkey = exe.lookupFunction<
          ffi.Int32 Function(ffi.Uint32, ffi.Uint32),
          int Function(int, int)>('koestream_register_dictation_hotkey');
      _unregHotkey = exe.lookupFunction<ffi.Void Function(), void Function()>(
        'koestream_unregister_dictation_hotkey',
      );
      _takePresses = exe.lookupFunction<ffi.Int32 Function(), int Function()>(
        'koestream_take_dictation_hotkey_presses',
      );
      _isForeground = exe.lookupFunction<ffi.Int32 Function(), int Function()>(
        'koestream_is_foreground_window',
      );
      _injectUtf8 = exe.lookupFunction<
          ffi.Int32 Function(ffi.Pointer<ffi.Uint8>, ffi.Int32),
          int Function(ffi.Pointer<ffi.Uint8>, int)>('koestream_inject_unicode_text');
    } catch (_) {}
  }

  @override
  bool get supportsGlobalHotkey => _isRealWindows;

  @override
  bool registerGlobalHotkey() {
    _ensureBound();
    final fn = _regHotkey;
    if (fn == null) return false;
    return fn(_modAltCtrl, _vkD) != 0;
  }

  @override
  void unregisterGlobalHotkey() {
    _ensureBound();
    _unregHotkey?.call();
  }

  @override
  int takeHotkeyPresses() {
    _ensureBound();
    return _takePresses?.call() ?? 0;
  }

  @override
  bool isAppForeground() {
    _ensureBound();
    final fn = _isForeground;
    if (fn == null) return false;
    return fn() != 0;
  }

  @override
  Future<bool> injectText(String text) async {
    if (text.isEmpty ||
        kIsWeb ||
        Platform.environment.containsKey('FLUTTER_TEST')) {
      return false;
    }

    if (Platform.isWindows) {
      _ensureBound();
      final fn = _injectUtf8;
      if (fn == null) return false;
      final bytes = utf8.encode(text);
      final ptr = _allocBytes(bytes);
      if (ptr == null) return false;
      try {
        final sent = fn(ptr, bytes.length);
        return sent > 0;
      } finally {
        _freeBytes(ptr);
      }
    }

    if (Platform.isLinux) {
      try {
        final res = await Process.run('wtype', ['--', text]);
        if (res.exitCode == 0) return true;
      } catch (_) {}
      try {
        final res = await Process.run(
          'xdotool',
          ['type', '--clearmodifiers', '--', text],
        );
        if (res.exitCode == 0) return true;
      } catch (_) {}
      await Clipboard.setData(ClipboardData(text: text));
      return false;
    }

    return false;
  }

  ffi.Pointer<ffi.Uint8>? _allocBytes(List<int> bytes) {
    try {
      final kernel = ffi.DynamicLibrary.open('kernel32.dll');
      final heap = kernel
          .lookupFunction<ffi.Pointer<ffi.Void> Function(),
              ffi.Pointer<ffi.Void> Function()>('GetProcessHeap')();
      final alloc = kernel.lookupFunction<
          ffi.Pointer<ffi.Uint8> Function(
            ffi.Pointer<ffi.Void>,
            ffi.Uint32,
            ffi.IntPtr,
          ),
          ffi.Pointer<ffi.Uint8> Function(
            ffi.Pointer<ffi.Void>,
            int,
            int,
          )>('HeapAlloc');
      final ptr = alloc(heap, 0, bytes.length);
      if (ptr == ffi.nullptr) return null;
      ptr.asTypedList(bytes.length).setAll(0, bytes);
      return ptr;
    } catch (_) {
      return null;
    }
  }

  void _freeBytes(ffi.Pointer<ffi.Uint8> ptr) {
    try {
      final kernel = ffi.DynamicLibrary.open('kernel32.dll');
      final heap = kernel
          .lookupFunction<ffi.Pointer<ffi.Void> Function(),
              ffi.Pointer<ffi.Void> Function()>('GetProcessHeap')();
      final free = kernel.lookupFunction<
          ffi.Int32 Function(
            ffi.Pointer<ffi.Void>,
            ffi.Uint32,
            ffi.Pointer<ffi.Uint8>,
          ),
          int Function(
            ffi.Pointer<ffi.Void>,
            int,
            ffi.Pointer<ffi.Uint8>,
          )>('HeapFree');
      free(heap, 0, ptr);
    } catch (_) {}
  }
}

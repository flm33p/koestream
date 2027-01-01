import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:ui';
import 'package:flutter/foundation.dart';

/// Computed safe desktop window geometry constrained to the active display work area.
class WindowBoundsPlan {
  final Size size;
  final Size minimumSize;
  final bool maximize;

  const WindowBoundsPlan({
    required this.size,
    required this.minimumSize,
    this.maximize = false,
  });
}

/// Optional persisted window geometry read before creating/showing the window.
class SavedWindowBounds {
  final Size? size;
  final bool maximized;

  const SavedWindowBounds({
    this.size,
    this.maximized = false,
  });
}

/// Pure function computing safe window dimensions fitted to [workArea].
WindowBoundsPlan computeSafeWindowBounds({
  required Size workArea,
  Size? savedSize,
  bool savedMaximized = false,
}) {
  final effectiveWork =
      (workArea.width <= 0 || workArea.height <= 0 || !workArea.width.isFinite || !workArea.height.isFinite)
          ? const Size(1280, 720)
          : workArea;

  final maxW = (effectiveWork.width * 0.96).clamp(
    effectiveWork.width < 640.0 ? effectiveWork.width : 640.0,
    effectiveWork.width,
  );
  final maxH = (effectiveWork.height * 0.96).clamp(
    effectiveWork.height < 480.0 ? effectiveWork.height : 480.0,
    effectiveWork.height,
  );

  final defaultW = (effectiveWork.width * 0.88)
      .clamp(640.0 < maxW ? 640.0 : maxW, 1280.0 < maxW ? 1280.0 : maxW);
  final defaultH = (effectiveWork.height * 0.88)
      .clamp(480.0 < maxH ? 480.0 : maxH, 800.0 < maxH ? 800.0 : maxH);

  final minW = 800.0 <= maxW
      ? 800.0
      : (effectiveWork.width * 0.75).clamp(
          480.0 < maxW ? 480.0 : maxW,
          maxW,
        );
  final minH = 560.0 <= maxH
      ? 560.0
      : (effectiveWork.height * 0.75).clamp(
          400.0 < maxH ? 400.0 : maxH,
          maxH,
        );

  Size finalSize;
  if (savedSize != null &&
      savedSize.width.isFinite &&
      savedSize.height.isFinite &&
      savedSize.width >= minW &&
      savedSize.height >= minH) {
    finalSize = Size(
      savedSize.width.clamp(minW, maxW),
      savedSize.height.clamp(minH, maxH),
    );
  } else {
    finalSize = Size(defaultW, defaultH);
  }

  return WindowBoundsPlan(
    size: finalSize,
    minimumSize: Size(minW, minH),
    maximize: savedMaximized,
  );
}

/// Queries the primary desktop monitor work area in logical pixels.
Size queryDesktopWorkArea() {
  if (!kIsWeb && Platform.isWindows) {
    try {
      final exe = ffi.DynamicLibrary.executable();
      final getW = exe.lookupFunction<ffi.Int32 Function(), int Function()>(
        'koestream_get_work_area_width',
      );
      final getH = exe.lookupFunction<ffi.Int32 Function(), int Function()>(
        'koestream_get_work_area_height',
      );
      final w = getW();
      final h = getH();
      if (w > 0 && h > 0) {
        return Size(w.toDouble(), h.toDouble());
      }
    } catch (_) {}
  }

  try {
    final displays = PlatformDispatcher.instance.displays;
    if (displays.isNotEmpty) {
      final d = displays.first;
      final dpr = d.devicePixelRatio > 0 ? d.devicePixelRatio : 1.0;
      final w = d.size.width / dpr;
      final h = (d.size.height / dpr) - 48.0;
      if (w > 0 && h > 0) {
        return Size(w, h);
      }
    }
  } catch (_) {}

  return const Size(1280, 720);
}

/// Synchronously reads saved desktop window bounds from `desktop_settings.json`.
SavedWindowBounds readSavedWindowBounds() {
  if (kIsWeb || Platform.environment.containsKey('FLUTTER_TEST')) {
    return const SavedWindowBounds();
  }
  try {
    File? file;
    if (Platform.isWindows) {
      final appData = Platform.environment['APPDATA'];
      if (appData != null && appData.isNotEmpty) {
        file = File('$appData\\KoeStream\\desktop_settings.json');
      }
    } else {
      final home = Platform.environment['HOME'];
      if (home != null && home.isNotEmpty) {
        file = File('$home/.config/koestream/desktop_settings.json');
      }
    }
    if (file == null || !file.existsSync()) {
      return const SavedWindowBounds();
    }
    final raw = json.decode(file.readAsStringSync());
    if (raw is! Map<String, dynamic>) {
      return const SavedWindowBounds();
    }
    final w = (raw['windowWidth'] as num?)?.toDouble();
    final h = (raw['windowHeight'] as num?)?.toDouble();
    final maximized = raw['windowMaximized'] as bool? ?? false;
    final size = (w != null && h != null && w > 0 && h > 0) ? Size(w, h) : null;
    return SavedWindowBounds(size: size, maximized: maximized);
  } catch (_) {
    return const SavedWindowBounds();
  }
}

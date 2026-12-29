import 'dart:io';

/// Information about an Android device connected via physical USB cable.
class AdbDeviceInfo {
  final String serial;
  final String model;
  final String product;
  final bool isAuthorized;

  const AdbDeviceInfo({
    required this.serial,
    this.model = 'Dispositivo Android',
    this.product = '',
    this.isAuthorized = true,
  });

  String get friendlyName {
    final clean = model.replaceAll('_', ' ').trim();
    return clean.isNotEmpty ? clean : 'Android USB ($serial)';
  }
}

/// USB Cable Tunnel Manager for KoeStream Desktop (Windows & Linux).
///
/// Routes the KoeStream Android App server over a zero-latency USB TCP tunnel
/// (`adb forward tcp:8765 tcp:8765`) with 0ms WiFi jitter.
class UsbTunnelService {
  final String workspaceRoot;

  UsbTunnelService({String? workspaceRoot})
      : workspaceRoot = workspaceRoot ?? Directory.current.path;

  String get _adbExecutable {
    if (Platform.isWindows) {
      final sep = Platform.pathSeparator;
      final candidates = [
        '$workspaceRoot${sep}tools${sep}adb${sep}adb.exe',
        'tools${sep}adb${sep}adb.exe',
        'adb.exe',
      ];
      for (final c in candidates) {
        if (File(c).existsSync()) return c;
      }
    }
    return 'adb';
  }

  /// Lists connected USB Android serials via `adb devices`.
  Future<List<String>> listUsbDevices() async {
    final list = await getConnectedUsbDevices();
    return list.map((d) => d.serial).toList();
  }

  /// Detailed query of connected USB Android devices via `adb devices -l`.
  Future<List<AdbDeviceInfo>> getConnectedUsbDevices() async {
    try {
      final res = await Process.run(
        _adbExecutable,
        ['devices', '-l'],
        environment: Platform.isWindows
            ? {'ANDROID_USER_HOME': Platform.environment['USERPROFILE'] ?? ''}
            : null,
      );
      if (res.exitCode != 0) return const [];
      final lines = res.stdout.toString().split('\n');
      final devices = <AdbDeviceInfo>[];
      for (final raw in lines.skip(1)) {
        final line = raw.trim();
        if (line.isEmpty) continue;
        final parts = line.split(RegExp(r'\s+'));
        if (parts.length < 2) continue;
        final serial = parts[0];
        if (serial.contains(':')) continue; // Skip network ADB endpoints

        final state = parts[1];
        final isAuthorized = state == 'device';

        String model = '';
        String product = '';
        for (final token in parts) {
          if (token.startsWith('model:')) {
            model = token.substring(6);
          } else if (token.startsWith('product:')) {
            product = token.substring(8);
          }
        }

        devices.add(AdbDeviceInfo(
          serial: serial,
          model: model.isNotEmpty ? model : 'Android USB',
          product: product,
          isAuthorized: isAuthorized,
        ));
      }
      return devices;
    } catch (_) {
      return const [];
    }
  }

  /// Establishes a zero-latency USB TCP tunnel (`adb forward tcp:port tcp:port`
  /// and `adb reverse tcp:8767 tcp:8767`) to the KoeStream Android server running on the phone.
  Future<bool> enableUsbServerTunnel({
    String? serial,
    int port = 8765,
    int reverseSignalingPort = 8767,
  }) async {
    try {
      final baseArgs = <String>[];
      if (serial != null && serial.isNotEmpty) {
        baseArgs.addAll(['-s', serial]);
      } else {
        baseArgs.add('-d');
      }
      final forwardArgs = [...baseArgs, 'forward', 'tcp:$port', 'tcp:$port'];
      final env = Platform.isWindows
          ? {'ANDROID_USER_HOME': Platform.environment['USERPROFILE'] ?? ''}
          : null;

      final res = await Process.run(
        _adbExecutable,
        forwardArgs,
        environment: env,
      );
      if (res.exitCode != 0) return false;

      // Also enable reverse tunnel for Mobile -> PC bidirectional file & clipboard transfer over USB
      try {
        await Process.run(
          _adbExecutable,
          [
            ...baseArgs,
            'reverse',
            'tcp:$reverseSignalingPort',
            'tcp:$reverseSignalingPort',
          ],
          environment: env,
        );
      } catch (_) {}

      return true;
    } catch (_) {
      return false;
    }
  }
}

/// Backwards compatibility alias for [UsbTunnelService].
typedef UsbScrcpyService = UsbTunnelService;

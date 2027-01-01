import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'sha256_hasher.dart';

/// Default GitHub Releases endpoint for KoeStream.
const String kDefaultLatestReleaseApiUrl =
    'https://api.github.com/repos/flm33p/koestream/releases/latest';

/// Metadata for an available KoeStream release matching the current platform.
class UpdateReleaseInfo {
  final String version;
  final String tagName;
  final String releasePageUrl;
  final String assetName;
  final String assetDownloadUrl;
  final String checksumsUrl;
  final bool isPortableWindows;

  const UpdateReleaseInfo({
    required this.version,
    required this.tagName,
    required this.releasePageUrl,
    required this.assetName,
    required this.assetDownloadUrl,
    required this.checksumsUrl,
    this.isPortableWindows = false,
  });
}

/// Live progress snapshot while downloading/verifying an update package.
class UpdateDownloadProgress {
  final int receivedBytes;
  final int totalBytes;
  final String phase; // 'downloading' | 'verifying' | 'installing'

  const UpdateDownloadProgress({
    required this.receivedBytes,
    required this.totalBytes,
    required this.phase,
  });
}

/// Outcome returned after applying a SHA-256 verified update.
enum UpdateApplyResult {
  restarting,
  downloadedPortable,
  launchedAndroidInstaller,
  androidPermissionRequired,
  downloadedManual,
}

/// Typed update error carrying a machine-readable code for i18n mapping.
class UpdateException implements Exception {
  final String code;
  final String message;

  const UpdateException(this.code, this.message);

  @override
  String toString() => 'UpdateException($code): $message';
}

/// Parses a SemVer string (ignoring optional `v` prefix and `-pre`/`+build` suffixes).
List<int>? parseSemVerTriple(String raw) {
  var clean = raw.trim();
  if (clean.startsWith('v') || clean.startsWith('V')) {
    clean = clean.substring(1);
  }
  final core = clean.split(RegExp(r'[-+]')).first.trim();
  final parts = core.split('.');
  if (parts.length < 3) return null;
  final maj = int.tryParse(parts[0]);
  final min = int.tryParse(parts[1]);
  final pat = int.tryParse(parts[2]);
  if (maj == null || min == null || pat == null) return null;
  return [maj, min, pat];
}

/// Compares two SemVer strings (`>0` if `a > b`, `0` if equal, `<0` if `a < b`).
int compareSemVer(String a, String b) {
  final pa = parseSemVerTriple(a) ?? const [0, 0, 0];
  final pb = parseSemVerTriple(b) ?? const [0, 0, 0];
  for (var i = 0; i < 3; i++) {
    if (pa[i] != pb[i]) return pa[i].compareTo(pb[i]);
  }
  return 0;
}

/// Returns `true` when [remote] is strictly newer than [current].
bool isNewerVersion(String remote, String current) =>
    compareSemVer(remote, current) > 0;

/// Parses a standard `SHA256SUMS.txt` file into `filename -> lowercase_64_hex`.
Map<String, String> parseSha256Sums(String content) {
  final map = <String, String>{};
  final hex64 = RegExp(r'^[0-9a-fA-F]{64}$');
  for (final rawLine in content.split(RegExp(r'\r?\n'))) {
    final line = rawLine.trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    final match = RegExp(r'^([0-9a-fA-F]{64})\s+\*?(.+)$').firstMatch(line);
    if (match == null) continue;
    final digest = match.group(1)!.toLowerCase();
    var filename = match.group(2)!.trim();
    if (filename.contains('/')) {
      filename = filename.split('/').last;
    }
    if (filename.contains('\\')) {
      filename = filename.split('\\').last;
    }
    if (hex64.hasMatch(digest) && filename.isNotEmpty) {
      map[filename] = digest;
    }
  }
  return map;
}

/// Detects whether Windows is running from a portable `.zip` folder (no Inno Setup `unins*.exe`).
bool detectWindowsPortableInstall(String resolvedExecutablePath) {
  try {
    final dir = File(resolvedExecutablePath).parent;
    if (!dir.existsSync()) return true;
    for (final entity in dir.listSync(followLinks: false)) {
      if (entity is File) {
        final name = entity.uri.pathSegments.last.toLowerCase();
        if (name.startsWith('unins') && name.endsWith('.exe')) {
          return false;
        }
      }
    }
    return true;
  } catch (_) {
    return true;
  }
}

/// Service handling GitHub Releases polling, SHA-256 verification, and platform install launch.
class UpdateService {
  final String latestReleaseApiUrl;

  const UpdateService({
    this.latestReleaseApiUrl = kDefaultLatestReleaseApiUrl,
  });

  String _expectedAssetName(String targetPlatform, bool isPortableWindows) {
    switch (targetPlatform) {
      case 'windows':
        return isPortableWindows
            ? 'koestream-windows-x64.zip'
            : 'koestream-windows-x64-setup.exe';
      case 'android':
        return 'koestream-android.apk';
      case 'linux':
      default:
        return 'koestream-linux-x64.tar.gz';
    }
  }

  /// Fetches `releases/latest` and returns [UpdateReleaseInfo] if a newer release exists.
  Future<UpdateReleaseInfo?> checkForUpdate({
    required String currentVersion,
    required String targetPlatform,
    bool isPortableWindows = false,
  }) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 8);
    try {
      final req = await client.getUrl(Uri.parse(latestReleaseApiUrl));
      req.headers.set('Accept', 'application/vnd.github+json');
      req.headers.set('User-Agent', 'KoeStream/$currentVersion');
      final resp = await req.close().timeout(const Duration(seconds: 12));
      if (resp.statusCode != 200) {
        throw UpdateException(
          'http_error',
          'GitHub API returned HTTP ${resp.statusCode}',
        );
      }
      final body = await resp.transform(utf8.decoder).join();
      final decoded = json.decode(body);
      if (decoded is! Map<String, dynamic>) {
        throw const UpdateException('invalid_response', 'Invalid JSON payload');
      }
      final tag = decoded['tag_name']?.toString() ?? '';
      if (tag.isEmpty || !isNewerVersion(tag, currentVersion)) {
        return null;
      }
      final cleanVer = tag.startsWith('v') || tag.startsWith('V')
          ? tag.substring(1)
          : tag;
      final expectedAsset =
          _expectedAssetName(targetPlatform, isPortableWindows);
      final assetsRaw = decoded['assets'];
      String? assetUrl;
      String? checksumsUrl;
      if (assetsRaw is List) {
        for (final item in assetsRaw) {
          if (item is! Map<String, dynamic>) continue;
          final name = item['name']?.toString() ?? '';
          final url = item['browser_download_url']?.toString() ?? '';
          if (name == expectedAsset && url.isNotEmpty) {
            assetUrl = url;
          } else if (name == 'SHA256SUMS.txt' && url.isNotEmpty) {
            checksumsUrl = url;
          }
        }
      }
      if (assetUrl == null || checksumsUrl == null) {
        throw UpdateException(
          'asset_missing',
          'Missing $expectedAsset or SHA256SUMS.txt in release $tag',
        );
      }
      return UpdateReleaseInfo(
        version: cleanVer,
        tagName: tag,
        releasePageUrl: decoded['html_url']?.toString() ??
            'https://github.com/flm33p/koestream/releases/tag/$tag',
        assetName: expectedAsset,
        assetDownloadUrl: assetUrl,
        checksumsUrl: checksumsUrl,
        isPortableWindows: isPortableWindows,
      );
    } on UpdateException {
      rethrow;
    } catch (e) {
      throw UpdateException('network_error', e.toString());
    } finally {
      client.close(force: true);
    }
  }

  /// Downloads `SHA256SUMS.txt` and the update binary, verifying SHA-256 strictly.
  /// Deletes any corrupt temporary file before throwing on mismatch.
  Future<File> downloadAndVerifyUpdate(
    UpdateReleaseInfo info, {
    required Directory destinationDir,
    void Function(UpdateDownloadProgress)? onProgress,
  }) async {
    await destinationDir.create(recursive: true);
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 12);
    final partFile = File(
      '${destinationDir.path}${Platform.pathSeparator}${info.assetName}.part',
    );
    final finalFile = File(
      '${destinationDir.path}${Platform.pathSeparator}${info.assetName}',
    );
    try {
      // 1. Fetch SHA256SUMS.txt
      final sumReq = await client.getUrl(Uri.parse(info.checksumsUrl));
      sumReq.headers.set('User-Agent', 'KoeStream-Updater');
      final sumResp = await sumReq.close().timeout(const Duration(seconds: 15));
      if (sumResp.statusCode != 200) {
        throw UpdateException(
          'checksum_fetch_failed',
          'SHA256SUMS.txt returned HTTP ${sumResp.statusCode}',
        );
      }
      final sumsText = await sumResp.transform(utf8.decoder).join();
      final sums = parseSha256Sums(sumsText);
      final expectedHash = sums[info.assetName];
      if (expectedHash == null || expectedHash.isEmpty) {
        throw UpdateException(
          'checksum_missing',
          'No SHA-256 entry found for ${info.assetName}',
        );
      }

      // 2. Download binary asset into .part file
      if (await partFile.exists()) {
        await partFile.delete();
      }
      final assetReq = await client.getUrl(Uri.parse(info.assetDownloadUrl));
      assetReq.headers.set('User-Agent', 'KoeStream-Updater');
      final assetResp =
          await assetReq.close().timeout(const Duration(seconds: 30));
      if (assetResp.statusCode != 200) {
        throw UpdateException(
          'download_failed',
          'Asset download returned HTTP ${assetResp.statusCode}',
        );
      }
      final totalBytes =
          assetResp.contentLength > 0 ? assetResp.contentLength : 0;
      var receivedBytes = 0;
      final sink = partFile.openWrite();
      try {
        await for (final chunk in assetResp) {
          sink.add(chunk);
          receivedBytes += chunk.length;
          onProgress?.call(
            UpdateDownloadProgress(
              receivedBytes: receivedBytes,
              totalBytes: totalBytes,
              phase: 'downloading',
            ),
          );
        }
        await sink.flush();
      } finally {
        await sink.close();
      }

      // 3. Verify SHA-256 digest before accepting the downloaded file
      onProgress?.call(
        UpdateDownloadProgress(
          receivedBytes: receivedBytes,
          totalBytes: totalBytes,
          phase: 'verifying',
        ),
      );
      final actualHash = await computeFileSha256(partFile);
      if (!constantTimeHexEquals(actualHash, expectedHash)) {
        if (await partFile.exists()) {
          await partFile.delete();
        }
        throw UpdateException(
          'sha256_mismatch',
          'Expected $expectedHash, got $actualHash',
        );
      }

      if (await finalFile.exists()) {
        await finalFile.delete();
      }
      return await partFile.rename(finalFile.path);
    } on UpdateException {
      if (await partFile.exists()) {
        try {
          await partFile.delete();
        } catch (_) {}
      }
      rethrow;
    } catch (e) {
      if (await partFile.exists()) {
        try {
          await partFile.delete();
        } catch (_) {}
      }
      throw UpdateException('download_failed', e.toString());
    } finally {
      client.close(force: true);
    }
  }

  /// Launches the verified update installer for the current platform.
  Future<UpdateApplyResult> applyVerifiedUpdate(
    UpdateReleaseInfo info,
    File verifiedFile, {
    MethodChannel? androidChannel,
  }) async {
    if (Platform.isWindows) {
      if (info.isPortableWindows) {
        await Process.start(
          'explorer',
          ['/select,', verifiedFile.path],
          mode: ProcessStartMode.detached,
        );
        return UpdateApplyResult.downloadedPortable;
      }
      await Process.start(
        verifiedFile.path,
        const ['/SILENT', '/CLOSEAPPLICATIONS', '/RESTARTAPPLICATIONS'],
        mode: ProcessStartMode.detached,
      );
      return UpdateApplyResult.restarting;
    }
    if (Platform.isAndroid && androidChannel != null) {
      final res = await androidChannel.invokeMethod<String>(
        'installApk',
        {'path': verifiedFile.path},
      );
      return res == 'permission_required'
          ? UpdateApplyResult.androidPermissionRequired
          : UpdateApplyResult.launchedAndroidInstaller;
    }
    if (Platform.isLinux) {
      await Process.start(
        'xdg-open',
        [verifiedFile.parent.path],
        mode: ProcessStartMode.detached,
      );
      return UpdateApplyResult.downloadedManual;
    }
    return UpdateApplyResult.downloadedManual;
  }
}

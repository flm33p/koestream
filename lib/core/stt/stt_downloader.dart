import 'dart:io';
import '../updater/sha256_hasher.dart';
import 'stt_catalog.dart';

/// Progress snapshot emitted during on-demand runtime or model download.
class SttDownloadProgress {
  final String phase; // 'runtime' | 'model' | 'verifying' | 'extracting'
  final String currentFile;
  final int receivedBytes;
  final int totalBytes;
  final int fileIndex;
  final int totalFiles;

  const SttDownloadProgress({
    required this.phase,
    required this.currentFile,
    required this.receivedBytes,
    required this.totalBytes,
    required this.fileIndex,
    required this.totalFiles,
  });

  double get fraction => totalBytes > 0
      ? (receivedBytes / totalBytes).clamp(0.0, 1.0)
      : 0.0;
}

/// Typed download/verification exception with a stable error code for i18n.
class SttDownloadException implements Exception {
  final String code;
  final String message;

  const SttDownloadException(this.code, this.message);

  @override
  String toString() => 'SttDownloadException($code): $message';
}

/// Downloads and strictly verifies ONNX Runtime and STT model packs with SHA-256.
class SttDownloader {
  const SttDownloader();

  Directory runtimeDir(Directory rootDir) =>
      Directory('${rootDir.path}${Platform.pathSeparator}runtime');

  String runtimeLibraryPath(
    Directory rootDir, {
    SttRuntimePackage? package,
  }) {
    final pkg = package ?? currentSttRuntimePackage();
    final libName = pkg?.targetLibraryFilename ??
        (Platform.isWindows ? 'onnxruntime.dll' : 'libonnxruntime.so');
    return '${runtimeDir(rootDir).path}${Platform.pathSeparator}$libName';
  }

  Directory modelDir(Directory rootDir, SttModelDescriptor model) => Directory(
        '${rootDir.path}${Platform.pathSeparator}models${Platform.pathSeparator}${model.id}',
      );

  bool isRuntimeInstalled(
    Directory rootDir, {
    SttRuntimePackage? package,
  }) {
    return File(runtimeLibraryPath(rootDir, package: package)).existsSync();
  }

  bool isModelInstalled(Directory rootDir, SttModelDescriptor model) {
    final dir = modelDir(rootDir, model);
    if (!dir.existsSync()) return false;
    for (final f in model.files) {
      final file = File('${dir.path}${Platform.pathSeparator}${f.filename}');
      if (!file.existsSync() || file.lengthSync() <= 0) {
        return false;
      }
    }
    return true;
  }

  /// Ensures the platform ONNX Runtime shared library is installed and extracted.
  Future<File> ensureRuntimeInstalled(
    Directory rootDir, {
    SttRuntimePackage? package,
    void Function(SttDownloadProgress)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final pkg = package ?? currentSttRuntimePackage();
    if (pkg == null) {
      throw const SttDownloadException(
        'unsupported_platform',
        'Local dictation is only supported on Windows and Linux desktop.',
      );
    }

    final rtDir = runtimeDir(rootDir);
    await rtDir.create(recursive: true);
    final targetLib = File(runtimeLibraryPath(rootDir, package: pkg));
    if (await targetLib.exists() && await targetLib.length() > 0) {
      return targetLib;
    }

    final archiveFile = File(
      '${rtDir.path}${Platform.pathSeparator}${pkg.archiveFilename}',
    );
    final extractTmp = Directory(
      '${rtDir.path}${Platform.pathSeparator}_extract_tmp',
    );
    try {
      await _downloadAndVerifyFile(
        url: pkg.url,
        destFile: archiveFile,
        expectedSha256: pkg.archiveSha256,
        expectedSizeBytes: pkg.archiveSizeBytes,
        phase: 'runtime',
        displayName: pkg.archiveFilename,
        fileIndex: 1,
        totalFiles: 1,
        onProgress: onProgress,
        isCancelled: isCancelled,
      );

      onProgress?.call(
        SttDownloadProgress(
          phase: 'extracting',
          currentFile: pkg.targetLibraryFilename,
          receivedBytes: pkg.archiveSizeBytes,
          totalBytes: pkg.archiveSizeBytes,
          fileIndex: 1,
          totalFiles: 1,
        ),
      );

      if (await extractTmp.exists()) {
        await extractTmp.delete(recursive: true);
      }
      await extractTmp.create(recursive: true);

      final tarArgs = pkg.isTarGz
          ? ['-xzf', archiveFile.path, '-C', extractTmp.path, pkg.archiveEntryPath]
          : ['-xf', archiveFile.path, '-C', extractTmp.path, pkg.archiveEntryPath];
      final res = await Process.run('tar', tarArgs);
      if (res.exitCode != 0) {
        throw SttDownloadException(
          'extract_failed',
          'tar exited with ${res.exitCode}: ${res.stderr}',
        );
      }

      final extracted = File(
        '${extractTmp.path}${Platform.pathSeparator}${pkg.archiveEntryPath.replaceAll('/', Platform.pathSeparator)}',
      );
      if (!await extracted.exists()) {
        throw SttDownloadException(
          'extract_failed',
          'Extracted library missing: ${extracted.path}',
        );
      }
      if (await targetLib.exists()) {
        await targetLib.delete();
      }
      await extracted.rename(targetLib.path);
      return targetLib;
    } finally {
      if (await archiveFile.exists()) {
        try {
          await archiveFile.delete();
        } catch (_) {}
      }
      if (await extractTmp.exists()) {
        try {
          await extractTmp.delete(recursive: true);
        } catch (_) {}
      }
    }
  }

  /// Downloads all files for [model] into `rootDir/models/<id>/` with SHA-256 verification.
  Future<Directory> downloadModel(
    Directory rootDir,
    SttModelDescriptor model, {
    void Function(SttDownloadProgress)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final dir = modelDir(rootDir, model);
    await dir.create(recursive: true);

    final totalFiles = model.files.length;
    for (var i = 0; i < totalFiles; i++) {
      if (isCancelled?.call() == true) {
        throw const SttDownloadException('cancelled', 'Download cancelled');
      }
      final artifact = model.files[i];
      final destFile = File('${dir.path}${Platform.pathSeparator}${artifact.filename}');

      if (await destFile.exists()) {
        final existingHash = await computeFileSha256(destFile);
        if (constantTimeHexEquals(existingHash, artifact.sha256)) {
          continue;
        }
        await destFile.delete();
      }

      await _downloadAndVerifyFile(
        url: artifact.url,
        destFile: destFile,
        expectedSha256: artifact.sha256,
        expectedSizeBytes: artifact.sizeBytes,
        phase: 'model',
        displayName: artifact.filename,
        fileIndex: i + 1,
        totalFiles: totalFiles,
        onProgress: onProgress,
        isCancelled: isCancelled,
      );
    }

    return dir;
  }

  /// Deletes a downloaded model directory from disk.
  Future<void> deleteModel(Directory rootDir, SttModelDescriptor model) async {
    final dir = modelDir(rootDir, model);
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  }

  Future<void> _downloadAndVerifyFile({
    required String url,
    required File destFile,
    required String expectedSha256,
    required int expectedSizeBytes,
    required String phase,
    required String displayName,
    required int fileIndex,
    required int totalFiles,
    void Function(SttDownloadProgress)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final partFile = File('${destFile.path}.part');
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    try {
      if (await partFile.exists()) {
        await partFile.delete();
      }
      final req = await client.getUrl(Uri.parse(url));
      req.headers.set('User-Agent', 'KoeStream-STT-Downloader');
      final resp = await req.close().timeout(const Duration(seconds: 30));
      if (resp.statusCode != 200) {
        throw SttDownloadException(
          'network_error',
          'Download returned HTTP ${resp.statusCode} for $displayName',
        );
      }

      final totalBytes =
          resp.contentLength > 0 ? resp.contentLength : expectedSizeBytes;
      var received = 0;
      final sink = partFile.openWrite();
      try {
        await for (final chunk in resp) {
          if (isCancelled?.call() == true) {
            throw const SttDownloadException('cancelled', 'Download cancelled');
          }
          sink.add(chunk);
          received += chunk.length;
          onProgress?.call(
            SttDownloadProgress(
              phase: phase,
              currentFile: displayName,
              receivedBytes: received,
              totalBytes: totalBytes,
              fileIndex: fileIndex,
              totalFiles: totalFiles,
            ),
          );
        }
        await sink.flush();
      } finally {
        await sink.close();
      }

      onProgress?.call(
        SttDownloadProgress(
          phase: 'verifying',
          currentFile: displayName,
          receivedBytes: received,
          totalBytes: totalBytes,
          fileIndex: fileIndex,
          totalFiles: totalFiles,
        ),
      );
      final actualHash = await computeFileSha256(partFile);
      if (!constantTimeHexEquals(actualHash, expectedSha256)) {
        if (await partFile.exists()) {
          await partFile.delete();
        }
        throw SttDownloadException(
          'sha256_mismatch',
          'SHA-256 mismatch for $displayName: expected $expectedSha256, got $actualHash',
        );
      }

      if (await destFile.exists()) {
        await destFile.delete();
      }
      await partFile.rename(destFile.path);
    } on SttDownloadException {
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
      throw SttDownloadException('network_error', e.toString());
    } finally {
      client.close(force: true);
    }
  }
}

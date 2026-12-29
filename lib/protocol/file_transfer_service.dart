import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'crypto_pairing_service.dart';

typedef _GetDroppedPtrC = Pointer<Uint8> Function();
typedef _GetDroppedPtrDart = Pointer<Uint8> Function();
typedef _GetDroppedLenC = Int32 Function();
typedef _GetDroppedLenDart = int Function();
typedef _ClearDroppedC = Void Function();
typedef _ClearDroppedDart = void Function();

enum TransferDirection {
  sending,
  receiving,
}

enum TransferState {
  idle,
  awaitingConfirmation,
  inProgress,
  completed,
  cancelled,
  error,
}

/// Live state of the currently active file/folder transfer batch.
/// Only active transfers are kept in memory (no persistent completed history).
class ActiveTransferProgress {
  final String transferId;
  final TransferDirection direction;
  final String peerName;
  final String currentFileName;
  final String relativePath;
  final int currentFileIndex;
  final int totalFilesCount;
  final int transferredBytes;
  final int totalBytes;
  final double speedBytesPerSec;
  final TransferState state;
  final String? savedFilePath;
  final String? errorMessage;

  const ActiveTransferProgress({
    required this.transferId,
    required this.direction,
    required this.peerName,
    required this.currentFileName,
    this.relativePath = '',
    this.currentFileIndex = 1,
    this.totalFilesCount = 1,
    required this.transferredBytes,
    required this.totalBytes,
    this.speedBytesPerSec = 0.0,
    this.state = TransferState.inProgress,
    this.savedFilePath,
    this.errorMessage,
  });

  double get progressFraction {
    if (totalBytes <= 0) return 1.0;
    return (transferredBytes / totalBytes).clamp(0.0, 1.0);
  }

  int get progressPercent => (progressFraction * 100).round().clamp(0, 100);

  double get speedMbps => speedBytesPerSec / (1024 * 1024);

  ActiveTransferProgress copyWith({
    String? currentFileName,
    String? relativePath,
    int? currentFileIndex,
    int? totalFilesCount,
    int? transferredBytes,
    int? totalBytes,
    double? speedBytesPerSec,
    TransferState? state,
    String? savedFilePath,
    String? errorMessage,
  }) {
    return ActiveTransferProgress(
      transferId: transferId,
      direction: direction,
      peerName: peerName,
      currentFileName: currentFileName ?? this.currentFileName,
      relativePath: relativePath ?? this.relativePath,
      currentFileIndex: currentFileIndex ?? this.currentFileIndex,
      totalFilesCount: totalFilesCount ?? this.totalFilesCount,
      transferredBytes: transferredBytes ?? this.transferredBytes,
      totalBytes: totalBytes ?? this.totalBytes,
      speedBytesPerSec: speedBytesPerSec ?? this.speedBytesPerSec,
      state: state ?? this.state,
      savedFilePath: savedFilePath ?? this.savedFilePath,
      errorMessage: errorMessage ?? this.errorMessage,
    );
  }
}

/// Ephemeral completion event emitted when a transfer or batch finishes,
/// allowing the UI to display a temporary notice with an "Open Downloads" button.
class TransferCompletionNotice {
  final String peerName;
  final TransferDirection direction;
  final int filesCount;
  final String primaryFileName;
  final String destinationDirectory;
  final String? lastSavedFilePath;

  const TransferCompletionNotice({
    required this.peerName,
    required this.direction,
    required this.filesCount,
    required this.primaryFileName,
    required this.destinationDirectory,
    this.lastSavedFilePath,
  });
}

/// Ephemeral event emitted when an E2EE encrypted clipboard text arrives.
class ClipboardReceivedNotice {
  final String peerId;
  final String peerName;
  final String text;

  const ClipboardReceivedNotice({
    required this.peerId,
    required this.peerName,
    required this.text,
  });
}

/// Request metadata passed to the optional manual confirmation callback on receiver.
class IncomingTransferRequest {
  final String transferId;
  final String peerId;
  final String peerName;
  final String fileName;
  final int totalBytes;
  final int totalFilesCount;

  const IncomingTransferRequest({
    required this.transferId,
    required this.peerId,
    required this.peerName,
    required this.fileName,
    required this.totalBytes,
    this.totalFilesCount = 1,
  });
}

class _ReceivingFileContext {
  final String transferId;
  final String peerId;
  final String peerName;
  final String publicKeyHex;
  final String fileName;
  final String relativePath;
  final int totalBytes;
  final String expectedSha256;
  final int fileIndex;
  final int totalFilesCount;
  final File tempFile;
  final IOSink sink;
  final HashSink hashSink;
  int receivedBytes = 0;
  DateTime startedAt = DateTime.now();
  bool cancelled = false;

  _ReceivingFileContext({
    required this.transferId,
    required this.peerId,
    required this.peerName,
    required this.publicKeyHex,
    required this.fileName,
    required this.relativePath,
    required this.totalBytes,
    required this.expectedSha256,
    required this.fileIndex,
    required this.totalFilesCount,
    required this.tempFile,
    required this.sink,
    required this.hashSink,
  });
}

class _ResolvedSendItem {
  final File file;
  final String fileName;
  final String relativePath;
  final int byteLength;

  const _ResolvedSendItem({
    required this.file,
    required this.fileName,
    required this.relativePath,
    required this.byteLength,
  });
}

/// Bidirectional Zero-Trust E2EE File, Folder & Clipboard Transfer Service.
///
/// Features:
/// - Chunked HTTP streaming (64 KB blocks) with ChaCha20-Poly1305 AEAD encryption.
/// - Full-file SHA-256 verification.
/// - Flow-control pacing to avoid jitter on active real-time video/audio streams.
/// - Automatic collision-safe naming (`archivo (1).ext`) directly in root `Downloads`.
/// - Recursive folder hierarchy preservation.
/// - Zero persistent history: clears active state immediately upon completion.
class FileTransferService {
  static const int defaultChunkSize = 64 * 1024; // 64 KB chunks
  static const MethodChannel _nativeChannel =
      MethodChannel('com.koestream.server/native');

  final CryptoPairingService cryptoService;
  String? customDownloadsDirectory;
  bool requireConfirmationBeforeReceiving;

  /// Optional callback invoked when [requireConfirmationBeforeReceiving] is true.
  Future<bool> Function(IncomingTransferRequest request)?
      onConfirmIncomingTransfer;

  final ValueNotifier<ActiveTransferProgress?> activeTransfer =
      ValueNotifier<ActiveTransferProgress?>(null);

  final StreamController<TransferCompletionNotice> _completionController =
      StreamController<TransferCompletionNotice>.broadcast();
  final StreamController<ClipboardReceivedNotice> _clipboardController =
      StreamController<ClipboardReceivedNotice>.broadcast();

  final Map<String, _ReceivingFileContext> _receivingContexts = {};
  final Set<String> _cancelledTransferIds = {};
  String? _activeSendingTransferId;

  FileTransferService({
    required this.cryptoService,
    this.customDownloadsDirectory,
    this.requireConfirmationBeforeReceiving = false,
    this.onConfirmIncomingTransfer,
  });

  Stream<TransferCompletionNotice> get onTransferCompleted =>
      _completionController.stream;
  Stream<ClipboardReceivedNotice> get onClipboardReceived =>
      _clipboardController.stream;

  /// Resolves the system's root `Downloads` directory on Windows, Linux, and Android.
  String resolveDownloadsDirectoryPath() {
    if (customDownloadsDirectory != null &&
        customDownloadsDirectory!.trim().isNotEmpty) {
      return customDownloadsDirectory!.trim();
    }
    if (Platform.environment.containsKey('FLUTTER_TEST')) {
      return Directory.systemTemp.path;
    }
    if (!kIsWeb && Platform.isAndroid) {
      final androidPubDownload = Directory('/storage/emulated/0/Download');
      if (androidPubDownload.existsSync()) {
        return androidPubDownload.path;
      }
      return '/sdcard/Download';
    }
    if (!kIsWeb && Platform.isWindows) {
      final profile = Platform.environment['USERPROFILE'] ?? '';
      if (profile.isNotEmpty) {
        final dl = Directory('$profile\\Downloads');
        if (dl.existsSync()) return dl.path;
      }
    }
    if (!kIsWeb && Platform.isLinux) {
      final home = Platform.environment['HOME'] ?? '';
      if (home.isNotEmpty) {
        final dl = Directory('$home/Downloads');
        if (dl.existsSync()) return dl.path;
        final descargas = Directory('$home/Descargas');
        if (descargas.existsSync()) return descargas.path;
        return '$home/Downloads';
      }
    }
    return Directory.current.path;
  }

  /// Sanitizes a relative path and resolves a collision-free destination File inside [baseDir].
  /// If `archivo.txt` already exists, returns `archivo (1).txt`, `archivo (2).txt`, etc.
  static File resolveUniqueDestinationFile(
    Directory baseDir,
    String rawRelativePath,
  ) {
    final normalized = rawRelativePath.replaceAll('\\', '/').trim();
    final safeSegments = normalized
        .split('/')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty && s != '.' && s != '..')
        .map((s) => s.replaceAll(RegExp(r'[:*?"<>|]'), '_'))
        .toList();

    if (safeSegments.isEmpty) {
      safeSegments.add('received_file');
    }

    final fileName = safeSegments.last;
    final subDirs = safeSegments.length > 1
        ? safeSegments.sublist(0, safeSegments.length - 1)
        : const <String>[];

    final sep = Platform.pathSeparator;
    final targetDirPath = subDirs.isEmpty
        ? baseDir.path
        : '${baseDir.path}$sep${subDirs.join(sep)}';
    final targetDir = Directory(targetDirPath);
    if (!targetDir.existsSync()) {
      targetDir.createSync(recursive: true);
    }

    final dotIndex = fileName.lastIndexOf('.');
    final hasExtension = dotIndex > 0 && dotIndex < fileName.length - 1;
    final stem = hasExtension ? fileName.substring(0, dotIndex) : fileName;
    final ext = hasExtension ? fileName.substring(dotIndex) : '';

    var candidate = File('${targetDir.path}$sep$fileName');
    var counter = 1;
    while (candidate.existsSync()) {
      candidate = File('${targetDir.path}$sep$stem ($counter)$ext');
      counter++;
    }
    return candidate;
  }

  /// Expands a list of file or folder paths into individual [_ResolvedSendItem] entries,
  /// preserving relative subfolder hierarchies when directories are included.
  Future<List<_ResolvedSendItem>> _expandPathsToSendItems(
    List<String> paths,
  ) async {
    final items = <_ResolvedSendItem>[];
    for (final rawPath in paths) {
      final cleanPath = rawPath.trim();
      if (cleanPath.isEmpty) continue;
      final type = await FileSystemEntity.type(cleanPath);
      if (type == FileSystemEntityType.file) {
        final f = File(cleanPath);
        if (await f.exists()) {
          final name = f.uri.pathSegments.isNotEmpty
              ? f.uri.pathSegments.last
              : cleanPath.split(RegExp(r'[/\\]')).last;
          final len = await f.length();
          items.add(_ResolvedSendItem(
            file: f,
            fileName: name,
            relativePath: name,
            byteLength: len,
          ));
        }
      } else if (type == FileSystemEntityType.directory) {
        final dir = Directory(cleanPath);
        if (await dir.exists()) {
          final dirName = dir.uri.pathSegments
                  .where((s) => s.isNotEmpty)
                  .lastOrNull ??
              cleanPath.split(RegExp(r'[/\\]')).where((s) => s.isNotEmpty).last;
          await for (final entity
              in dir.list(recursive: true, followLinks: false)) {
            if (entity is File) {
              final relInside = entity.path
                  .substring(dir.path.length)
                  .replaceAll('\\', '/')
                  .replaceFirst(RegExp(r'^/+'), '');
              final relPath =
                  relInside.isEmpty ? dirName : '$dirName/$relInside';
              final fileName = relPath.split('/').last;
              final len = await entity.length();
              items.add(_ResolvedSendItem(
                file: entity,
                fileName: fileName,
                relativePath: relPath,
                byteLength: len,
              ));
            }
          }
        }
      }
    }
    return items;
  }

  /// Cancels the currently active sending or receiving transfer and notifies the remote peer.
  Future<void> cancelActiveTransfer({
    String? remoteHost,
    int? remotePort,
  }) async {
    final current = activeTransfer.value;
    if (current == null) return;
    final id = current.transferId;
    _cancelledTransferIds.add(id);

    final recvCtx = _receivingContexts.remove(id);
    if (recvCtx != null) {
      recvCtx.cancelled = true;
      try {
        await recvCtx.sink.close();
      } catch (_) {}
      try {
        if (await recvCtx.tempFile.exists()) {
          await recvCtx.tempFile.delete();
        }
      } catch (_) {}
    }

    activeTransfer.value = null;

    if (remoteHost != null && remoteHost.isNotEmpty && remotePort != null) {
      final client = HttpClient()
        ..connectionTimeout = const Duration(milliseconds: 1500);
      try {
        final uri = Uri.http('$remoteHost:$remotePort', '/api/transfer/cancel');
        final req = await client.postUrl(uri);
        req.headers.contentType = ContentType.json;
        req.add(utf8.encode(json.encode({'transferId': id})));
        await req.close().timeout(const Duration(seconds: 1));
      } catch (_) {
      } finally {
        client.close(force: true);
      }
    }
  }

  /// Sends one or more files or folders to the target peer over HTTP chunked E2EE streaming.
  Future<bool> sendFilesAndDirectories({
    required String targetHost,
    required int targetPort,
    required String targetPeerId,
    required String targetPeerName,
    String? targetPublicKeyHex,
    required String localPeerId,
    required String localDisplayName,
    required List<String> paths,
    bool isStreamingActive = false,
  }) async {
    final items = await _expandPathsToSendItems(paths);
    if (items.isEmpty) return false;

    final localPubHex = await cryptoService.getPublicKeyHex();
    if (targetPublicKeyHex != null &&
        targetPublicKeyHex.isNotEmpty &&
        !cryptoService.isPeerTrusted(targetPeerId,
            publicKeyHex: targetPublicKeyHex)) {
      await cryptoService.pairAndTrustPeer(
        peerId: targetPeerId,
        computerName: targetPeerName,
        remotePublicKeyHex: targetPublicKeyHex,
        hostIp: targetHost,
        signalingPort: targetPort,
      );
    }

    final batchBytesTotal =
        items.fold<int>(0, (sum, item) => sum + item.byteLength);
    var batchBytesSent = 0;
    final batchStartTime = DateTime.now();
    String? lastTransferId;

    final client = HttpClient()
      ..connectionTimeout = const Duration(milliseconds: 4000);

    try {
      for (var i = 0; i < items.length; i++) {
        final item = items[i];
        final transferId =
            'tx-${DateTime.now().microsecondsSinceEpoch}-$i';
        lastTransferId = transferId;
        _activeSendingTransferId = transferId;

        final fileSha256 = await cryptoService.computeFileSha256(item.file);
        final challenge = cryptoService.generateChallengeNonce();
        final signature = await cryptoService.signChallenge(
          peerId: targetPeerId,
          challengeHex: challenge,
          publicKeyHex: targetPublicKeyHex,
        );

        activeTransfer.value = ActiveTransferProgress(
          transferId: transferId,
          direction: TransferDirection.sending,
          peerName: targetPeerName,
          currentFileName: item.fileName,
          relativePath: item.relativePath,
          currentFileIndex: i + 1,
          totalFilesCount: items.length,
          transferredBytes: batchBytesSent,
          totalBytes: batchBytesTotal,
          speedBytesPerSec: 0,
          state: TransferState.inProgress,
        );

        // 1. Handshake /api/transfer/start
        final startUri =
            Uri.http('$targetHost:$targetPort', '/api/transfer/start');
        final startReq = await client.postUrl(startUri);
        startReq.headers.contentType = ContentType.json;
        startReq.add(utf8.encode(json.encode({
          'transferId': transferId,
          'peerId': localPeerId,
          'peerName': localDisplayName,
          'publicKeyHex': localPubHex,
          'challengeHex': challenge,
          'signatureHex': signature,
          'fileName': item.fileName,
          'relativePath': item.relativePath,
          'totalBytes': item.byteLength,
          'sha256': fileSha256,
          'fileIndex': i + 1,
          'totalFilesCount': items.length,
        })));
        final startResp =
            await startReq.close().timeout(const Duration(seconds: 30));
        await startResp.drain<void>();
        if (startResp.statusCode != HttpStatus.ok) {
          activeTransfer.value = null;
          return false;
        }

        // 2. Stream encrypted chunks /api/transfer/chunk directly from file (O(1) memory)
        final raf = await item.file.open(mode: FileMode.read);
        final fileLength = item.byteLength;
        var offset = 0;
        var chunkIndex = 0;
        try {
          while (offset < fileLength) {
            if (_cancelledTransferIds.contains(transferId) ||
                _activeSendingTransferId != transferId) {
              await raf.close();
              await cancelActiveTransfer(
                remoteHost: targetHost,
                remotePort: targetPort,
              );
              return false;
            }

            final toRead = (offset + defaultChunkSize < fileLength)
                ? defaultChunkSize
                : (fileLength - offset);
            final rawChunk = await raf.read(toRead);
            final encryptedChunk = await cryptoService.encryptGenericPayload(
              peerId: targetPeerId,
              payload: rawChunk,
              publicKeyHex: targetPublicKeyHex,
            );

            final chunkUri = Uri.http(
              '$targetHost:$targetPort',
              '/api/transfer/chunk',
              {
                'transferId': transferId,
                'peerId': localPeerId,
                'chunkIndex': chunkIndex.toString(),
                'offset': offset.toString(),
              },
            );
            final chunkReq = await client.postUrl(chunkUri);
            chunkReq.headers.contentType = ContentType.binary;
            chunkReq.headers.set('X-Peer-Public-Key', localPubHex);
            chunkReq.add(encryptedChunk);
            final chunkResp =
                await chunkReq.close().timeout(const Duration(seconds: 15));
            await chunkResp.drain<void>();

            if (chunkResp.statusCode != HttpStatus.ok) {
              activeTransfer.value = null;
              return false;
            }

            final bytesInChunk = toRead;
            offset += bytesInChunk;
            chunkIndex++;
            batchBytesSent += bytesInChunk;

            final elapsedMs =
                DateTime.now().difference(batchStartTime).inMilliseconds;
            final speed = elapsedMs > 0
                ? (batchBytesSent * 1000.0) / elapsedMs
                : bytesInChunk.toDouble();

            activeTransfer.value = ActiveTransferProgress(
              transferId: transferId,
              direction: TransferDirection.sending,
              peerName: targetPeerName,
              currentFileName: item.fileName,
              relativePath: item.relativePath,
              currentFileIndex: i + 1,
              totalFilesCount: items.length,
              transferredBytes: batchBytesSent,
              totalBytes: batchBytesTotal,
              speedBytesPerSec: speed,
              state: TransferState.inProgress,
            );

            // Flow-control pacing during live camera/audio streaming to avoid network jitter
            if (isStreamingActive) {
              await Future<void>.delayed(const Duration(milliseconds: 2));
            }
          }
        } finally {
          await raf.close();
        }

        // 3. Complete /api/transfer/complete
        final completeUri =
            Uri.http('$targetHost:$targetPort', '/api/transfer/complete');
        final completeReq = await client.postUrl(completeUri);
        completeReq.headers.contentType = ContentType.json;
        completeReq.add(utf8.encode(json.encode({
          'transferId': transferId,
          'peerId': localPeerId,
          'sha256': fileSha256,
        })));
        final completeResp =
            await completeReq.close().timeout(const Duration(seconds: 10));
        await completeResp.drain<void>();
        if (completeResp.statusCode != HttpStatus.ok) {
          activeTransfer.value = null;
          return false;
        }
      }

      // Clear active transfer immediately (no completed history kept)
      activeTransfer.value = null;
      _activeSendingTransferId = null;

      if (!_completionController.isClosed) {
        _completionController.add(TransferCompletionNotice(
          peerName: targetPeerName,
          direction: TransferDirection.sending,
          filesCount: items.length,
          primaryFileName: items.first.fileName,
          destinationDirectory: resolveDownloadsDirectoryPath(),
        ));
      }
      return true;
    } catch (_) {
      if (lastTransferId != null) {
        await cancelActiveTransfer(
          remoteHost: targetHost,
          remotePort: targetPort,
        );
      } else {
        activeTransfer.value = null;
      }
      return false;
    } finally {
      client.close(force: true);
    }
  }

  /// Encrypts the system clipboard text with ChaCha20-Poly1305 E2EE and sends it to the target peer.
  Future<bool> sendClipboardText({
    required String targetHost,
    required int targetPort,
    required String targetPeerId,
    required String targetPeerName,
    String? targetPublicKeyHex,
    required String localPeerId,
    required String localDisplayName,
    String? explicitText,
  }) async {
    String textToSend = explicitText ?? '';
    if (textToSend.isEmpty) {
      final clipData = await Clipboard.getData(Clipboard.kTextPlain);
      textToSend = clipData?.text ?? '';
    }
    if (textToSend.trim().isEmpty) return false;

    final localPubHex = await cryptoService.getPublicKeyHex();
    if (targetPublicKeyHex != null &&
        targetPublicKeyHex.isNotEmpty &&
        !cryptoService.isPeerTrusted(targetPeerId,
            publicKeyHex: targetPublicKeyHex)) {
      await cryptoService.pairAndTrustPeer(
        peerId: targetPeerId,
        computerName: targetPeerName,
        remotePublicKeyHex: targetPublicKeyHex,
        hostIp: targetHost,
        signalingPort: targetPort,
      );
    }

    final challenge = cryptoService.generateChallengeNonce();
    final signature = await cryptoService.signChallenge(
      peerId: targetPeerId,
      challengeHex: challenge,
      publicKeyHex: targetPublicKeyHex,
    );
    final cipherHex = await cryptoService.encryptClipboardText(
      peerId: targetPeerId,
      text: textToSend,
      publicKeyHex: targetPublicKeyHex,
    );

    final client = HttpClient()
      ..connectionTimeout = const Duration(milliseconds: 3000);
    try {
      final uri = Uri.http('$targetHost:$targetPort', '/api/clipboard');
      final req = await client.postUrl(uri);
      req.headers.contentType = ContentType.json;
      req.add(utf8.encode(json.encode({
        'peerId': localPeerId,
        'peerName': localDisplayName,
        'publicKeyHex': localPubHex,
        'challengeHex': challenge,
        'signatureHex': signature,
        'cipherHex': cipherHex,
      })));
      final resp = await req.close().timeout(const Duration(seconds: 4));
      await resp.drain<void>();
      return resp.statusCode == HttpStatus.ok;
    } catch (_) {
      return false;
    } finally {
      client.close(force: true);
    }
  }

  /// Handles incoming HTTP requests on `/api/transfer/*` and `/api/clipboard`
  /// on both Android (`:8765`) and Desktop (`:8767`).
  Future<bool> handleHttpRequest(HttpRequest request) async {
    final path = request.uri.path;
    if (!path.startsWith('/api/transfer/') && path != '/api/clipboard') {
      return false;
    }

    if (request.method != 'POST') {
      request.response
        ..statusCode = HttpStatus.methodNotAllowed
        ..write('POST required');
      await request.response.close();
      return true;
    }

    if (path == '/api/clipboard') {
      await _handleIncomingClipboard(request);
      return true;
    } else if (path == '/api/transfer/start') {
      await _handleTransferStart(request);
      return true;
    } else if (path == '/api/transfer/chunk') {
      await _handleTransferChunk(request);
      return true;
    } else if (path == '/api/transfer/complete') {
      await _handleTransferComplete(request);
      return true;
    } else if (path == '/api/transfer/cancel') {
      await _handleTransferCancel(request);
      return true;
    }

    return false;
  }

  Future<void> _handleIncomingClipboard(HttpRequest request) async {
    try {
      final raw = await utf8.decoder.bind(request).join();
      final map = json.decode(raw) as Map<String, dynamic>;
      final peerId = map['peerId']?.toString() ?? '';
      final peerName = map['peerName']?.toString() ?? 'KoeStream Peer';
      final publicKeyHex = map['publicKeyHex']?.toString() ?? '';
      final challengeHex = map['challengeHex']?.toString() ?? '';
      final signatureHex = map['signatureHex']?.toString() ?? '';
      final cipherHex = map['cipherHex']?.toString() ?? '';

      if (!cryptoService.isPeerTrusted(peerId, publicKeyHex: publicKeyHex)) {
        request.response
          ..statusCode = HttpStatus.unauthorized
          ..write(json.encode({'error': 'untrusted_peer'}));
        await request.response.close();
        return;
      }

      final validSig = await cryptoService.verifyChallengeResponse(
        peerId: peerId,
        challengeHex: challengeHex,
        signatureHex: signatureHex,
        publicKeyHex: publicKeyHex,
        trackNonce: true,
      );
      if (!validSig) {
        request.response
          ..statusCode = HttpStatus.unauthorized
          ..write(json.encode({'error': 'invalid_signature'}));
        await request.response.close();
        return;
      }

      if (publicKeyHex.isNotEmpty) {
        final remoteIp = request.connectionInfo?.remoteAddress.address ?? '';
        await cryptoService.pairAndTrustPeer(
          peerId: peerId,
          computerName: peerName,
          remotePublicKeyHex: publicKeyHex,
          hostIp: remoteIp,
        );
      }

      final decryptedText = await cryptoService.decryptClipboardText(
        peerId: peerId,
        cipherHex: cipherHex,
        publicKeyHex: publicKeyHex,
      );

      if (!Platform.environment.containsKey('FLUTTER_TEST')) {
        try {
          await Clipboard.setData(ClipboardData(text: decryptedText));
        } catch (_) {}
      }

      if (!_clipboardController.isClosed) {
        _clipboardController.add(ClipboardReceivedNotice(
          peerId: peerId,
          peerName: peerName,
          text: decryptedText,
        ));
      }

      request.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.json
        ..write(json.encode({'status': 'ok'}));
      await request.response.close();
    } catch (e) {
      request.response
        ..statusCode = HttpStatus.badRequest
        ..write(json.encode({'error': e.toString()}));
      await request.response.close();
    }
  }

  Future<void> _handleTransferStart(HttpRequest request) async {
    try {
      final raw = await utf8.decoder.bind(request).join();
      final map = json.decode(raw) as Map<String, dynamic>;
      final transferId = map['transferId']?.toString() ?? '';
      final peerId = map['peerId']?.toString() ?? '';
      final peerName = map['peerName']?.toString() ?? 'KoeStream Peer';
      final publicKeyHex = map['publicKeyHex']?.toString() ?? '';
      final challengeHex = map['challengeHex']?.toString() ?? '';
      final signatureHex = map['signatureHex']?.toString() ?? '';
      final fileName = map['fileName']?.toString() ?? 'received_file';
      final relativePath = map['relativePath']?.toString() ?? fileName;
      final totalBytes = (map['totalBytes'] as num?)?.toInt() ?? 0;
      final sha256 = map['sha256']?.toString() ?? '';
      final fileIndex = (map['fileIndex'] as num?)?.toInt() ?? 1;
      final totalFilesCount = (map['totalFilesCount'] as num?)?.toInt() ?? 1;

      if (!cryptoService.isPeerTrusted(peerId, publicKeyHex: publicKeyHex)) {
        request.response
          ..statusCode = HttpStatus.unauthorized
          ..write(json.encode({'error': 'untrusted_peer'}));
        await request.response.close();
        return;
      }

      final validSig = await cryptoService.verifyChallengeResponse(
        peerId: peerId,
        challengeHex: challengeHex,
        signatureHex: signatureHex,
        publicKeyHex: publicKeyHex,
        trackNonce: true,
      );
      if (!validSig) {
        request.response
          ..statusCode = HttpStatus.unauthorized
          ..write(json.encode({'error': 'invalid_signature'}));
        await request.response.close();
        return;
      }

      if (publicKeyHex.isNotEmpty) {
        final remoteIp = request.connectionInfo?.remoteAddress.address ?? '';
        await cryptoService.pairAndTrustPeer(
          peerId: peerId,
          computerName: peerName,
          remotePublicKeyHex: publicKeyHex,
          hostIp: remoteIp,
        );
      }

      if (requireConfirmationBeforeReceiving &&
          fileIndex == 1 &&
          onConfirmIncomingTransfer != null) {
        final accepted = await onConfirmIncomingTransfer!(
          IncomingTransferRequest(
            transferId: transferId,
            peerId: peerId,
            peerName: peerName,
            fileName: fileName,
            totalBytes: totalBytes,
            totalFilesCount: totalFilesCount,
          ),
        );
        if (!accepted) {
          request.response
            ..statusCode = HttpStatus.forbidden
            ..write(json.encode({'error': 'rejected_by_user'}));
          await request.response.close();
          return;
        }
      }

      final dlDir = Directory(resolveDownloadsDirectoryPath());
      if (!dlDir.existsSync()) {
        dlDir.createSync(recursive: true);
      }
      final tempFile = File(
        '${dlDir.path}${Platform.pathSeparator}.koestream_$transferId.part',
      );
      final sink = tempFile.openWrite();

      _receivingContexts[transferId] = _ReceivingFileContext(
        transferId: transferId,
        peerId: peerId,
        peerName: peerName,
        publicKeyHex: publicKeyHex,
        fileName: fileName,
        relativePath: relativePath,
        totalBytes: totalBytes,
        expectedSha256: sha256,
        fileIndex: fileIndex,
        totalFilesCount: totalFilesCount,
        tempFile: tempFile,
        sink: sink,
        hashSink: cryptoService.newSha256Sink(),
      );

      activeTransfer.value = ActiveTransferProgress(
        transferId: transferId,
        direction: TransferDirection.receiving,
        peerName: peerName,
        currentFileName: fileName,
        relativePath: relativePath,
        currentFileIndex: fileIndex,
        totalFilesCount: totalFilesCount,
        transferredBytes: 0,
        totalBytes: totalBytes,
        speedBytesPerSec: 0,
        state: TransferState.inProgress,
      );

      request.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.json
        ..write(json.encode({'status': 'ready'}));
      await request.response.close();
    } catch (e) {
      request.response
        ..statusCode = HttpStatus.badRequest
        ..write(json.encode({'error': e.toString()}));
      await request.response.close();
    }
  }

  Future<void> _handleTransferChunk(HttpRequest request) async {
    final transferId = request.uri.queryParameters['transferId'] ?? '';
    final ctx = _receivingContexts[transferId];
    if (ctx == null || ctx.cancelled || _cancelledTransferIds.contains(transferId)) {
      request.response
        ..statusCode = HttpStatus.gone
        ..write('Transfer cancelled or unknown');
      await request.response.close();
      return;
    }

    try {
      final builder = BytesBuilder(copy: false);
      await for (final chunk in request) {
        builder.add(chunk);
      }
      final encryptedBytes = builder.toBytes();
      final clearChunk = await cryptoService.decryptGenericPayload(
        peerId: ctx.peerId,
        encryptedPayload: encryptedBytes,
        publicKeyHex: ctx.publicKeyHex,
      );

      ctx.sink.add(clearChunk);
      ctx.hashSink.add(clearChunk);
      ctx.receivedBytes += clearChunk.length;

      final elapsedMs =
          DateTime.now().difference(ctx.startedAt).inMilliseconds;
      final speed = elapsedMs > 0
          ? (ctx.receivedBytes * 1000.0) / elapsedMs
          : clearChunk.length.toDouble();

      activeTransfer.value = ActiveTransferProgress(
        transferId: transferId,
        direction: TransferDirection.receiving,
        peerName: ctx.peerName,
        currentFileName: ctx.fileName,
        relativePath: ctx.relativePath,
        currentFileIndex: ctx.fileIndex,
        totalFilesCount: ctx.totalFilesCount,
        transferredBytes: ctx.receivedBytes,
        totalBytes: ctx.totalBytes,
        speedBytesPerSec: speed,
        state: TransferState.inProgress,
      );

      request.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.json
        ..write(json.encode({'receivedBytes': ctx.receivedBytes}));
      await request.response.close();
    } catch (e) {
      request.response
        ..statusCode = HttpStatus.badRequest
        ..write(json.encode({'error': e.toString()}));
      await request.response.close();
    }
  }

  Future<void> _handleTransferComplete(HttpRequest request) async {
    try {
      final raw = await utf8.decoder.bind(request).join();
      final map = json.decode(raw) as Map<String, dynamic>;
      final transferId = map['transferId']?.toString() ?? '';
      final ctx = _receivingContexts.remove(transferId);
      if (ctx == null) {
        request.response
          ..statusCode = HttpStatus.notFound
          ..write(json.encode({'error': 'unknown_transfer'}));
        await request.response.close();
        return;
      }

      await ctx.sink.flush();
      await ctx.sink.close();

      ctx.hashSink.close();
      final hashResult = await ctx.hashSink.hash();
      final actualSha256 = CryptoPairingService.bytesToHex(hashResult.bytes);
      if (ctx.expectedSha256.isNotEmpty &&
          actualSha256.toLowerCase() != ctx.expectedSha256.toLowerCase()) {
        try {
          if (await ctx.tempFile.exists()) await ctx.tempFile.delete();
        } catch (_) {}
        activeTransfer.value = null;
        request.response
          ..statusCode = HttpStatus.badRequest
          ..write(json.encode({'error': 'sha256_mismatch'}));
        await request.response.close();
        return;
      }

      final dlDir = Directory(resolveDownloadsDirectoryPath());
      final finalFile = resolveUniqueDestinationFile(dlDir, ctx.relativePath);
      try {
        await ctx.tempFile.rename(finalFile.path);
      } catch (_) {
        await ctx.tempFile.copy(finalFile.path);
        try {
          if (await ctx.tempFile.exists()) await ctx.tempFile.delete();
        } catch (_) {}
      }

      if (!kIsWeb &&
          Platform.isAndroid &&
          !Platform.environment.containsKey('FLUTTER_TEST')) {
        try {
          await _nativeChannel.invokeMethod('scanFileInMediaStore', {
            'path': finalFile.path,
          });
        } catch (_) {}
      }

      // Clear active progress once the last file in the batch finishes
      if (ctx.fileIndex >= ctx.totalFilesCount) {
        activeTransfer.value = null;
        if (!_completionController.isClosed) {
          _completionController.add(TransferCompletionNotice(
            peerName: ctx.peerName,
            direction: TransferDirection.receiving,
            filesCount: ctx.totalFilesCount,
            primaryFileName: finalFile.uri.pathSegments.isNotEmpty
                ? finalFile.uri.pathSegments.last
                : ctx.fileName,
            destinationDirectory: dlDir.path,
            lastSavedFilePath: finalFile.path,
          ));
        }
      }

      request.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.json
        ..write(json.encode({
          'status': 'completed',
          'savedPath': finalFile.path,
        }));
      await request.response.close();
    } catch (e) {
      activeTransfer.value = null;
      request.response
        ..statusCode = HttpStatus.badRequest
        ..write(json.encode({'error': e.toString()}));
      await request.response.close();
    }
  }

  Future<void> _handleTransferCancel(HttpRequest request) async {
    try {
      final raw = await utf8.decoder.bind(request).join();
      final map = json.decode(raw) as Map<String, dynamic>;
      final transferId = map['transferId']?.toString() ?? '';
      _cancelledTransferIds.add(transferId);
      final ctx = _receivingContexts.remove(transferId);
      if (ctx != null) {
        ctx.cancelled = true;
        try {
          await ctx.sink.close();
        } catch (_) {}
        try {
          ctx.hashSink.close();
        } catch (_) {}
        try {
          if (await ctx.tempFile.exists()) await ctx.tempFile.delete();
        } catch (_) {}
      }
      if (activeTransfer.value?.transferId == transferId) {
        activeTransfer.value = null;
      }
      request.response
        ..statusCode = HttpStatus.ok
        ..write(json.encode({'status': 'cancelled'}));
      await request.response.close();
    } catch (_) {
      request.response.statusCode = HttpStatus.ok;
      await request.response.close();
    }
  }

  /// Opens the native system file picker for selecting one or multiple files.
  Future<List<String>> pickFilesNative() async {
    if (Platform.environment.containsKey('FLUTTER_TEST')) return const [];
    try {
      if (!kIsWeb && Platform.isAndroid) {
        final res =
            await _nativeChannel.invokeMethod<List<dynamic>>('pickFiles');
        if (res == null) return const [];
        return res
            .map((e) => e.toString().trim())
            .where((s) => s.isNotEmpty)
            .toList();
      } else if (!kIsWeb && Platform.isWindows) {
        final script = r'''
Add-Type -AssemblyName System.Windows.Forms
$dlg = New-Object System.Windows.Forms.OpenFileDialog
$dlg.Multiselect = $true
$dlg.Title = "KoeStream - Seleccionar archivos para enviar"
if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
  $dlg.FileNames | ForEach-Object { Write-Output $_ }
}
''';
        final proc = await Process.run(
          'powershell',
          ['-NoProfile', '-STA', '-Command', script],
        );
        if (proc.exitCode == 0) {
          return proc.stdout
              .toString()
              .split(RegExp(r'\r?\n'))
              .map((s) => s.trim())
              .where((s) => s.isNotEmpty)
              .toList();
        }
      } else if (!kIsWeb && Platform.isLinux) {
        final proc = await Process.run(
          'zenity',
          ['--file-selection', '--multiple', '--separator=\n'],
        );
        if (proc.exitCode == 0) {
          return proc.stdout
              .toString()
              .split(RegExp(r'\r?\n'))
              .map((s) => s.trim())
              .where((s) => s.isNotEmpty)
              .toList();
        }
      }
    } catch (_) {}
    return const [];
  }

  /// Opens the native system folder picker for selecting a complete directory.
  Future<String?> pickDirectoryNative() async {
    if (Platform.environment.containsKey('FLUTTER_TEST')) return null;
    try {
      if (!kIsWeb && Platform.isAndroid) {
        final res =
            await _nativeChannel.invokeMethod<String>('pickDirectory');
        if (res != null && res.trim().isNotEmpty) return res.trim();
      } else if (!kIsWeb && Platform.isWindows) {
        final script = r'''
Add-Type -AssemblyName System.Windows.Forms
$dlg = New-Object System.Windows.Forms.FolderBrowserDialog
$dlg.Description = "KoeStream - Seleccionar carpeta"
$dlg.ShowNewFolderButton = $true
if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
  Write-Output $dlg.SelectedPath
}
''';
        final proc = await Process.run(
          'powershell',
          ['-NoProfile', '-STA', '-Command', script],
        );
        if (proc.exitCode == 0) {
          final out = proc.stdout.toString().trim();
          if (out.isNotEmpty) return out;
        }
      } else if (!kIsWeb && Platform.isLinux) {
        final proc = await Process.run(
          'zenity',
          ['--file-selection', '--directory'],
        );
        if (proc.exitCode == 0) {
          final out = proc.stdout.toString().trim();
          if (out.isNotEmpty) return out;
        }
      }
    } catch (_) {}
    return null;
  }

  /// Opens the system's Downloads directory in Windows Explorer, Linux File Manager, or Android Files.
  Future<void> openDownloadsFolder({String? highlightFilePath}) async {
    if (Platform.environment.containsKey('FLUTTER_TEST')) return;
    final dirPath = resolveDownloadsDirectoryPath();
    try {
      if (!kIsWeb && Platform.isAndroid) {
        await _nativeChannel.invokeMethod('openDownloadsFolder', {
          'path': highlightFilePath ?? dirPath,
        });
      } else if (!kIsWeb && Platform.isWindows) {
        if (highlightFilePath != null && File(highlightFilePath).existsSync()) {
          await Process.run('explorer.exe', ['/select,', highlightFilePath]);
        } else {
          await Process.run('explorer.exe', [dirPath]);
        }
      } else if (!kIsWeb && Platform.isLinux) {
        await Process.run('xdg-open', [dirPath]);
      }
    } catch (_) {}
  }

  _GetDroppedPtrDart? _getDroppedPtrFn;
  _GetDroppedLenDart? _getDroppedLenFn;
  _ClearDroppedDart? _clearDroppedFn;
  bool _dropFfiChecked = false;

  /// Polls native Win32 `WM_DROPFILES` queue (`koestream_get_dropped_files_ptr`)
  /// for files/folders dragged and dropped onto the Windows application window.
  List<String> consumeWindowsDroppedFiles() {
    if (kIsWeb ||
        !Platform.isWindows ||
        Platform.environment.containsKey('FLUTTER_TEST')) {
      return const [];
    }
    if (!_dropFfiChecked) {
      _dropFfiChecked = true;
      try {
        final exe = DynamicLibrary.executable();
        _getDroppedPtrFn =
            exe.lookupFunction<_GetDroppedPtrC, _GetDroppedPtrDart>(
          'koestream_get_dropped_files_ptr',
        );
        _getDroppedLenFn =
            exe.lookupFunction<_GetDroppedLenC, _GetDroppedLenDart>(
          'koestream_get_dropped_files_len',
        );
        _clearDroppedFn =
            exe.lookupFunction<_ClearDroppedC, _ClearDroppedDart>(
          'koestream_clear_dropped_files',
        );
      } catch (_) {
        _getDroppedPtrFn = null;
        _getDroppedLenFn = null;
        _clearDroppedFn = null;
      }
    }
    if (_getDroppedPtrFn == null ||
        _getDroppedLenFn == null ||
        _clearDroppedFn == null) {
      return const [];
    }
    try {
      final len = _getDroppedLenFn!();
      if (len <= 0) return const [];
      final ptr = _getDroppedPtrFn!();
      if (ptr == nullptr) return const [];
      final bytes = Uint8List.fromList(ptr.asTypedList(len));
      _clearDroppedFn!();
      final decoded = utf8.decode(bytes, allowMalformed: true);
      return decoded
          .split(RegExp(r'\r?\n'))
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  /// Consumes files or text shared from Android's native Share Sheet (`ACTION_SEND`).
  Future<({List<String> files, String text})> consumeAndroidSharedItems() async {
    if (kIsWeb || !Platform.isAndroid || Platform.environment.containsKey('FLUTTER_TEST')) {
      return (files: const <String>[], text: '');
    }
    try {
      final res =
          await _nativeChannel.invokeMethod<Map<dynamic, dynamic>>('consumeSharedItems');
      if (res == null) return (files: const <String>[], text: '');
      final filesList = (res['files'] as List<dynamic>?)
              ?.map((e) => e.toString().trim())
              .where((s) => s.isNotEmpty)
              .toList() ??
          const <String>[];
      final text = res['text']?.toString() ?? '';
      return (files: filesList, text: text);
    } catch (_) {
      return (files: const <String>[], text: '');
    }
  }

  void dispose() {
    activeTransfer.dispose();
    _completionController.close();
    _clipboardController.close();
  }
}

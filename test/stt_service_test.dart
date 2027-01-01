import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:koestream/core/stt/desktop_text_injector.dart';
import 'package:koestream/core/stt/dictation_controller.dart';
import 'package:koestream/core/stt/stt_catalog.dart';
import 'package:koestream/core/stt/stt_downloader.dart';
import 'package:koestream/core/updater/sha256_hasher.dart';
import 'fake_backend.dart';

class _FakeTextInjector implements DesktopTextInjector {
  bool foreground = false;
  int hotkeyPresses = 0;
  bool registered = false;
  int? lastModifiers;
  int? lastVk;
  final List<String> injectedTexts = [];

  @override
  bool get supportsGlobalHotkey => true;

  @override
  bool registerGlobalHotkey({int modifiers = 0x0003, int vk = 0x44}) {
    registered = true;
    lastModifiers = modifiers;
    lastVk = vk;
    return true;
  }

  @override
  void unregisterGlobalHotkey() {
    registered = false;
  }

  @override
  int takeHotkeyPresses() {
    final p = hotkeyPresses;
    hotkeyPresses = 0;
    return p;
  }

  @override
  bool isAppForeground() => foreground;

  @override
  Future<bool> injectText(String text) async {
    injectedTexts.add(text);
    return true;
  }
}

void main() {
  test('kSttModelCatalog contains verified MIT ES and EN lightweight models', () {
    final ids = kSttModelCatalog.map((m) => m.id).toSet();
    expect(ids, containsAll(['moonshine-tiny-es', 'moonshine-tiny-en']));
    final hex64 = RegExp(r'^[0-9a-f]{64}$');
    for (final model in kSttModelCatalog) {
      expect(model.engineKind, 'moonshine_streaming');
      expect(model.license, 'MIT');
      expect(model.files, isNotEmpty);
      for (final f in model.files) {
        expect(f.url.startsWith('https://'), isTrue);
        expect(hex64.hasMatch(f.sha256), isTrue);
        expect(f.sizeBytes, greaterThan(0));
      }
    }
    expect(hex64.hasMatch(kSttRuntimeWindowsX64.archiveSha256), isTrue);
    expect(hex64.hasMatch(kSttRuntimeLinuxX64.archiveSha256), isTrue);
  });

  test('SttDownloader verifies SHA-256, skips valid files, and deletes on mismatch', () async {
    final tempDir = await Directory.systemTemp.createTemp('koestream_stt_dl_');
    addTearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    final payloadA = utf8.encode('hello-model-a');
    final hashA = computeBytesSha256(payloadA);
    var hitsA = 0;

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((req) {
      if (req.uri.path == '/a.bin') {
        hitsA++;
        req.response.statusCode = 200;
        req.response.add(payloadA);
      } else if (req.uri.path == '/bad.bin') {
        req.response.statusCode = 200;
        req.response.add(utf8.encode('corrupted-data'));
      } else {
        req.response.statusCode = 404;
      }
      req.response.close();
    });

    final baseUrl = 'http://127.0.0.1:${server.port}';
    const downloader = SttDownloader();

    final validModel = SttModelDescriptor(
      id: 'test-valid',
      engineKind: 'moonshine_streaming',
      displayName: 'Test Valid',
      languages: const ['en'],
      totalSizeBytes: payloadA.length,
      license: 'MIT',
      files: [
        SttFileArtifact(
          filename: 'a.bin',
          url: '$baseUrl/a.bin',
          sizeBytes: payloadA.length,
          sha256: hashA,
        ),
      ],
    );

    final dir = await downloader.downloadModel(tempDir, validModel);
    expect(await File('${dir.path}${Platform.pathSeparator}a.bin').exists(), isTrue);
    expect(downloader.isModelInstalled(tempDir, validModel), isTrue);
    expect(hitsA, 1);

    // Calling again skips already-verified file.
    await downloader.downloadModel(tempDir, validModel);
    expect(hitsA, 1);

    // Delete removes model cleanly.
    await downloader.deleteModel(tempDir, validModel);
    expect(downloader.isModelInstalled(tempDir, validModel), isFalse);

    // SHA-256 mismatch throws and deletes .part file.
    final badModel = SttModelDescriptor(
      id: 'test-bad',
      engineKind: 'moonshine_streaming',
      displayName: 'Test Bad',
      languages: const ['en'],
      totalSizeBytes: 14,
      license: 'MIT',
      files: [
        SttFileArtifact(
          filename: 'bad.bin',
          url: '$baseUrl/bad.bin',
          sizeBytes: 14,
          sha256: '0' * 64,
        ),
      ],
    );

    await expectLater(
      downloader.downloadModel(tempDir, badModel),
      throwsA(isA<SttDownloadException>().having((e) => e.code, 'code', 'sha256_mismatch')),
    );
    final badDir = downloader.modelDir(tempDir, badModel);
    expect(await File('${badDir.path}${Platform.pathSeparator}bad.bin').exists(), isFalse);
    expect(await File('${badDir.path}${Platform.pathSeparator}bad.bin.part').exists(), isFalse);
  });

  test('DictationController transcribes, auto-types only when backgrounded, and handles errors', () async {
    final tempDir = await Directory.systemTemp.createTemp('koestream_stt_ctrl_');
    addTearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    const downloader = SttDownloader();
    final esModel = findSttModel('moonshine-tiny-es');
    // Seed fake runtime + model files on disk so controller treats pack as installed.
    final rtFile = File(downloader.runtimeLibraryPath(tempDir));
    await rtFile.parent.create(recursive: true);
    await rtFile.writeAsBytes(const [1, 2, 3]);
    final mDir = downloader.modelDir(tempDir, esModel);
    await mDir.create(recursive: true);
    for (final f in esModel.files) {
      await File('${mDir.path}${Platform.pathSeparator}${f.filename}')
          .writeAsBytes(const [1, 2, 3]);
    }

    final backend = FakeKoeStreamBackend();
    final injector = _FakeTextInjector();
    final controller = DictationController(
      backend: backend,
      downloader: downloader,
      injector: injector,
      storageRootOverride: tempDir,
    );
    addTearDown(() {
      controller.dispose();
      backend.dispose();
    });

    await controller.initialize();
    expect(controller.isSelectedModelInstalled, isTrue);
    expect(controller.state, DictationState.ready);
    expect(injector.registered, isTrue);

    await controller.startListening();
    expect(controller.isListening, isTrue);

    // Backgrounded: should inject text into active window.
    injector.foreground = false;
    backend.sttTranscriptQueue.add('Hola mundo');
    await controller.pollTranscripts();
    expect(controller.fullTranscript, 'Hola mundo');
    expect(injector.injectedTexts, ['Hola mundo ']);

    // Foregrounded: should append to panel without injecting.
    injector.foreground = true;
    backend.sttTranscriptQueue.add('Segunda frase');
    await controller.pollTranscripts();
    expect(controller.fullTranscript, 'Hola mundo Segunda frase');
    expect(injector.injectedTexts, ['Hola mundo ']);

    // Global hotkey toggles listening off.
    injector.hotkeyPresses = 1;
    await controller.pollGlobalHotkey();
    expect(controller.isListening, isFalse);

    // Custom hotkey binding re-registers with updated Win32 modifiers and VK.
    controller.updateHotkeyBinding(modifiers: 0x0006, vk: 0x48); // Ctrl+Shift+H
    expect(injector.lastModifiers, 0x0006);
    expect(injector.lastVk, 0x48);

    // Error propagation.
    backend.sttLastError = 'boom';
    await controller.pollTranscripts();
    expect(controller.errorCode, 'inference_failed');
    expect(controller.errorDetail, 'boom');
  });
}

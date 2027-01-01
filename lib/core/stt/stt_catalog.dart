import 'dart:io';

/// Single downloadable file verified by exact SHA-256 digest.
class SttFileArtifact {
  final String filename;
  final String url;
  final int sizeBytes;
  final String sha256;

  const SttFileArtifact({
    required this.filename,
    required this.url,
    required this.sizeBytes,
    required this.sha256,
  });
}

/// Platform-specific ONNX Runtime dynamic library archive downloaded on demand.
class SttRuntimePackage {
  final String version;
  final String archiveFilename;
  final String url;
  final int archiveSizeBytes;
  final String archiveSha256;
  final String archiveEntryPath;
  final String targetLibraryFilename;
  final bool isTarGz;

  const SttRuntimePackage({
    required this.version,
    required this.archiveFilename,
    required this.url,
    required this.archiveSizeBytes,
    required this.archiveSha256,
    required this.archiveEntryPath,
    required this.targetLibraryFilename,
    required this.isTarGz,
  });
}

/// Declarative descriptor for an optional offline STT model pack.
/// Adding new engines (e.g. Parakeet TDT v3, Whisper, SenseVoice) only requires
/// registering a new `LocalSttEngine` in Rust and adding an entry to [kSttModelCatalog].
class SttModelDescriptor {
  final String id;
  final String engineKind;
  final String displayName;
  final List<String> languages;
  final int totalSizeBytes;
  final String license;
  final List<SttFileArtifact> files;

  const SttModelDescriptor({
    required this.id,
    required this.engineKind,
    required this.displayName,
    required this.languages,
    required this.totalSizeBytes,
    required this.license,
    required this.files,
  });

  int get sizeMb => (totalSizeBytes / (1024 * 1024)).round();
}

const SttRuntimePackage kSttRuntimeWindowsX64 = SttRuntimePackage(
  version: '1.24.4',
  archiveFilename: 'onnxruntime-win-x64-1.24.4.zip',
  url:
      'https://github.com/microsoft/onnxruntime/releases/download/v1.24.4/onnxruntime-win-x64-1.24.4.zip',
  archiveSizeBytes: 74437406,
  archiveSha256:
      'd2319fddfb6ea4db99ccc4b60c85c517bcd855721f5daa6a06d40d7cb2ee2357',
  archiveEntryPath: 'onnxruntime-win-x64-1.24.4/lib/onnxruntime.dll',
  targetLibraryFilename: 'onnxruntime.dll',
  isTarGz: false,
);

const SttRuntimePackage kSttRuntimeLinuxX64 = SttRuntimePackage(
  version: '1.24.4',
  archiveFilename: 'onnxruntime-linux-x64-1.24.4.tgz',
  url:
      'https://github.com/microsoft/onnxruntime/releases/download/v1.24.4/onnxruntime-linux-x64-1.24.4.tgz',
  archiveSizeBytes: 8157800,
  archiveSha256:
      '3a211fbea252c1e66290658f1b735b772056149f28321e71c308942cdb54b747',
  archiveEntryPath: 'onnxruntime-linux-x64-1.24.4/lib/libonnxruntime.so.1.24.4',
  targetLibraryFilename: 'libonnxruntime.so',
  isTarGz: true,
);

/// Returns the ONNX Runtime package matching the current desktop OS, or null.
SttRuntimePackage? currentSttRuntimePackage() {
  if (Platform.isWindows) return kSttRuntimeWindowsX64;
  if (Platform.isLinux) return kSttRuntimeLinuxX64;
  return null;
}

/// Curated lightweight offline model catalog for KoeStream v1.1.0.
const List<SttModelDescriptor> kSttModelCatalog = [
  SttModelDescriptor(
    id: 'moonshine-tiny-es',
    engineKind: 'moonshine_streaming',
    displayName: 'Español (Tiny)',
    languages: ['es'],
    totalSizeBytes: 50670999,
    license: 'MIT',
    files: [
      SttFileArtifact(
        filename: 'frontend.onnx',
        url:
            'https://huggingface.co/Masterx/moonshine-streaming-tiny-es-ONNX/resolve/main/frontend.onnx',
        sizeBytes: 8307058,
        sha256:
            '7c4841836f757f9fb599aa3883e280412b8da369ceb4f6eb8f339c438fdf4352',
      ),
      SttFileArtifact(
        filename: 'encoder_int8.onnx',
        url:
            'https://huggingface.co/Masterx/moonshine-streaming-tiny-es-ONNX/resolve/main/encoder_int8.onnx',
        sizeBytes: 7937712,
        sha256:
            '2704f7f16da468185770a3b597f4c1160e10b0ec99012aaae7efdb1798a7d22c',
      ),
      SttFileArtifact(
        filename: 'adapter_int8.onnx',
        url:
            'https://huggingface.co/Masterx/moonshine-streaming-tiny-es-ONNX/resolve/main/adapter_int8.onnx',
        sizeBytes: 5249620,
        sha256:
            '4452db64e64a3f40fd57d82733a972b677dbeaccc20ca57a7df56957d1c6efbe',
      ),
      SttFileArtifact(
        filename: 'cross_kv_int8.onnx',
        url:
            'https://huggingface.co/Masterx/moonshine-streaming-tiny-es-ONNX/resolve/main/cross_kv_int8.onnx',
        sizeBytes: 1283179,
        sha256:
            '31d060c8959fce3d4c5f052ac3594e57c172869eb1175d6abeb93d5298f78ea2',
      ),
      SttFileArtifact(
        filename: 'decoder_kv_int8.onnx',
        url:
            'https://huggingface.co/Masterx/moonshine-streaming-tiny-es-ONNX/resolve/main/decoder_kv_int8.onnx',
        sizeBytes: 27416345,
        sha256:
            '1f29a09e63982fe3f730db0a29c24b18428e9b58efacb3df90c6bf061c85ece6',
      ),
      SttFileArtifact(
        filename: 'streaming_config.json',
        url:
            'https://huggingface.co/Masterx/moonshine-streaming-tiny-es-ONNX/resolve/main/streaming_config.json',
        sizeBytes: 841,
        sha256:
            '804fd1482de8f454c7a4ff52d0546bf01e664f29a7e1865f4b33ba1bd98cf668',
      ),
      SttFileArtifact(
        filename: 'tokenizer.json',
        url:
            'https://huggingface.co/Masterx/moonshine-streaming-tiny-es-ONNX/resolve/main/tokenizer.json',
        sizeBytes: 476245,
        sha256:
            'e8dae7af9c2b6e5a1f413819db1eb70837ff4cf53b5a482a37f2ffc608b8b977',
      ),
    ],
  ),
  SttModelDescriptor(
    id: 'moonshine-tiny-en',
    engineKind: 'moonshine_streaming',
    displayName: 'English (Tiny)',
    languages: ['en'],
    totalSizeBytes: 51441771,
    license: 'MIT',
    files: [
      SttFileArtifact(
        filename: 'frontend.ort',
        url:
            'https://huggingface.co/moonshine-ai/moonshine-voice-assets/resolve/main/model/tiny-streaming-en/quantized_26_07_30/frontend.ort',
        sizeBytes: 8324920,
        sha256:
            '271a563251f11e6311949530f8025ed4d345c5d69d4ac1efa74093779927d636',
      ),
      SttFileArtifact(
        filename: 'encoder.ort',
        url:
            'https://huggingface.co/moonshine-ai/moonshine-voice-assets/resolve/main/model/tiny-streaming-en/quantized_26_07_30/encoder.ort',
        sizeBytes: 7675440,
        sha256:
            'a8414e1a5dedf9f2093d7680601dd8a9b0433e7020260eafe0e370ead91134ca',
      ),
      SttFileArtifact(
        filename: 'adapter.ort',
        url:
            'https://huggingface.co/moonshine-ai/moonshine-voice-assets/resolve/main/model/tiny-streaming-en/quantized_26_07_30/adapter.ort',
        sizeBytes: 1319664,
        sha256:
            '22ecc949e146c49667fda28d102d4e30749a107dc88a396292aa8f277ef1347c',
      ),
      SttFileArtifact(
        filename: 'cross_kv.ort',
        url:
            'https://huggingface.co/moonshine-ai/moonshine-voice-assets/resolve/main/model/tiny-streaming-en/quantized_26_07_30/cross_kv.ort',
        sizeBytes: 1287544,
        sha256:
            '143a36667b8d05fd9d04e8c337b7ee121f37ef299aea6b3d82bdb3d3401950b4',
      ),
      SttFileArtifact(
        filename: 'decoder_kv.ort',
        url:
            'https://huggingface.co/moonshine-ai/moonshine-voice-assets/resolve/main/model/tiny-streaming-en/quantized_26_07_30/decoder_kv.ort',
        sizeBytes: 32583720,
        sha256:
            '8852553f312adb6c9aa4d17418015049b30f412209ee569d336548c0044627de',
      ),
      SttFileArtifact(
        filename: 'streaming_config.json',
        url:
            'https://huggingface.co/moonshine-ai/moonshine-voice-assets/resolve/main/model/tiny-streaming-en/quantized_26_07_30/streaming_config.json',
        sizeBytes: 509,
        sha256:
            '74fe5ddebd63b17caf59e8a3b18c17547ff7bce1642050edbb1c3962674f8950',
      ),
      SttFileArtifact(
        filename: 'tokenizer.bin',
        url:
            'https://huggingface.co/moonshine-ai/moonshine-voice-assets/resolve/main/model/tiny-streaming-en/quantized_26_07_30/tokenizer.bin',
        sizeBytes: 249974,
        sha256:
            '6884b35fd6377d4c4d32336a0bc152f36b64d1e45b6503683cdc238250a8472d',
      ),
    ],
  ),
];

/// Looks up a model descriptor by ID, falling back to the first catalog entry.
SttModelDescriptor findSttModel(String id) {
  for (final m in kSttModelCatalog) {
    if (m.id == id) return m;
  }
  return kSttModelCatalog.first;
}

/// Resolves the per-user desktop directory for ONNX Runtime and downloaded STT models.
Directory sttStorageRootDir() {
  if (Platform.isWindows) {
    final appData = Platform.environment['APPDATA'];
    if (appData != null && appData.isNotEmpty) {
      return Directory('$appData\\KoeStream\\stt');
    }
  }
  final home = Platform.environment['HOME'];
  if (home != null && home.isNotEmpty) {
    return Directory('$home/.local/share/koestream/stt');
  }
  return Directory('${Directory.systemTemp.path}${Platform.pathSeparator}koestream_stt');
}

import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:koestream/core/updater/sha256_hasher.dart';
import 'package:koestream/core/updater/update_controller.dart';
import 'package:koestream/core/updater/update_service.dart';

void main() {
  test('computeBytesSha256 matches FIPS 180-4 test vectors', () {
    expect(
      computeBytesSha256(const []),
      'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
    );
    expect(
      computeBytesSha256(utf8.encode('abc')),
      'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
    );
    expect(
      computeBytesSha256(
        utf8.encode('abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq'),
      ),
      '248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1',
    );
    expect(
      constantTimeHexEquals(
        'BA7816BF8F01CFEA414140DE5DAE2223B00361A396177A9CB410FF61F20015AD',
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      ),
      isTrue,
    );
    expect(constantTimeHexEquals('abcd', 'abce'), isFalse);
  });

  test('compareSemVer and isNewerVersion handle prefixes and build suffixes', () {
    expect(compareSemVer('v1.1.0', '1.0.1+2'), greaterThan(0));
    expect(compareSemVer('1.0.1', 'v1.0.1+5'), equals(0));
    expect(compareSemVer('1.0.0', '1.0.1'), lessThan(0));
    expect(isNewerVersion('v1.2.0', '1.1.9'), isTrue);
    expect(isNewerVersion('v1.0.1', '1.0.1'), isFalse);
  });

  test('parseSha256Sums parses GNU coreutils binary/text formats', () {
    const sample = '''
# Comment line
ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad  dist_release/koestream-windows-x64-setup.exe
BA7816BF8F01CFEA414140DE5DAE2223B00361A396177A9CB410FF61F20015AD *koestream-android.apk
invalid line
''';
    final parsed = parseSha256Sums(sample);
    expect(
      parsed['koestream-windows-x64-setup.exe'],
      'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
    );
    expect(
      parsed['koestream-android.apk'],
      'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
    );
    expect(parsed.length, 2);
  });

  test('detectWindowsPortableInstall distinguishes installed vs portable folders', () {
    final temp = Directory.systemTemp.createTempSync('koestream_portable_test_');
    addTearDown(() => temp.deleteSync(recursive: true));
    final exe = File('${temp.path}${Platform.pathSeparator}koestream.exe')
      ..writeAsBytesSync([0]);
    expect(detectWindowsPortableInstall(exe.path), isTrue);

    File('${temp.path}${Platform.pathSeparator}unins000.exe')
        .writeAsBytesSync([0]);
    expect(detectWindowsPortableInstall(exe.path), isFalse);
  });

  test('UpdateController throttles automatic checks to once every 24 hours', () {
    final now = DateTime.utc(2027, 1, 2, 12, 0, 0);
    expect(
      UpdateController.shouldPerformAutoCheck(
        enabled: false,
        lastCheckAt: null,
        now: now,
      ),
      isFalse,
    );
    expect(
      UpdateController.shouldPerformAutoCheck(
        enabled: true,
        lastCheckAt: null,
        now: now,
      ),
      isTrue,
    );
    expect(
      UpdateController.shouldPerformAutoCheck(
        enabled: true,
        lastCheckAt: now.subtract(const Duration(hours: 12)),
        now: now,
      ),
      isFalse,
    );
    expect(
      UpdateController.shouldPerformAutoCheck(
        enabled: true,
        lastCheckAt: now.subtract(const Duration(hours: 24, seconds: 1)),
        now: now,
      ),
      isTrue,
    );
  });

  test('UpdateService verifies SHA-256 on download and deletes tampered files', () async {
    final payload = utf8.encode('koestream-binary-payload-v1.1.0');
    final goodHash = computeBytesSha256(payload);
    final badHash = '0' * 64;
    var serveGoodHash = true;

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final baseUrl = 'http://127.0.0.1:${server.port}';

    server.listen((req) {
      if (req.uri.path == '/latest') {
        req.response
          ..statusCode = 200
          ..headers.contentType = ContentType.json
          ..write(json.encode({
            'tag_name': 'v1.1.0',
            'html_url': '$baseUrl/release',
            'assets': [
              {
                'name': 'koestream-android.apk',
                'browser_download_url': '$baseUrl/koestream-android.apk',
              },
              {
                'name': 'SHA256SUMS.txt',
                'browser_download_url': '$baseUrl/SHA256SUMS.txt',
              },
            ],
          }));
      } else if (req.uri.path == '/SHA256SUMS.txt') {
        req.response
          ..statusCode = 200
          ..write('${serveGoodHash ? goodHash : badHash}  koestream-android.apk\n');
      } else if (req.uri.path == '/koestream-android.apk') {
        req.response
          ..statusCode = 200
          ..add(payload);
      } else {
        req.response.statusCode = 404;
      }
      req.response.close();
    });

    final service = UpdateService(latestReleaseApiUrl: '$baseUrl/latest');
    final info = await service.checkForUpdate(
      currentVersion: '1.0.1',
      targetPlatform: 'android',
    );
    expect(info, isNotNull);
    expect(info!.version, '1.1.0');

    final tempDir = Directory.systemTemp.createTempSync('koestream_upd_dl_');
    addTearDown(() => tempDir.deleteSync(recursive: true));

    // 1. Good checksum succeeds
    final okFile = await service.downloadAndVerifyUpdate(
      info,
      destinationDir: tempDir,
    );
    expect(await okFile.exists(), isTrue);
    expect(await computeFileSha256(okFile), goodHash);

    // 2. Bad checksum fails and deletes corrupt .part file
    serveGoodHash = false;
    final badDir = Directory.systemTemp.createTempSync('koestream_upd_bad_');
    addTearDown(() => badDir.deleteSync(recursive: true));
    await expectLater(
      service.downloadAndVerifyUpdate(info, destinationDir: badDir),
      throwsA(
        isA<UpdateException>().having((e) => e.code, 'code', 'sha256_mismatch'),
      ),
    );
    expect(badDir.listSync(), isEmpty);
  });
}

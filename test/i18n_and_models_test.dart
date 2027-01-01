import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:koestream/core/bridge/koestream_client.dart';
import 'package:koestream/core/i18n/app_localizations.dart';

void main() {
  test('English and Spanish locale dictionaries have identical keys', () {
    final enMap = json.decode(
      File('lib/core/i18n/locales/en.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    final esMap = json.decode(
      File('lib/core/i18n/locales/es.json').readAsStringSync(),
    ) as Map<String, dynamic>;

    expect(enMap.keys.toSet(), equals(esMap.keys.toSet()));
    final en = AppLocalizations.fromMap(const Locale('en'), enMap);
    final es = AppLocalizations.fromMap(const Locale('es'), esMap);
    expect(en.tr('server_start'), 'Start Server');
    expect(es.tr('server_start'), 'Abrir Servidor');
    expect(en.tr('security_mode_pqc'), 'Zero-Trust PQC');
  });

  test('StreamConfigHelpers URI matrix matches Rust koestream-transport', () {
    var cfg = StreamConfigHelpers.defaultConfig(
      protocol: FfiStreamingProtocol.webRtc,
      securityMode: FfiSecurityMode.open,
    );
    expect(
      StreamConfigHelpers.buildActiveUri(cfg, '192.168.1.50'),
      'http://192.168.1.50:8768/whep',
    );

    cfg = StreamConfigHelpers.copyWith(
      cfg,
      securityMode: FfiSecurityMode.zeroTrustPqc,
    );
    expect(
      StreamConfigHelpers.buildActiveUri(cfg, '192.168.1.50'),
      'koestream+webrtc://192.168.1.50:8765',
    );

    cfg = StreamConfigHelpers.copyWith(
      cfg,
      protocol: FfiStreamingProtocol.rtsp,
      securityMode: FfiSecurityMode.open,
    );
    expect(
      StreamConfigHelpers.buildActiveUri(cfg, '192.168.1.50'),
      'rtsp://192.168.1.50:8554/live',
    );

    cfg = StreamConfigHelpers.copyWith(cfg, audioOnly: true);
    expect(
      StreamConfigHelpers.buildActiveUri(cfg, '192.168.1.50'),
      'rtsp://192.168.1.50:8554/audio',
    );

    cfg = StreamConfigHelpers.copyWith(
      cfg,
      audioOnly: false,
      securityMode: FfiSecurityMode.zeroTrustPqc,
    );
    expect(
      StreamConfigHelpers.buildActiveUri(cfg, '192.168.1.50'),
      'rtsps://192.168.1.50:8554/live',
    );

    cfg = StreamConfigHelpers.copyWith(
      cfg,
      protocol: FfiStreamingProtocol.srt,
      securityMode: FfiSecurityMode.open,
      srtOpenPassphrase: 'myobskey1234',
    );
    expect(
      StreamConfigHelpers.buildActiveUri(cfg, '192.168.1.50'),
      'srt://192.168.1.50:9000?mode=caller&latency=40&pbkeylen=32&passphrase=myobskey1234',
    );

    cfg = StreamConfigHelpers.copyWith(
      cfg,
      securityMode: FfiSecurityMode.zeroTrustPqc,
    );
    expect(
      StreamConfigHelpers.buildActiveUri(cfg, '192.168.1.50'),
      'koestream+srt://192.168.1.50:9000',
    );
  });

  test('Presets configure expected protocols and audio-only mode', () {
    expect(
      StreamConfigHelpers.fromPreset(StreamPreset.videoCall).protocol,
      FfiStreamingProtocol.webRtc,
    );
    expect(
      StreamConfigHelpers.fromPreset(StreamPreset.obsBroadcast).protocol,
      FfiStreamingProtocol.srt,
    );
    expect(
      StreamConfigHelpers.fromPreset(StreamPreset.audioOnly).audioOnly,
      isTrue,
    );
  });

  test('PeerVersionStatus.fromPacked decodes version and flags accurately', () {
    expect(PeerVersionStatus.fromPacked(0), isNull);
    final packedOlder = (1 << 48) | (0 << 32) | (0 << 16) | 0x37;
    final older = PeerVersionStatus.fromPacked(packedOlder)!;
    expect(older.remoteVersion, '1.0.0');
    expect(older.peerIsOlder, isTrue);
    expect(older.peerIsNewer, isFalse);
    expect(older.hasStreamV1, isTrue);
    expect(older.hasUniversalQr, isTrue);
    expect(older.hasMismatch, isTrue);

    final packedNewer = (1 << 48) | (2 << 32) | (0 << 16) | 0x0B;
    final newer = PeerVersionStatus.fromPacked(packedNewer)!;
    expect(newer.remoteVersion, '1.2.0');
    expect(newer.peerIsNewer, isTrue);
    expect(newer.peerIsOlder, isFalse);
  });
}

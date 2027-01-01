import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:koestream/core/bridge/desktop_controller.dart';
import 'package:koestream/core/bridge/koestream_client.dart';
import 'package:koestream/core/i18n/app_localizations.dart';
import 'package:koestream/core/theme/koestream_theme.dart';
import 'package:koestream/core/window/window_bounds.dart';
import 'package:koestream/features/devices/desktop_shell.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'fake_backend.dart';

void main() {
  testWidgets(
      'DesktopShell renders 4 tabs, gates preview frames, and opens QR modal',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final backend = FakeKoeStreamBackend();
    final prefs = AppPreferencesController()..setLanguage('en');
    final controller = DesktopController(backend: backend);
    addTearDown(() {
      controller.dispose();
      prefs.dispose();
      backend.dispose();
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: KoeStreamTheme.dark(),
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: DesktopShell(
          prefsController: prefs,
          controller: controller,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(backend.previewEnabled, isFalse);

    // Open QR pairing modal
    await tester.tap(find.text('Pair via QR Code'));
    await tester.pumpAndSettle();
    expect(find.byType(QrImageView), findsOneWidget);
    expect(find.text('839201'), findsOneWidget);
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();

    // Switching to Video enables preview frames and shows VCam status strip
    await tester.tap(find.text('Video'));
    await tester.pumpAndSettle();
    expect(backend.previewEnabled, isTrue);
    expect(find.byKey(const Key('av_monitor_status_strip')), findsOneWidget);

    // Switching to Audio disables preview frames and shows audio status strip + local dictation
    await tester.tap(find.text('Audio'));
    await tester.pumpAndSettle();
    expect(backend.previewEnabled, isFalse);
    expect(find.byKey(const Key('audio_monitor_status_strip')), findsOneWidget);
    expect(find.byKey(const Key('local_dictation_panel')), findsOneWidget);
    expect(find.byKey(const Key('stt_global_hotkey_switch')), findsNothing);

    // Switching to File Share disables preview frames and shows always-on PQC badge + inline clipboard composer
    await tester.tap(find.text('Share Files'));
    await tester.pumpAndSettle();
    expect(backend.previewEnabled, isFalse);
    expect(find.byKey(const Key('file_share_pqc_badge')), findsOneWidget);
    expect(find.byKey(const Key('clipboard_text_input')), findsOneWidget);

    // Switching to Settings shows switches including USB security, confirmation, auto-connect, and dictation shortcut
    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('change_dictation_shortcut_btn')), findsOneWidget);
    expect(find.byKey(const Key('settings_theme_strip')), findsOneWidget);
    expect(find.byKey(const Key('settings_language_strip')), findsOneWidget);
    await tester.ensureVisible(find.text('Light'));
    await tester.tap(find.text('Light'));
    await tester.pumpAndSettle();
    expect(prefs.themeMode, ThemeMode.light);
    expect(find.byKey(const Key('usb_require_pqc_switch')), findsOneWidget);
    expect(find.byKey(const Key('confirm_before_receiving_switch')), findsOneWidget);
    expect(find.byKey(const Key('auto_connect_paired_switch')), findsOneWidget);
    expect(find.byKey(const Key('open_vbcable_btn')), findsOneWidget);
    expect(find.byKey(const Key('install_voicemeeter_winget_btn')), findsOneWidget);
    if (Platform.isWindows) {
      expect(find.byKey(const Key('open_vmic_guide_btn')), findsOneWidget);
    }
    expect(find.byType(Switch), findsWidgets);
  });

  test('DesktopController auto-connects paired phones and suppresses loop on manual disconnect', () async {
    final backend = FakeKoeStreamBackend();
    final controller = DesktopController(backend: backend);
    addTearDown(() {
      controller.dispose();
      backend.dispose();
    });

    await controller.initialize();
    await backend.pairWithRemotePc(qrUri: 'koestream://pair?data=test');

    const pairedDev = FfiDiscoveredDevice(
      deviceId: 'paired-pc',
      displayName: 'Studio Phone',
      ip: '192.168.1.99',
      controlPort: 8765,
      protocol: FfiStreamingProtocol.webRtc,
      securityMode: FfiSecurityMode.zeroTrustPqc,
      pingMs: 2,
      source: 'udp_beacon',
    );

    // 1. Paired device appears -> auto-connects
    backend.emitDiscoveredDevices([pairedDev]);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(controller.connectedEndpoint, '192.168.1.99:8765');

    // 2. Manual disconnect -> stays disconnected while beacon continues
    await controller.disconnect();
    expect(controller.connectedEndpoint, isNull);
    backend.emitDiscoveredDevices([pairedDev]);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(controller.connectedEndpoint, isNull);

    // 3. Device leaves and returns -> auto-connects again
    backend.emitDiscoveredDevices(const []);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    backend.emitDiscoveredDevices([pairedDev]);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(controller.connectedEndpoint, '192.168.1.99:8765');
  });

  test('DesktopController auto-reconnects after unexpected telemetry micro-drop', () async {
    final backend = FakeKoeStreamBackend();
    final controller = DesktopController(backend: backend);
    addTearDown(() {
      controller.dispose();
      backend.dispose();
    });

    await controller.initialize();
    await backend.pairWithRemotePc(qrUri: 'koestream://pair?data=test');

    const pairedDev = FfiDiscoveredDevice(
      deviceId: 'paired-pc',
      displayName: 'Studio Phone',
      ip: '192.168.1.99',
      controlPort: 8765,
      protocol: FfiStreamingProtocol.webRtc,
      securityMode: FfiSecurityMode.zeroTrustPqc,
      pingMs: 2,
      source: 'udp_beacon',
    );

    backend.emitDiscoveredDevices([pairedDev]);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(controller.connectedEndpoint, '192.168.1.99:8765');

    // Simulate active telemetry then unexpected Wi-Fi drop (no new discovery event)
    backend.emitTelemetry(connected: true);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    backend.emitTelemetry(connected: false);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(controller.connectedEndpoint, isNull);

    // Wait past the 1500ms micro-drop reconnect delay
    await Future<void>.delayed(const Duration(milliseconds: 1700));
    expect(controller.connectedEndpoint, '192.168.1.99:8765');
  });

  test('DesktopController disables minimizeToTray by default', () {
    final backend = FakeKoeStreamBackend();
    final controller = DesktopController(backend: backend);
    addTearDown(() {
      controller.dispose();
      backend.dispose();
    });
    expect(controller.minimizeToTray, isFalse);
  });

  test('computeSafeWindowBounds clamps safely across monitor sizes', () {
    final laptop = computeSafeWindowBounds(workArea: const Size(1366, 728));
    expect(laptop.size.width, lessThanOrEqualTo(1366 * 0.96));
    expect(laptop.size.height, lessThanOrEqualTo(728 * 0.96));
    expect(laptop.maximize, isFalse);

    final scaled1080 = computeSafeWindowBounds(workArea: const Size(1280, 680));
    expect(scaled1080.size.width, lessThanOrEqualTo(1280 * 0.96));
    expect(scaled1080.size.height, lessThanOrEqualTo(680 * 0.96));

    final fourK = computeSafeWindowBounds(workArea: const Size(3840, 2120));
    expect(fourK.size.width, 1280);
    expect(fourK.size.height, 800);

    final oversizedSaved = computeSafeWindowBounds(
      workArea: const Size(1280, 720),
      savedSize: const Size(2200, 1400),
      savedMaximized: true,
    );
    expect(oversizedSaved.size.width, lessThanOrEqualTo(1280 * 0.96));
    expect(oversizedSaved.size.height, lessThanOrEqualTo(720 * 0.96));
    expect(oversizedSaved.maximize, isTrue);
  });

  testWidgets(
      'DevicesScreen auto-opens QR modal when connecting to unpaired PQC phone and reconnects',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final backend = FakeKoeStreamBackend()..requirePairingUntilPaired = true;
    final prefs = AppPreferencesController()..setLanguage('en');
    final controller = DesktopController(backend: backend);
    addTearDown(() {
      controller.dispose();
      prefs.dispose();
      backend.dispose();
    });

    await controller.initialize();
    await tester.pumpWidget(
      MaterialApp(
        theme: KoeStreamTheme.dark(),
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: DesktopShell(
          prefsController: prefs,
          controller: controller,
        ),
      ),
    );
    await tester.pumpAndSettle();

    backend.emitDiscoveredDevices(const [
      FfiDiscoveredDevice(
        deviceId: 'unpaired-phone',
        displayName: 'Pixel Test',
        ip: '192.168.1.77',
        controlPort: 8765,
        protocol: FfiStreamingProtocol.webRtc,
        securityMode: FfiSecurityMode.zeroTrustPqc,
        pingMs: 4,
        source: 'mdns',
      ),
    ]);
    await tester.pump();
    await tester.pumpAndSettle();
    expect(controller.devices.length, 1);

    await tester.ensureVisible(find.text('Connect'));
    await tester.tap(find.text('Connect'));
    await tester.pumpAndSettle();

    // QR modal opened automatically with info banner
    expect(find.byKey(const Key('qr_pairing_info_banner')), findsOneWidget);
    expect(find.byType(QrImageView), findsOneWidget);

    // Simulate mobile completing pairing while modal polls trusted peers
    await backend.pairWithRemotePc(qrUri: 'https://koestream.flm33p.com/pair#data=abc');
    await tester.pump(const Duration(milliseconds: 900));
    await tester.pumpAndSettle();

    // Modal closed and Desktop automatically reconnected to the phone
    expect(find.byKey(const Key('qr_pairing_info_banner')), findsNothing);
    expect(controller.connectedEndpoint, '192.168.1.77:8765');

    // Quick Send Files shortcut appears on active session banner and switches to File Share tab
    expect(find.byKey(const Key('devices_quick_send_files_btn')), findsOneWidget);
    await tester.tap(find.byKey(const Key('devices_quick_send_files_btn')));
    await tester.pumpAndSettle();
    expect(controller.selectedTabIndex, 3);
  });

  testWidgets(
      'Windows virtual mic guide opens from Devices banner and Win+H tip renders on A/V Monitor',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final backend = FakeKoeStreamBackend();
    final prefs = AppPreferencesController()..setLanguage('en');
    final controller = DesktopController(backend: backend);
    addTearDown(() {
      controller.dispose();
      prefs.dispose();
      backend.dispose();
    });

    await controller.initialize();
    await tester.pumpWidget(
      MaterialApp(
        theme: KoeStreamTheme.dark(),
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: DesktopShell(
          prefsController: prefs,
          controller: controller,
        ),
      ),
    );
    await tester.pumpAndSettle();

    if (Platform.isWindows) {
      expect(find.byKey(const Key('devices_vmic_banner')), findsOneWidget);
      await tester.ensureVisible(find.byKey(const Key('devices_vmic_guide_btn')));
      await tester.tap(find.byKey(const Key('devices_vmic_guide_btn')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('virtual_mic_guide_dialog')), findsOneWidget);

      await tester.tap(find.byKey(const Key('vmic_guide_dismiss_btn')));
      await tester.pumpAndSettle();
      expect(controller.dismissedVirtualMicGuide, isTrue);
      expect(find.byKey(const Key('devices_vmic_banner')), findsNothing);
    }

    await tester.tap(find.text('Audio'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('local_dictation_panel')), findsOneWidget);
    expect(find.byKey(const Key('stt_model_strip')), findsOneWidget);
    expect(find.byKey(const Key('stt_download_btn')), findsOneWidget);
    if (Platform.isWindows) {
      expect(find.byKey(const Key('win_h_dictation_tip')), findsOneWidget);
      // Win + H zero-download option is placed below LocalDictationPanel
      final panelBottom =
          tester.getBottomLeft(find.byKey(const Key('local_dictation_panel'))).dy;
      final winHTop =
          tester.getTopLeft(find.byKey(const Key('win_h_dictation_tip'))).dy;
      expect(winHTop, greaterThan(panelBottom));
    } else {
      expect(find.byKey(const Key('win_h_dictation_tip')), findsNothing);
    }

    await tester.ensureVisible(find.text('English (Tiny) · 49 MB'));
    await tester.tap(find.text('English (Tiny) · 49 MB'));
    await tester.pumpAndSettle();
    expect(controller.dictationController.selectedModelId, 'moonshine-tiny-en');
  });
}

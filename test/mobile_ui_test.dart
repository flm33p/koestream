import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:koestream/core/bridge/koestream_client.dart';
import 'package:koestream/core/bridge/mobile_controller.dart';
import 'package:koestream/core/i18n/app_localizations.dart';
import 'package:koestream/core/theme/koestream_theme.dart';
import 'package:koestream/features/mobile_server/mobile_server_screen.dart';
import 'fake_backend.dart';

void main() {
  testWidgets(
      'MobileServerScreen toggles server, swaps protocol options, updates URI, and toggles OLED curtain',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(540, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final backend = FakeKoeStreamBackend();
    final prefs = AppPreferencesController()..setLanguage('en');
    final controller = MobileController(backend: backend);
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
        home: MobileServerScreen(
          prefsController: prefs,
          controller: controller,
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Default preset is videoCall -> WebRTC Zero-Trust PQC shows lock icon (no E2EE text)
    expect(find.byKey(const Key('mobile_encrypted_lock_icon')), findsOneWidget);
    expect(find.byKey(const Key('mobile_pair_qr_btn')), findsOneWidget);
    expect(find.byKey(const Key('mobile_file_share_row')), findsOneWidget);
    expect(find.text('E2EE'), findsNothing);
    expect(find.byKey(const Key('mobile_config_sheet_btn')), findsNothing);

    // Start server
    await tester.tap(find.byKey(const Key('mobile_server_toggle_btn')));
    await tester.pumpAndSettle();
    expect(backend.serverRunning, isTrue);

    // Open configuration sheet from the bottom row (Essential visible, Advanced collapsed)
    await tester.tap(find.byKey(const Key('mobile_advanced_config_row')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('webrtc_options_section')), findsNothing);

    // Switch to Open mode (in Essential) -> shows RFC 8827 badge and hides lock icon on AppBar
    await tester.ensureVisible(find.text('Open / External'));
    await tester.tap(find.text('Open / External'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('webrtc_rfc8827_badge')), findsOneWidget);
    expect(find.byKey(const Key('mobile_encrypted_lock_icon')), findsNothing);

    // Expand Advanced Options accordion
    await tester.scrollUntilVisible(
      find.byKey(const Key('mobile_advanced_accordion')),
      200,
      scrollable: find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.drag(find.byType(ListView), const Offset(0, -180));
    await tester.pumpAndSettle();
    await tester.ensureVisible(
      find.byKey(const Key('mobile_advanced_accordion')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('mobile_advanced_accordion')));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const Key('webrtc_options_section')),
      200,
      scrollable: find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(find.byKey(const Key('webrtc_options_section')), findsOneWidget);

    // Switch protocol to RTSP
    await tester.drag(find.byType(ListView), const Offset(0, -180));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('RTSP'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('RTSP'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('rtsp_options_section')), findsOneWidget);

    // Switch protocol to SRT
    await tester.ensureVisible(find.text('SRT'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('SRT'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('srt_options_section')), findsOneWidget);

    // Verify updated SRT URI in Network tools
    await tester.scrollUntilVisible(
      find.byKey(const Key('mobile_active_uri_text')),
      300,
      scrollable: find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(
      find.text('srt://192.168.1.42:9000?mode=caller&latency=40'),
      findsOneWidget,
    );

    // OLED Black Curtain (inside Advanced section) closes sheet and unlocks via double-tap
    await tester.scrollUntilVisible(
      find.byKey(const Key('oled_curtain_btn')),
      300,
      scrollable: find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.tap(find.byKey(const Key('oled_curtain_btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('oled_curtain_overlay')), findsOneWidget);

    await tester.tap(find.byKey(const Key('oled_curtain_overlay')));
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tap(find.byKey(const Key('oled_curtain_overlay')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('oled_curtain_overlay')), findsNothing);

    // Open File Share sheet from home screen
    await tester.tap(find.byKey(const Key('mobile_file_share_row')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('clipboard_text_input')), findsOneWidget);
    Navigator.of(tester.element(find.byKey(const Key('clipboard_text_input'))))
        .pop();
    await tester.pumpAndSettle();

    // Paired devices row and Language strip are tucked inside Configuration sheet (not on home screen)
    expect(find.byKey(const Key('mobile_trusted_peers_row')), findsNothing);
    await tester.tap(find.byKey(const Key('mobile_advanced_config_row')));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const Key('mobile_language_strip')),
      200,
      scrollable: find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(find.byKey(const Key('mobile_language_strip')), findsOneWidget);
    await tester.ensureVisible(
      find.byKey(const Key('mobile_trusted_peers_row')),
    );
    await tester.tap(find.byKey(const Key('mobile_trusted_peers_row')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('trusted_sheet_pair_pc_btn')), findsOneWidget);
    Navigator.of(
      tester.element(find.byKey(const Key('trusted_sheet_pair_pc_btn'))),
    ).pop();
    await tester.pumpAndSettle();
    Navigator.of(
      tester.element(find.byKey(const Key('mobile_trusted_peers_row'))),
    ).pop();
    await tester.pumpAndSettle();

    // Open Presets sheet and pick RTSP Low Latency
    await tester.tap(find.byKey(const Key('mobile_presets_row')));
    await tester.pumpAndSettle();
    expect(find.text('RTSP Low Latency'), findsOneWidget);
    await tester.tap(find.text('RTSP Low Latency'));
    await tester.pumpAndSettle();
    expect(find.text('1080p · 30 fps · RTSP'), findsOneWidget);

    // Re-open Presets sheet and save a custom preset
    await tester.tap(find.byKey(const Key('mobile_presets_row')));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const Key('save_custom_preset_btn')),
      200,
      scrollable: find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.tap(find.byKey(const Key('save_custom_preset_btn')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('custom_preset_name_input')),
      'My Studio RTSP',
    );
    await tester.tap(find.byKey(const Key('confirm_save_custom_preset_btn')));
    await tester.pumpAndSettle();

    expect(find.text('My Studio RTSP'), findsWidgets);
  });

  test('MobileController requests native IDR keyframe on client join and PLI signal', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('com.koestream.server/native');
    final invokedMethods = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      invokedMethods.add(call.method);
      return null;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    final backend = FakeKoeStreamBackend();
    final controller = MobileController(backend: backend);
    addTearDown(() {
      controller.dispose();
      backend.dispose();
    });

    await controller.initialize();
    await controller.startServer();
    invokedMethods.clear();

    backend.emitTelemetry(connected: true, activeClients: 1);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(invokedMethods, contains('requestKeyFrame'));

    invokedMethods.clear();
    backend.emitTelemetry(
      connected: true,
      activeClients: 1,
      keyframeRequests: BigInt.from(2),
    );
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(invokedMethods, contains('requestKeyFrame'));
  });

  testWidgets(
      'MobileServerScreen shows awaiting-acceptance banner for sender without opening incoming dialog',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(540, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final backend = FakeKoeStreamBackend();
    final prefs = AppPreferencesController()..setLanguage('en');
    final controller = MobileController(backend: backend);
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
        home: MobileServerScreen(
          prefsController: prefs,
          controller: controller,
        ),
      ),
    );
    await tester.pumpAndSettle();

    backend.emitTransferProgress(FfiTransferProgress(
      transferId: 'tx-0',
      direction: 'sending',
      peerName: 'Studio PC',
      currentFileName: 'photo.jpg',
      currentFileIndex: 1,
      totalFilesCount: 1,
      transferredBytes: BigInt.zero,
      totalBytes: BigInt.from(2048),
      speedBytesPerSec: 0,
      state: 'awaiting_confirmation',
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(controller.activeTransfer, isNotNull);
    expect(find.byType(Text), findsWidgets);
    expect(find.textContaining('Waiting for Studio PC to accept'), findsOneWidget);
    expect(find.text('Accept & Download'), findsNothing);
  });
}

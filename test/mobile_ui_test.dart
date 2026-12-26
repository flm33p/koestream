import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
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

    // Default preset is videoCall -> WebRTC Zero-Trust PQC
    expect(find.byKey(const Key('webrtc_options_section')), findsOneWidget);
    expect(
      find.text('koestream+webrtc://192.168.1.42:8765'),
      findsOneWidget,
    );

    // Start server
    await tester.tap(find.byKey(const Key('mobile_server_toggle_btn')));
    await tester.pumpAndSettle();
    expect(backend.serverRunning, isTrue);

    // Switch to Open mode -> shows RFC 8827 badge and WHEP URI
    await tester.tap(find.text('Open / External'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('webrtc_rfc8827_badge')), findsOneWidget);
    expect(find.text('http://192.168.1.42:8768/whep'), findsOneWidget);

    // Switch protocol to RTSP
    await tester.ensureVisible(find.text('RTSP'));
    await tester.tap(find.text('RTSP'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('rtsp_options_section')), findsOneWidget);
    expect(find.text('rtsp://192.168.1.42:8554/live'), findsOneWidget);

    // Switch protocol to SRT
    await tester.tap(find.text('SRT'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('srt_options_section')), findsOneWidget);
    expect(
      find.text('srt://192.168.1.42:9000?mode=caller&latency=40'),
      findsOneWidget,
    );

    // OLED Black Curtain toggles on and unlocks via double-tap
    await tester.ensureVisible(find.byKey(const Key('oled_curtain_btn')));
    await tester.tap(find.byKey(const Key('oled_curtain_btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('oled_curtain_overlay')), findsOneWidget);

    await tester.tap(find.byKey(const Key('oled_curtain_overlay')));
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tap(find.byKey(const Key('oled_curtain_overlay')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('oled_curtain_overlay')), findsNothing);
  });
}

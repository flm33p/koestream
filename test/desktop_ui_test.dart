import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:koestream/core/bridge/desktop_controller.dart';
import 'package:koestream/core/i18n/app_localizations.dart';
import 'package:koestream/core/theme/koestream_theme.dart';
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

    // USB PQC toggle exists on Devices tab
    expect(find.byKey(const Key('usb_require_pqc_switch')), findsOneWidget);
    expect(backend.previewEnabled, isFalse);

    // Open QR pairing modal
    await tester.tap(find.text('Pair via QR Code'));
    await tester.pumpAndSettle();
    expect(find.byType(QrImageView), findsOneWidget);
    expect(find.text('839201'), findsOneWidget);
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();

    // Switching to A/V Monitor enables preview frames
    await tester.tap(find.text('Test Audio & Video'));
    await tester.pumpAndSettle();
    expect(backend.previewEnabled, isTrue);

    // Switching to File Share disables preview frames and shows always-on PQC badge
    await tester.tap(find.text('Share Files'));
    await tester.pumpAndSettle();
    expect(backend.previewEnabled, isFalse);
    expect(find.byKey(const Key('file_share_pqc_badge')), findsOneWidget);

    // Switching to Settings shows switches
    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    expect(find.byType(SwitchListTile), findsWidgets);
  });
}

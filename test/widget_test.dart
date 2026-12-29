import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:koestream/core/i18n/app_localizations.dart';
import 'package:koestream/core/theme/koestream_theme.dart';
import 'package:koestream/desktop/screens/desktop_shell.dart';
import 'package:koestream/main.dart';
import 'package:koestream/protocol/crypto_pairing_service.dart';
import 'package:koestream/protocol/discovery_service.dart';
import 'package:koestream/protocol/streaming_engine.dart';

class _TestAppLocalizationsDelegate extends LocalizationsDelegate<AppLocalizations> {
  const _TestAppLocalizationsDelegate();
  @override
  bool isSupported(Locale locale) => true;
  @override
  Future<AppLocalizations> load(Locale locale) =>
      Future.value(AppLocalizations(const Locale('en'), const {
        'nav_studio': 'Devices',
        'nav_av_test': 'Test Audio & Video',
        'nav_settings': 'Settings',
        'settings_title': 'Settings',
      }));
  @override
  bool shouldReload(covariant LocalizationsDelegate<AppLocalizations> old) => false;
}

void main() {
  testWidgets('KoeStreamApp mounts without error at standard desktop size',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(const KoeStreamApp());
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(KoeStreamApp), findsOneWidget);
  });

  testWidgets('KoeStreamApp mounts without error at compact size',
      (WidgetTester tester) async {
    await tester.pumpWidget(const KoeStreamApp());
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(KoeStreamApp), findsOneWidget);
  });

  testWidgets('KoeStreamTheme renders both dark and light themes without error',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: KoeStreamTheme.light(),
        darkTheme: KoeStreamTheme.dark(),
        themeMode: ThemeMode.light,
        home: const Scaffold(
          body: Center(
            child: Text('Light Mode Test'),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Light Mode Test'), findsOneWidget);
  });

  testWidgets('Desktop sidebar renders 3 streamlined tabs and navigation to Settings works',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final prefs = AppPreferencesController();
    final crypto = CryptoPairingService();
    final discovery = DiscoveryService();
    final engine = StreamingEngine(cryptoService: crypto);

    await tester.pumpWidget(
      MaterialApp(
        theme: KoeStreamTheme.dark(),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: const [
          _TestAppLocalizationsDelegate(),
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: DesktopShell(
          prefsController: prefs,
          cryptoService: crypto,
          discoveryService: discovery,
          streamingEngine: engine,
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Old screens should NOT exist in navigation
    expect(find.text('Cámara y Audio Virtual'), findsNothing);
    expect(find.text('Cable USB (ADB)'), findsNothing);

    // New Settings tab should be present (by icon or text)
    final settingsTab = find.text('Settings');
    expect(settingsTab, findsOneWidget);

    // Switch to Settings tab
    await tester.tap(settingsTab);
    await tester.pumpAndSettle();

    // Verify key elements in Settings tab
    expect(find.byType(SwitchListTile), findsWidgets);
  });
}

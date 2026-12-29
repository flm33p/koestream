import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'core/i18n/app_localizations.dart';
import 'core/theme/koestream_theme.dart';
import 'desktop/screens/desktop_shell.dart';
import 'mobile/screens/mobile_server_screen.dart';
import 'protocol/crypto_pairing_service.dart';
import 'protocol/discovery_service.dart';
import 'protocol/streaming_engine.dart';
import 'package:window_manager/window_manager.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  
  if (!kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
    await windowManager.ensureInitialized();
    WindowOptions windowOptions = const WindowOptions(
      size: Size(1280, 800),
      minimumSize: Size(800, 600),
      center: true,
      backgroundColor: Colors.transparent,
      skipTaskbar: false,
      titleBarStyle: TitleBarStyle.normal,
    );
    windowManager.waitUntilReadyToShow(windowOptions, () async {
      await windowManager.show();
      await windowManager.focus();
    });
  }
  
  runApp(const KoeStreamApp());
}

/// Root Application Widget for KoeStream.
/// Automatically mounts:
/// - [MobileServerScreen] when running on Android.
/// - [DesktopShell] when running on Windows or Linux.
class KoeStreamApp extends StatefulWidget {
  const KoeStreamApp({super.key});

  @override
  State<KoeStreamApp> createState() => _KoeStreamAppState();
}

class _KoeStreamAppState extends State<KoeStreamApp> {
  final AppPreferencesController _prefs = AppPreferencesController();
  final CryptoPairingService _cryptoService = CryptoPairingService();
  final DiscoveryService _discoveryService = DiscoveryService();
  late final StreamingEngine _streamingEngine =
      StreamingEngine(cryptoService: _cryptoService);

  @override
  void dispose() {
    _streamingEngine.dispose();
    _discoveryService.dispose();
    _prefs.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _prefs,
      builder: (context, _) {
        final isMobile = !kIsWeb && Platform.isAndroid;
        return MaterialApp(
          title: 'KoeStream',
          debugShowCheckedModeBanner: false,
          theme: KoeStreamTheme.light(),
          darkTheme: KoeStreamTheme.dark(),
          themeMode: _prefs.themeMode,
          locale: _prefs.resolveActiveLocale(),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: isMobile
              ? MobileServerScreen(
                  prefsController: _prefs,
                  cryptoService: _cryptoService,
                  discoveryService: _discoveryService,
                )
              : DesktopShell(
                  prefsController: _prefs,
                  cryptoService: _cryptoService,
                  discoveryService: _discoveryService,
                  streamingEngine: _streamingEngine,
                ),
        );
      },
    );
  }
}

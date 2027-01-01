import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:window_manager/window_manager.dart';
import 'core/bridge/desktop_controller.dart';
import 'core/bridge/koestream_client.dart';
import 'core/bridge/mobile_controller.dart';
import 'core/i18n/app_localizations.dart';
import 'core/theme/koestream_theme.dart';
import 'core/window/window_bounds.dart';
import 'features/devices/desktop_shell.dart';
import 'features/mobile_server/mobile_server_screen.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  if (!kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
    final window = WindowManager.instance.getCurrent();
    if (window != null) {
      final workArea = queryDesktopWorkArea();
      final saved = readSavedWindowBounds();
      final plan = computeSafeWindowBounds(
        workArea: workArea,
        savedSize: saved.size,
        savedMaximized: saved.maximized,
      );
      window.title = 'KoeStream';
      window.minimumSize = plan.minimumSize.toNative();
      window.setSize(plan.size.toNative(), false);
      window.center();
      if (plan.maximize) {
        window.maximize();
      }
      window.show();
      window.focus();
    }
  }

  runApp(const KoeStreamApp());
}

/// Root Application Widget for KoeStream backed by `koestream-ffi` (Rust Core).
class KoeStreamApp extends StatefulWidget {
  final KoeStreamBackend? backend;
  final bool? forceMobile;

  const KoeStreamApp({
    super.key,
    this.backend,
    this.forceMobile,
  });

  @override
  State<KoeStreamApp> createState() => _KoeStreamAppState();
}

class _KoeStreamAppState extends State<KoeStreamApp> {
  final AppPreferencesController _prefs = AppPreferencesController();
  late final KoeStreamBackend _backend =
      widget.backend ?? RustKoeStreamBackend();
  late final DesktopController _desktopController =
      DesktopController(backend: _backend);
  late final MobileController _mobileController =
      MobileController(backend: _backend);

  @override
  void initState() {
    super.initState();
    _prefs.load();
  }

  @override
  void dispose() {
    _desktopController.dispose();
    _mobileController.dispose();
    _prefs.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _prefs,
      builder: (context, _) {
        final isMobile = widget.forceMobile ?? (!kIsWeb && Platform.isAndroid);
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
                  controller: _mobileController,
                )
              : DesktopShell(
                  prefsController: _prefs,
                  controller: _desktopController,
                ),
        );
      },
    );
  }
}

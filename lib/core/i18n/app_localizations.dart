import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Extensible Internationalization (i18n) Engine for KoeStream.
/// Supports English ('en') and Spanish ('es') out of the box and allows
/// adding new languages by dropping a `<lang>.json` file in `lib/core/i18n/locales/`
/// and registering its code in [supportedLanguageCodes].
class AppLocalizations {
  final Locale locale;
  final Map<String, String> _strings;

  AppLocalizations(this.locale, this._strings);

  /// Register new language codes here as new `<lang>.json` files are added.
  static const List<String> supportedLanguageCodes = ['en', 'es'];

  static List<Locale> get supportedLocales =>
      supportedLanguageCodes.map((code) => Locale(code)).toList();

  static AppLocalizations of(BuildContext context) {
    return Localizations.of<AppLocalizations>(context, AppLocalizations) ??
        AppLocalizations(const Locale('en'), _fallbackEn);
  }

  /// Creates an instance directly from a decoded JSON map (used in unit tests).
  factory AppLocalizations.fromMap(Locale locale, Map<String, dynamic> map) {
    return AppLocalizations(
      locale,
      map.map((key, value) => MapEntry(key, value.toString())),
    );
  }

  /// Translates a key, falling back to the key name if missing.
  String tr(String key, {Map<String, String>? params}) {
    String value = _strings[key] ?? _fallbackEn[key] ?? key;
    if (params != null) {
      params.forEach((k, v) {
        value = value.replaceAll('{$k}', v);
      });
    }
    return value;
  }

  static final Map<String, Map<String, String>> _loadedCache = {};

  static Future<AppLocalizations> load(Locale locale) {
    final langCode = supportedLanguageCodes.contains(locale.languageCode)
        ? locale.languageCode
        : 'en';
    final useCache = !kDebugMode || Platform.environment.containsKey('FLUTTER_TEST');
    if (useCache) {
      final cached = _loadedCache[langCode];
      if (cached != null) {
        return SynchronousFuture<AppLocalizations>(
          AppLocalizations(Locale(langCode), cached),
        );
      }
    }
    return _loadFromAsset(langCode);
  }

  static Future<AppLocalizations> _loadFromAsset(String langCode) async {
    try {
      final jsonString = await rootBundle.loadString(
        'lib/core/i18n/locales/$langCode.json',
        cache: false,
      );
      final Map<String, dynamic> jsonMap = json.decode(jsonString);
      final strings = jsonMap.map((key, value) => MapEntry(key, value.toString()));
      _loadedCache[langCode] = strings;
      return AppLocalizations(Locale(langCode), strings);
    } catch (_) {
      return AppLocalizations(Locale(langCode), _fallbackEn);
    }
  }

  static const LocalizationsDelegate<AppLocalizations> delegate =
      _AppLocalizationsDelegate();

  static const Map<String, String> _fallbackEn = {
    'app_name': 'KoeStream',
    'server_start': 'Start Server',
    'server_stop': 'Stop Server',
  };
}

class _AppLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  bool isSupported(Locale locale) =>
      AppLocalizations.supportedLanguageCodes.contains(locale.languageCode);

  @override
  Future<AppLocalizations> load(Locale locale) =>
      AppLocalizations.load(locale);

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}

/// Resolves the app-private files directory dynamically on Android (multi-user safe).
class AndroidAppPaths {
  static const MethodChannel _channel =
      MethodChannel('com.koestream.server/native');
  static String? _cachedFilesDir;

  static String? get cachedFilesDir => _cachedFilesDir;

  static Future<String?> resolveFilesDir() async {
    if (_cachedFilesDir != null) return _cachedFilesDir;
    if (kIsWeb ||
        !Platform.isAndroid ||
        Platform.environment.containsKey('FLUTTER_TEST')) {
      return null;
    }
    try {
      final dir = await _channel.invokeMethod<String>('getAppFilesDir');
      if (dir != null && dir.isNotEmpty) {
        _cachedFilesDir = dir;
      }
    } catch (_) {}
    return _cachedFilesDir;
  }
}

/// Controller for hot-swapping languages, theme mode, and primary accent color at runtime.
class AppPreferencesController extends ChangeNotifier {
  Locale? _overrideLocale; // null = follow system locale
  ThemeMode _themeMode = ThemeMode.dark;
  Color _accentColor = const Color(0xFF27A644); // Pulse Green by default

  Locale? get overrideLocale => _overrideLocale;
  ThemeMode get themeMode => _themeMode;
  Color get accentColor => _accentColor;

  Locale resolveActiveLocale() {
    if (_overrideLocale != null) return _overrideLocale!;
    final sys = PlatformDispatcher.instance.locale;
    if (AppLocalizations.supportedLanguageCodes.contains(sys.languageCode)) {
      return Locale(sys.languageCode);
    }
    return const Locale('en');
  }

  File? _prefsFile() {
    if (kIsWeb || Platform.environment.containsKey('FLUTTER_TEST')) {
      return null;
    }
    if (Platform.isAndroid) {
      final base =
          AndroidAppPaths.cachedFilesDir ?? '/data/user/0/com.koestream/files';
      return File('$base/app_prefs.json');
    }
    if (Platform.isWindows) {
      final appData = Platform.environment['APPDATA'];
      if (appData == null || appData.isEmpty) return null;
      return File('$appData\\KoeStream\\app_prefs.json');
    }
    final home = Platform.environment['HOME'];
    if (home == null || home.isEmpty) return null;
    return File('$home/.config/koestream/app_prefs.json');
  }

  Future<void> load() async {
    try {
      if (!kIsWeb && Platform.isAndroid) {
        await AndroidAppPaths.resolveFilesDir();
      }
      final file = _prefsFile();
      if (file == null || !await file.exists()) return;
      final map = json.decode(await file.readAsString());
      if (map is! Map<String, dynamic>) return;
      final lang = map['language']?.toString();
      if (lang == null || lang == 'auto') {
        _overrideLocale = null;
      } else if (AppLocalizations.supportedLanguageCodes.contains(lang)) {
        _overrideLocale = Locale(lang);
      }
      final theme = map['themeMode']?.toString();
      if (theme == 'light') {
        _themeMode = ThemeMode.light;
      } else if (theme == 'system') {
        _themeMode = ThemeMode.system;
      } else if (theme == 'dark') {
        _themeMode = ThemeMode.dark;
      }
      notifyListeners();
    } catch (_) {}
  }

  Future<void> _save() async {
    try {
      final file = _prefsFile();
      if (file == null) return;
      await file.parent.create(recursive: true);
      final encoded = json.encode({
        'language': _overrideLocale?.languageCode ?? 'auto',
        'themeMode': switch (_themeMode) {
          ThemeMode.light => 'light',
          ThemeMode.system => 'system',
          ThemeMode.dark => 'dark',
        },
      });
      await file.writeAsString(encoded);
    } catch (_) {}
  }

  void setLanguage(String? languageCode) {
    if (languageCode == null || languageCode == 'auto') {
      _overrideLocale = null;
    } else if (AppLocalizations.supportedLanguageCodes.contains(languageCode)) {
      _overrideLocale = Locale(languageCode);
    }
    notifyListeners();
    unawaited(_save());
  }

  void toggleThemeMode() {
    _themeMode =
        _themeMode == ThemeMode.dark ? ThemeMode.light : ThemeMode.dark;
    notifyListeners();
    unawaited(_save());
  }

  void setThemeMode(ThemeMode mode) {
    _themeMode = mode;
    notifyListeners();
    unawaited(_save());
  }

  void setAccentColor(Color color) {
    _accentColor = color;
    notifyListeners();
  }
}

import 'dart:convert';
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

  static Future<AppLocalizations> load(Locale locale) async {
    final langCode = supportedLanguageCodes.contains(locale.languageCode)
        ? locale.languageCode
        : 'en';
    try {
      final jsonString = await rootBundle
          .loadString('lib/core/i18n/locales/$langCode.json');
      final Map<String, dynamic> jsonMap = json.decode(jsonString);
      return AppLocalizations.fromMap(Locale(langCode), jsonMap);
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

  void setLanguage(String? languageCode) {
    if (languageCode == null || languageCode == 'auto') {
      _overrideLocale = null;
    } else if (AppLocalizations.supportedLanguageCodes.contains(languageCode)) {
      _overrideLocale = Locale(languageCode);
    }
    notifyListeners();
  }

  void toggleThemeMode() {
    _themeMode =
        _themeMode == ThemeMode.dark ? ThemeMode.light : ThemeMode.dark;
    notifyListeners();
  }

  void setThemeMode(ThemeMode mode) {
    _themeMode = mode;
    notifyListeners();
  }

  void setAccentColor(Color color) {
    _accentColor = color;
    notifyListeners();
  }
}

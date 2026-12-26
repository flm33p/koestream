import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../core/bridge/desktop_controller.dart';
import '../../core/i18n/app_localizations.dart';
import '../../core/theme/koestream_theme.dart';
import 'shortcuts_editor.dart';
import 'virtual_drivers_section.dart';

/// Desktop Settings tab: tray behavior, shortcuts, virtual drivers,
/// appearance/language, diagnostics, and about.
class SettingsScreen extends StatelessWidget {
  final AppPreferencesController prefsController;
  final DesktopController controller;

  const SettingsScreen({
    super.key,
    required this.prefsController,
    required this.controller,
  });

  @override
  Widget build(BuildContext context) {
    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context);

    return ListenableBuilder(
      listenable: Listenable.merge([prefsController, controller]),
      builder: (context, _) {
        final isDark = prefsController.themeMode == ThemeMode.dark;
        return SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                i18n.tr('settings_title'),
                style: TextStyle(
                  color: colors.textMain,
                  fontSize: 20,
                  fontWeight: KoeStreamTheme.weightW590,
                  letterSpacing: -0.24,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                i18n.tr('settings_subtitle'),
                style: TextStyle(color: colors.textMuted, fontSize: 13),
              ),
              const SizedBox(height: 16),
              Card(
                child: Column(
                  children: [
                    SwitchListTile(
                      title: Text(
                        i18n.tr('settings_tray_minimize'),
                        style: TextStyle(color: colors.textBody, fontSize: 13),
                      ),
                      subtitle: Text(
                        i18n.tr('settings_tray_minimize_desc'),
                        style: TextStyle(color: colors.textMuted, fontSize: 11),
                      ),
                      value: controller.minimizeToTray,
                      onChanged: controller.setMinimizeToTray,
                    ),
                    Divider(color: colors.border, height: 1),
                    SwitchListTile(
                      title: Text(
                        i18n.tr('settings_theme_label'),
                        style: TextStyle(color: colors.textBody, fontSize: 13),
                      ),
                      subtitle: Text(
                        isDark ? i18n.tr('theme_dark') : i18n.tr('theme_light'),
                        style: TextStyle(color: colors.textMuted, fontSize: 11),
                      ),
                      value: isDark,
                      onChanged: (v) => prefsController.setThemeMode(
                        v ? ThemeMode.dark : ThemeMode.light,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          i18n.tr('language_label'),
                          style: TextStyle(color: colors.textBody, fontSize: 13),
                        ),
                      ),
                      SegmentedButton<String>(
                        segments: [
                          ButtonSegment(
                            value: 'auto',
                            label: Text(i18n.tr('lang_auto')),
                          ),
                          ButtonSegment(
                            value: 'en',
                            label: Text(i18n.tr('lang_en')),
                          ),
                          ButtonSegment(
                            value: 'es',
                            label: Text(i18n.tr('lang_es')),
                          ),
                        ],
                        selected: {
                          prefsController.overrideLocale?.languageCode ?? 'auto',
                        },
                        onSelectionChanged: (sel) =>
                            prefsController.setLanguage(sel.first),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              ShortcutsEditor(
                muteShortcut: controller.muteShortcut,
                freezeShortcut: controller.freezeShortcut,
                onMuteChanged: controller.setMuteShortcut,
                onFreezeChanged: controller.setFreezeShortcut,
              ),
              const SizedBox(height: 16),
              VirtualDriversSection(
                status: controller.driverStatus,
                keepAlive: controller.vcamKeepAlive,
                onKeepAliveChanged: controller.setVcamKeepAlive,
                onRestartVcam: () async {
                  await controller.restartVirtualCamera();
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(i18n.tr('settings_vcam_restarted'))),
                    );
                  }
                },
                onRescanAudio: controller.refreshVirtualDrivers,
              ),
              const SizedBox(height: 16),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      OutlinedButton.icon(
                        onPressed: () {
                          Clipboard.setData(
                            ClipboardData(
                              text: controller.buildDiagnosticsReport(),
                            ),
                          );
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(i18n.tr('settings_diag_copied')),
                            ),
                          );
                        },
                        icon: const Icon(Icons.copy_rounded, size: 16),
                        label: Text(i18n.tr('settings_copy_diag')),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

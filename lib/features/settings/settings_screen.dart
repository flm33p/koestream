import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../core/bridge/desktop_controller.dart';
import '../../core/i18n/app_localizations.dart';
import '../../core/theme/koe_hairline_controls.dart';
import '../../core/theme/koestream_theme.dart';
import 'shortcuts_editor.dart';
import 'virtual_drivers_section.dart';

/// Desktop Settings tab in borderless hairline studio style.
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
            crossAxisAlignment: CrossAxisAlignment.stretch,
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
              const SizedBox(height: 20),

              KoeSectionHeader(title: i18n.tr('settings_system_title')),
              KoeHairlineSwitch(
                key: const Key('auto_connect_paired_switch'),
                title: i18n.tr('settings_auto_connect_paired'),
                subtitle: i18n.tr('settings_auto_connect_paired_desc'),
                value: controller.autoConnectPaired,
                onChanged: controller.setAutoConnectPaired,
              ),
              Divider(color: colors.border, height: 1),
              KoeHairlineSwitch(
                title: i18n.tr('settings_tray_minimize'),
                subtitle: i18n.tr('settings_tray_minimize_desc'),
                value: controller.minimizeToTray,
                onChanged: controller.setMinimizeToTray,
              ),
              Divider(color: colors.border, height: 1),
              KoeHairlineSwitch(
                title: i18n.tr('settings_theme_label'),
                subtitle: isDark ? i18n.tr('theme_dark') : i18n.tr('theme_light'),
                value: isDark,
                onChanged: (v) => prefsController.setThemeMode(
                  v ? ThemeMode.dark : ThemeMode.light,
                ),
              ),
              Divider(color: colors.border, height: 1),
              KoeHairlineSwitch(
                key: const Key('usb_require_pqc_switch'),
                title: i18n.tr('usb_require_pqc_toggle'),
                subtitle: i18n.tr('usb_require_pqc_desc'),
                value: controller.requirePqcOverUsb,
                onChanged: controller.setRequirePqcOverUsb,
              ),
              const SizedBox(height: 22),

              KoeSectionHeader(title: i18n.tr('settings_transfers_section')),
              KoeHairlineSwitch(
                key: const Key('confirm_before_receiving_switch'),
                title: i18n.tr('confirm_before_receiving_toggle'),
                subtitle: i18n.tr('file_share_dest_desktop'),
                value: controller.confirmIncomingTransfers,
                onChanged: controller.setConfirmIncomingTransfers,
              ),
              const SizedBox(height: 22),

              KoeSectionHeader(title: i18n.tr('settings_language_section')),
              const SizedBox(height: 10),
              KoeHairlineStrip<String>(
                options: [
                  KoeStripOption(value: 'auto', label: i18n.tr('lang_auto')),
                  KoeStripOption(value: 'en', label: i18n.tr('lang_en')),
                  KoeStripOption(value: 'es', label: i18n.tr('lang_es')),
                ],
                selected: prefsController.overrideLocale?.languageCode ?? 'auto',
                onSelected: prefsController.setLanguage,
              ),
              const SizedBox(height: 22),

              ShortcutsEditor(
                muteShortcut: controller.muteShortcut,
                freezeShortcut: controller.freezeShortcut,
                onMuteChanged: controller.setMuteShortcut,
                onFreezeChanged: controller.setFreezeShortcut,
              ),
              const SizedBox(height: 22),

              VirtualDriversSection(
                status: controller.driverStatus,
                keepAlive: controller.vcamKeepAlive,
                onKeepAliveChanged: controller.setVcamKeepAlive,
                onRestartVcam: () async {
                  await controller.restartVirtualCamera();
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(i18n.tr('settings_vcam_restarted')),
                      ),
                    );
                  }
                },
                onRescanAudio: controller.refreshVirtualDrivers,
                onRegisterVcam: () async {
                  final err = await controller.registerVirtualCamera();
                  if (!context.mounted) return;
                  final msg = err == null
                      ? i18n.tr('settings_vcam_registered_ok')
                      : err == 'missing_dll'
                          ? i18n.tr('settings_vcam_dll_missing')
                          : '${i18n.tr('settings_vcam_register_failed')}: $err';
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text(msg)),
                  );
                },
                onOpenVbCable: controller.openVbCableDownloadPage,
                onInstallVoiceMeeterWinget:
                    controller.launchVoiceMeeterWingetInstall,
              ),
              const SizedBox(height: 22),
              Divider(color: colors.border, height: 1),
              const SizedBox(height: 14),
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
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
                  icon: const Icon(Icons.copy_rounded, size: 15),
                  label: Text(i18n.tr('settings_copy_diag')),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

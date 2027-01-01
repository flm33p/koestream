import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../core/bridge/desktop_controller.dart';
import '../../core/i18n/app_localizations.dart';
import '../../core/theme/koe_hairline_controls.dart';
import '../../core/theme/koestream_theme.dart';
import '../../core/updater/update_controller.dart';
import '../../core/version/app_version.dart';
import 'shortcuts_editor.dart';
import 'virtual_drivers_section.dart';
import 'virtual_mic_guide_dialog.dart';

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
      listenable: Listenable.merge([
        prefsController,
        controller,
        controller.dictationController,
      ]),
      builder: (context, _) {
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
                key: const Key('usb_require_pqc_switch'),
                title: i18n.tr('usb_require_pqc_toggle'),
                subtitle: i18n.tr('usb_require_pqc_desc'),
                value: controller.requirePqcOverUsb,
                onChanged: controller.setRequirePqcOverUsb,
              ),
              Divider(color: colors.border, height: 1),
              KoeHairlineSwitch(
                key: const Key('confirm_before_receiving_switch'),
                title: i18n.tr('confirm_before_receiving_toggle'),
                subtitle: i18n.tr('file_share_dest_desktop'),
                value: controller.confirmIncomingTransfers,
                onChanged: controller.setConfirmIncomingTransfers,
              ),
              const SizedBox(height: 22),

              KoeSectionHeader(title: i18n.tr('settings_appearance_section')),
              const SizedBox(height: 10),
              LayoutBuilder(
                builder: (context, constraints) {
                  final themeBlock = Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        i18n.tr('settings_theme_label'),
                        style: TextStyle(color: colors.textMuted, fontSize: 12),
                      ),
                      const SizedBox(height: 6),
                      KoeHairlineStrip<ThemeMode>(
                        key: const Key('settings_theme_strip'),
                        options: [
                          KoeStripOption(
                            value: ThemeMode.system,
                            label: i18n.tr('lang_auto'),
                            icon: Icons.brightness_auto_outlined,
                          ),
                          KoeStripOption(
                            value: ThemeMode.dark,
                            label: i18n.tr('theme_dark'),
                            icon: Icons.dark_mode_outlined,
                          ),
                          KoeStripOption(
                            value: ThemeMode.light,
                            label: i18n.tr('theme_light'),
                            icon: Icons.light_mode_outlined,
                          ),
                        ],
                        selected: prefsController.themeMode,
                        onSelected: prefsController.setThemeMode,
                      ),
                    ],
                  );
                  final langBlock = Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        i18n.tr('settings_language_section'),
                        style: TextStyle(color: colors.textMuted, fontSize: 12),
                      ),
                      const SizedBox(height: 6),
                      KoeHairlineStrip<String>(
                        key: const Key('settings_language_strip'),
                        options: [
                          KoeStripOption(
                            value: 'auto',
                            label: i18n.tr('lang_auto'),
                          ),
                          KoeStripOption(
                            value: 'en',
                            label: i18n.tr('lang_en'),
                          ),
                          KoeStripOption(
                            value: 'es',
                            label: i18n.tr('lang_es'),
                          ),
                        ],
                        selected:
                            prefsController.overrideLocale?.languageCode ??
                                'auto',
                        onSelected: prefsController.setLanguage,
                      ),
                    ],
                  );
                  if (constraints.maxWidth >= 720) {
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(child: themeBlock),
                        const SizedBox(width: 16),
                        Expanded(child: langBlock),
                      ],
                    );
                  }
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      themeBlock,
                      const SizedBox(height: 14),
                      langBlock,
                    ],
                  );
                },
              ),
              const SizedBox(height: 22),

              ShortcutsEditor(
                muteShortcut: controller.muteShortcut,
                freezeShortcut: controller.freezeShortcut,
                dictationShortcut: controller.dictationShortcut,
                onMuteChanged: controller.setMuteShortcut,
                onFreezeChanged: controller.setFreezeShortcut,
                onDictationChanged: controller.setDictationShortcut,
              ),
              const SizedBox(height: 22),

              VirtualDriversSection(
                status: controller.driverStatus,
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
                onOpenVirtualMicGuide:
                    (kDebugMode && !kIsWeb && Platform.isWindows)
                        ? () => VirtualMicGuideDialog.show(context, controller)
                        : null,
              ),
              const SizedBox(height: 22),
              KoeSectionHeader(title: i18n.tr('settings_updates_section')),
              ListenableBuilder(
                listenable: controller.updateController,
                builder: (context, _) {
                  final upd = controller.updateController;
                  String? statusText;
                  Color statusColor = colors.textMuted;
                  switch (upd.state) {
                    case UpdateCheckState.checking:
                      statusText = i18n.tr('update_checking_label');
                    case UpdateCheckState.upToDate:
                      statusText = i18n.tr(
                        'settings_up_to_date',
                        params: {'version': 'v$kKoeStreamAppVersion'},
                      );
                      statusColor = colors.pulseGreen;
                    case UpdateCheckState.available:
                      statusText = i18n.tr(
                        'update_available_notice',
                        params: {'ver': upd.availableRelease?.version ?? ''},
                      );
                      statusColor = colors.pulseGreen;
                    case UpdateCheckState.downloading:
                      statusText = i18n.tr(
                        'update_downloading_ver',
                        params: {'ver': upd.availableRelease?.version ?? ''},
                      );
                    case UpdateCheckState.verifying:
                      statusText = i18n.tr('update_verifying_sha256');
                    case UpdateCheckState.readyToInstall:
                      statusText = i18n.tr(
                        'update_ready_notice',
                        params: {'ver': upd.availableRelease?.version ?? ''},
                      );
                      statusColor = colors.pulseGreen;
                    case UpdateCheckState.permissionRequired:
                      statusText = i18n.tr('update_android_perm_hint');
                    case UpdateCheckState.error:
                      statusText = upd.errorCode == 'sha256_mismatch'
                          ? i18n.tr('update_error_sha256')
                          : i18n.tr('update_error_generic');
                      statusColor = colors.coralRed;
                    case UpdateCheckState.idle:
                      statusText = null;
                  }
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      KoeHairlineSwitch(
                        key: const Key('auto_check_updates_switch'),
                        title: i18n.tr('settings_auto_check_updates'),
                        subtitle: i18n.tr('settings_auto_check_updates_desc'),
                        value: upd.autoCheckEnabled,
                        onChanged: upd.setAutoCheckEnabled,
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 10,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          OutlinedButton.icon(
                            key: const Key('check_updates_btn'),
                            onPressed: upd.state == UpdateCheckState.checking
                                ? null
                                : () => upd.checkNow(),
                            icon: const Icon(
                              Icons.system_update_outlined,
                              size: 15,
                            ),
                            label: Text(i18n.tr('settings_check_updates')),
                          ),
                          if (upd.state == UpdateCheckState.available ||
                              upd.state == UpdateCheckState.permissionRequired)
                            FilledButton(
                              onPressed: upd.downloadAndInstall,
                              child: Text(
                                upd.state == UpdateCheckState.permissionRequired
                                    ? i18n.tr('update_retry_install_btn')
                                    : i18n.tr('update_now_btn'),
                              ),
                            ),
                          Text(
                            'v$kKoeStreamAppVersion',
                            style: KoeStreamTheme.mono(
                              context: context,
                              fontSize: 11,
                              color: colors.textAsh,
                            ),
                          ),
                        ],
                      ),
                      if (statusText != null) ...[
                        const SizedBox(height: 6),
                        Text(
                          statusText,
                          style: TextStyle(color: statusColor, fontSize: 12),
                        ),
                      ],
                    ],
                  );
                },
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

import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';
import '../../core/bridge/desktop_controller.dart';
import '../../core/i18n/app_localizations.dart';
import '../../core/theme/koestream_theme.dart';
import '../av_monitor/av_monitor_screen.dart';
import '../file_share/file_share_screen.dart';
import '../settings/settings_screen.dart';
import 'devices_screen.dart';

/// Modular Desktop application shell with 4 streamlined tabs:
/// Devices, A/V Monitor, File Share, and Settings.
class DesktopShell extends StatefulWidget {
  final AppPreferencesController prefsController;
  final DesktopController controller;

  const DesktopShell({
    super.key,
    required this.prefsController,
    required this.controller,
  });

  @override
  State<DesktopShell> createState() => _DesktopShellState();
}

class _DesktopShellState extends State<DesktopShell>
    with WindowListener, TrayListener {
  bool get _isDesktopHost =>
      !kIsWeb &&
      (Platform.isWindows || Platform.isLinux || Platform.isMacOS) &&
      !Platform.environment.containsKey('FLUTTER_TEST');

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_handleKeyEvent);
    widget.controller.initialize();
    if (_isDesktopHost) {
      windowManager.addListener(this);
      trayManager.addListener(this);
      _initSystemTray();
    }
  }

  Future<void> _initSystemTray() async {
    try {
      await trayManager.setIcon(
        Platform.isWindows
            ? 'windows/runner/resources/app_icon.ico'
            : 'assets/icon.png',
      );
      await trayManager.setContextMenu(
        Menu(
          items: [
            MenuItem(key: 'show', label: 'Show KoeStream'),
            MenuItem.separator(),
            MenuItem(key: 'exit', label: 'Quit'),
          ],
        ),
      );
    } catch (_) {}
  }

  bool _handleKeyEvent(KeyEvent event) {
    if (widget.controller.muteShortcut.matches(event)) {
      widget.controller.toggleMuteAudio();
      return true;
    }
    if (widget.controller.freezeShortcut.matches(event)) {
      widget.controller.toggleFreeze();
      return true;
    }
    return false;
  }

  @override
  void onWindowClose() async {
    if (widget.controller.minimizeToTray) {
      await windowManager.hide();
    } else {
      await windowManager.destroy();
    }
  }

  @override
  void onTrayIconMouseDown() {
    windowManager.show();
    windowManager.focus();
  }

  @override
  void onTrayMenuItemClick(MenuItem menuItem) {
    if (menuItem.key == 'show') {
      windowManager.show();
      windowManager.focus();
    } else if (menuItem.key == 'exit') {
      windowManager.destroy();
    }
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleKeyEvent);
    if (_isDesktopHost) {
      windowManager.removeListener(this);
      trayManager.removeListener(this);
    }
    super.dispose();
  }

  Widget _navItem({
    required BuildContext context,
    required int index,
    required IconData icon,
    required String label,
    required bool selected,
  }) {
    final colors = AppThemeColors.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
      child: InkWell(
        borderRadius: BorderRadius.circular(6),
        onTap: () => widget.controller.selectTab(index),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: selected ? colors.surfaceHighlight : Colors.transparent,
            borderRadius: BorderRadius.circular(6),
            border: Border.all(
              color: selected ? colors.borderSmoke : Colors.transparent,
            ),
          ),
          child: Row(
            children: [
              Icon(
                icon,
                size: 18,
                color: selected ? colors.primaryAccent : colors.textMuted,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  label,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: selected ? colors.textMain : colors.textBody,
                    fontSize: 13,
                    fontWeight: selected
                        ? KoeStreamTheme.weightW510
                        : KoeStreamTheme.weightRegular,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context);

    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final tab = widget.controller.selectedTabIndex;
        final body = switch (tab) {
          0 => DevicesScreen(controller: widget.controller),
          1 => AvMonitorScreen(controller: widget.controller),
          2 => FileShareScreen(
              hasConnectedPeer: widget.controller.isConnected,
              peerLabel: widget.controller.connectedEndpoint,
              activeTransfer: widget.controller.activeTransfer,
              confirmBeforeReceiving: widget.controller.confirmIncomingTransfers,
              onConfirmChanged: widget.controller.setConfirmIncomingTransfers,
              onSendClipboard: widget.controller.sendClipboard,
              onCancelTransfer: widget.controller.cancelTransfer,
            ),
          _ => SettingsScreen(
              prefsController: widget.prefsController,
              controller: widget.controller,
            ),
        };

        return Scaffold(
          backgroundColor: colors.canvas,
          body: Row(
            children: [
              Container(
                width: 220,
                decoration: BoxDecoration(
                  color: colors.surface,
                  border: Border(right: BorderSide(color: colors.border)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 20, 16, 20),
                      child: Row(
                        children: [
                          Icon(
                            Icons.graphic_eq_rounded,
                            size: 20,
                            color: colors.primaryAccent,
                          ),
                          const SizedBox(width: 8),
                          Text(
                            i18n.tr('app_name'),
                            style: TextStyle(
                              color: colors.textMain,
                              fontSize: 16,
                              fontWeight: KoeStreamTheme.weightW590,
                              letterSpacing: -0.2,
                            ),
                          ),
                        ],
                      ),
                    ),
                    _navItem(
                      context: context,
                      index: 0,
                      icon: Icons.devices_rounded,
                      label: i18n.tr('nav_studio'),
                      selected: tab == 0,
                    ),
                    _navItem(
                      context: context,
                      index: 1,
                      icon: Icons.monitor_heart_outlined,
                      label: i18n.tr('nav_av_test'),
                      selected: tab == 1,
                    ),
                    _navItem(
                      context: context,
                      index: 2,
                      icon: Icons.swap_horiz_rounded,
                      label: i18n.tr('nav_file_share'),
                      selected: tab == 2,
                    ),
                    _navItem(
                      context: context,
                      index: 3,
                      icon: Icons.settings_outlined,
                      label: i18n.tr('nav_settings'),
                      selected: tab == 3,
                    ),
                    const Spacer(),
                    Padding(
                      padding: const EdgeInsets.all(16),
                      child: Text(
                        widget.controller.identity?.fingerprint ?? 'PQC Ready',
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontFamily: KoeStreamTheme.monoFontFamily,
                          fontSize: 10,
                          color: colors.textAsh,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(child: body),
            ],
          ),
        );
      },
    );
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';
import '../../core/bridge/desktop_controller.dart';
import '../../core/i18n/app_localizations.dart';
import '../../core/theme/koestream_theme.dart';
import '../av_monitor/audio_monitor_screen.dart';
import '../av_monitor/av_monitor_screen.dart';
import '../file_share/file_share_screen.dart';
import '../settings/settings_screen.dart';
import '../settings/virtual_mic_guide_dialog.dart';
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

class _DesktopShellState extends State<DesktopShell> {
  Window? _window;
  ListenerId? _windowListenerId;
  TrayIcon? _trayIcon;
  ListenerId? _trayListenerId;
  Menu? _trayMenu;
  MenuItem? _showMenuItem;
  ListenerId? _showMenuListenerId;
  MenuItem? _audioMenuItem;
  ListenerId? _audioMenuListenerId;
  MenuItem? _videoMenuItem;
  ListenerId? _videoMenuListenerId;
  MenuItem? _dictationMenuItem;
  ListenerId? _dictationMenuListenerId;
  MenuItem? _exitMenuItem;
  ListenerId? _exitMenuListenerId;
  bool _allowClose = false;
  bool? _lastTrayAudioMuted;
  bool? _lastTrayFreezeVideo;
  bool? _lastTrayDictationListening;
  String? _lastTrayLocale;
  int _lastClipboardSeq = 0;
  int _lastCompletedTransferSeq = 0;
  int _lastVirtualMicGuideSeq = 0;
  String? _promptedTransferId;
  Timer? _dropPollTimer;
  Timer? _hotkeyPollTimer;
  Timer? _windowBoundsTimer;
  ffi.Pointer<ffi.Uint8> Function()? _getDroppedPtr;
  int Function()? _getDroppedLen;
  void Function()? _clearDropped;

  bool get _isDesktopHost =>
      !kIsWeb &&
      (Platform.isWindows || Platform.isLinux || Platform.isMacOS) &&
      !Platform.environment.containsKey('FLUTTER_TEST');

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_handleKeyEvent);
    widget.controller.addListener(_onControllerStateChanged);
    widget.controller.dictationController.addListener(_onControllerStateChanged);
    widget.prefsController.addListener(_onControllerStateChanged);
    widget.controller.initialize();
    if (_isDesktopHost) {
      _initWindowAndTray();
      if (Platform.isWindows) {
        _initWin32DropPoller();
        _hotkeyPollTimer = Timer.periodic(
          const Duration(milliseconds: 120),
          (_) => widget.controller.dictationController.pollGlobalHotkey(),
        );
      }
    }
  }

  void _initWin32DropPoller() {
    try {
      final exe = ffi.DynamicLibrary.executable();
      _getDroppedPtr = exe.lookupFunction<
          ffi.Pointer<ffi.Uint8> Function(),
          ffi.Pointer<ffi.Uint8> Function()>('koestream_get_dropped_files_ptr');
      _getDroppedLen = exe.lookupFunction<ffi.Int32 Function(), int Function()>(
        'koestream_get_dropped_files_len',
      );
      _clearDropped = exe.lookupFunction<ffi.Void Function(), void Function()>(
        'koestream_clear_dropped_files',
      );
      _dropPollTimer = Timer.periodic(
        const Duration(milliseconds: 250),
        (_) => _pollDroppedFiles(),
      );
    } catch (_) {}
  }

  Future<void> _pollDroppedFiles() async {
    final lenFn = _getDroppedLen;
    final ptrFn = _getDroppedPtr;
    final clearFn = _clearDropped;
    if (lenFn == null || ptrFn == null || clearFn == null || !mounted) return;
    final len = lenFn();
    if (len <= 0) return;
    final ptr = ptrFn();
    if (ptr == ffi.nullptr) {
      clearFn();
      return;
    }
    final raw = utf8.decode(ptr.asTypedList(len), allowMalformed: true);
    clearFn();
    final paths = raw
        .split(RegExp(r'\r?\n'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    if (paths.isEmpty) return;

    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context);
    await widget.controller.selectTab(3);
    final err = await widget.controller.sendFiles(paths);
    if (!mounted) return;
    final low = (err ?? '').toLowerCase();
    final msg = err == null
        ? i18n.tr('file_share_sent_notice')
        : (low.contains('transfer_declined_by_peer') || low.contains('declined'))
            ? i18n.tr('transfer_declined_notice')
            : (low.contains('transfer cancelled') || low.contains('canceled'))
                ? i18n.tr('transfer_cancelled_notice')
                : err;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: err == null ? colors.pulseGreen : colors.coralRed,
      ),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_isDesktopHost) {
      _syncTrayMenuLabels();
    }
  }

  void _onControllerStateChanged() {
    if (!mounted) return;
    if (_isDesktopHost) {
      _syncTrayMenuLabels();
    }
    final i18n = AppLocalizations.of(context);

    final seq = widget.controller.clipboardNoticeSeq;
    if (seq != _lastClipboardSeq) {
      _lastClipboardSeq = seq;
      final notice = widget.controller.lastClipboardNotice;
      if (notice != null) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(
            content: Text(
              '${i18n.tr('clipboard_received_notice')} ${notice.peerName}',
            ),
          ),
        );
      }
    }

    final guideSeq = widget.controller.firstConnectGuideSeq;
    if (guideSeq != _lastVirtualMicGuideSeq) {
      _lastVirtualMicGuideSeq = guideSeq;
      if (!kIsWeb &&
          Platform.isWindows &&
          !Platform.environment.containsKey('FLUTTER_TEST')) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            VirtualMicGuideDialog.show(context, widget.controller);
          }
        });
      }
    }

    final active = widget.controller.activeTransfer;
    if (active != null &&
        active.direction == 'receiving' &&
        active.state == 'awaiting_confirmation' &&
        active.transferId != _promptedTransferId) {
      _promptedTransferId = active.transferId;
      _showIncomingTransferDialog(active);
    } else if (active == null) {
      _promptedTransferId = null;
    }

    final doneSeq = widget.controller.completedTransferSeq;
    if (doneSeq != _lastCompletedTransferSeq) {
      _lastCompletedTransferSeq = doneSeq;
      final done = widget.controller.lastCompletedTransfer;
      if (done != null && done.direction == 'receiving') {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(
            content: Text(
              '${i18n.tr('transfer_completed_received')} ${done.peerName}: ${done.currentFileName}',
            ),
            action: SnackBarAction(
              label: i18n.tr('open_downloads_btn'),
              onPressed: widget.controller.openDownloadsFolder,
            ),
          ),
        );
      }
    }
  }

  String _formatBytes(BigInt bytes) {
    final b = bytes.toDouble();
    if (b >= 1024 * 1024) return '${(b / (1024 * 1024)).toStringAsFixed(1)} MB';
    if (b >= 1024) return '${(b / 1024).toStringAsFixed(0)} KB';
    return '${bytes.toInt()} B';
  }

  void _showIncomingTransferDialog(dynamic transfer) {
    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context);
    final size = _formatBytes(transfer.totalBytes as BigInt);
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: Text(i18n.tr('incoming_transfer_dialog_title')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              i18n.tr(
                'incoming_transfer_prompt',
                params: {
                  'peer': transfer.peerName as String,
                  'file': transfer.currentFileName as String,
                  'size': size,
                },
              ),
              style: TextStyle(color: colors.textMain, fontSize: 13.5),
            ),
            const SizedBox(height: 8),
            Text(
              i18n.tr('file_share_dest_desktop'),
              style: TextStyle(color: colors.textMuted, fontSize: 11.5),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.of(ctx).pop();
              widget.controller
                  .respondIncomingTransfer(transfer.transferId as String, false);
            },
            child: Text(
              i18n.tr('incoming_transfer_reject'),
              style: TextStyle(color: colors.coralRed),
            ),
          ),
          FilledButton(
            onPressed: () {
              Navigator.of(ctx).pop();
              widget.controller
                  .respondIncomingTransfer(transfer.transferId as String, true);
            },
            child: Text(i18n.tr('incoming_transfer_accept')),
          ),
        ],
      ),
    );
  }

  void _syncTrayMenuLabels() {
    final trayIcon = _trayIcon;
    final menu = _trayMenu;
    if (trayIcon == null || menu == null || !mounted) return;

    final i18n = AppLocalizations.of(context);
    final muted = widget.controller.audioMuted;
    final frozen = widget.controller.freezeVideo;
    final dictating = widget.controller.dictationController.isListening;
    final lang = i18n.locale.languageCode;

    if (_lastTrayAudioMuted == muted &&
        _lastTrayFreezeVideo == frozen &&
        _lastTrayDictationListening == dictating &&
        _lastTrayLocale == lang) {
      return;
    }

    _lastTrayAudioMuted = muted;
    _lastTrayFreezeVideo = frozen;
    _lastTrayDictationListening = dictating;
    _lastTrayLocale = lang;

    try {
      _showMenuItem?.label = i18n.tr('tray_show');
      _audioMenuItem?.label =
          i18n.tr(muted ? 'tray_unmute_audio' : 'tray_mute_audio');
      _videoMenuItem?.label =
          i18n.tr(frozen ? 'tray_show_video' : 'tray_hide_video');
      _dictationMenuItem?.label = i18n.tr(
        dictating ? 'tray_stop_dictation' : 'tray_start_dictation',
      );
      _exitMenuItem?.label = i18n.tr('tray_quit');
      trayIcon.setContextMenu(menu);
    } catch (_) {}
  }

  void _restoreAndFocusWindow() {
    final window = _window ?? WindowManager.instance.getCurrent();
    if (window == null) return;
    _window = window;
    window.show();
    if (window.isMinimized) {
      window.restore();
    }
    window.focus();
  }

  void _exitApplication() {
    final window = _window ?? WindowManager.instance.getCurrent();
    _allowClose = true;
    _teardownTray();
    window?.close();
  }

  void _teardownTray() {
    final trayIcon = _trayIcon;
    if (trayIcon != null) {
      if (_trayListenerId != null) {
        trayIcon.removeListener(_trayListenerId!);
        _trayListenerId = null;
      }
      trayIcon.setVisible(false);
      trayIcon.dispose();
      _trayIcon = null;
    }
    _trayMenu = null;
    final showItem = _showMenuItem;
    if (showItem != null && _showMenuListenerId != null) {
      showItem.removeListener(_showMenuListenerId!);
      _showMenuListenerId = null;
    }
    _showMenuItem = null;
    final audioItem = _audioMenuItem;
    if (audioItem != null && _audioMenuListenerId != null) {
      audioItem.removeListener(_audioMenuListenerId!);
      _audioMenuListenerId = null;
    }
    _audioMenuItem = null;
    final videoItem = _videoMenuItem;
    if (videoItem != null && _videoMenuListenerId != null) {
      videoItem.removeListener(_videoMenuListenerId!);
      _videoMenuListenerId = null;
    }
    _videoMenuItem = null;
    final dictItem = _dictationMenuItem;
    if (dictItem != null && _dictationMenuListenerId != null) {
      dictItem.removeListener(_dictationMenuListenerId!);
      _dictationMenuListenerId = null;
    }
    _dictationMenuItem = null;
    final exitItem = _exitMenuItem;
    if (exitItem != null && _exitMenuListenerId != null) {
      exitItem.removeListener(_exitMenuListenerId!);
      _exitMenuListenerId = null;
    }
    _exitMenuItem = null;
  }

  void _initWindowAndTray() {
    try {
      final window = WindowManager.instance.getCurrent();
      _window = window;
      if (window != null) {
        _windowListenerId = window.addListener((event) {
          if (event is WindowCloseRequestedEvent) {
            if (_allowClose) {
              return;
            }
            if (widget.controller.minimizeToTray) {
              event.request.cancel();
              window.hide();
            } else {
              _teardownTray();
            }
          } else if (event is WindowMaximizedEvent) {
            widget.controller.updateWindowGeometry(maximized: true);
          } else if (event is WindowRestoredEvent) {
            widget.controller.updateWindowGeometry(maximized: false);
          } else if (event is WindowResizedEvent) {
            if (!window.isMaximized && !window.isMinimized) {
              _windowBoundsTimer?.cancel();
              _windowBoundsTimer = Timer(
                const Duration(milliseconds: 400),
                () {
                  final sz = window.size;
                  widget.controller.updateWindowGeometry(
                    width: sz.width,
                    height: sz.height,
                    maximized: false,
                  );
                },
              );
            }
          }
        });
      }

      final trayIcon = TrayIcon.create();
      if (trayIcon == null) return;
      _trayIcon = trayIcon;

      final iconAsset = Platform.isWindows
          ? 'windows/runner/resources/app_icon.ico'
          : 'assets/icon.png';
      trayIcon.icon = ImageAsset.fromAsset(iconAsset);
      trayIcon.setTooltip('KoeStream');

      final menu = Menu.create();
      if (menu != null) {
        _trayMenu = menu;

        final showItem = MenuItem.createWithLabelAndType(
          'Show KoeStream',
          MenuItemType.normal,
        );
        if (showItem != null) {
          _showMenuItem = showItem;
          _showMenuListenerId = showItem.addListener((event) {
            if (event is MenuItemClickedEvent) {
              _restoreAndFocusWindow();
            }
          });
          menu.addItem(showItem);
        }

        menu.addSeparator();

        final audioItem = MenuItem.createWithLabelAndType(
          'Mute Microphone',
          MenuItemType.normal,
        );
        if (audioItem != null) {
          _audioMenuItem = audioItem;
          _audioMenuListenerId = audioItem.addListener((event) {
            if (event is MenuItemClickedEvent) {
              widget.controller.toggleMuteAudio();
            }
          });
          menu.addItem(audioItem);
        }

        final videoItem = MenuItem.createWithLabelAndType(
          'Pause / Hide Camera',
          MenuItemType.normal,
        );
        if (videoItem != null) {
          _videoMenuItem = videoItem;
          _videoMenuListenerId = videoItem.addListener((event) {
            if (event is MenuItemClickedEvent) {
              widget.controller.toggleFreeze();
            }
          });
          menu.addItem(videoItem);
        }

        final dictItem = MenuItem.createWithLabelAndType(
          'Start Dictation',
          MenuItemType.normal,
        );
        if (dictItem != null) {
          _dictationMenuItem = dictItem;
          _dictationMenuListenerId = dictItem.addListener((event) {
            if (event is MenuItemClickedEvent) {
              unawaited(widget.controller.dictationController.toggleListening());
            }
          });
          menu.addItem(dictItem);
        }

        menu.addSeparator();

        final exitItem = MenuItem.createWithLabelAndType(
          'Quit KoeStream',
          MenuItemType.normal,
        );
        if (exitItem != null) {
          _exitMenuItem = exitItem;
          _exitMenuListenerId = exitItem.addListener((event) {
            if (event is MenuItemClickedEvent) {
              _exitApplication();
            }
          });
          menu.addItem(exitItem);
        }

        trayIcon.setContextMenu(menu);
        trayIcon.setContextMenuTrigger(ContextMenuTrigger.rightClicked);
      }

      _trayListenerId = trayIcon.addListener((event) {
        if (event is TrayIconClickedEvent ||
            event is TrayIconDoubleClickedEvent) {
          _restoreAndFocusWindow();
        }
      });
      trayIcon.setVisible(true);
    } catch (_) {}
  }

  bool _handleKeyEvent(KeyEvent event) {
    if (widget.controller.dictationShortcut.matches(event)) {
      unawaited(widget.controller.dictationController.toggleListening());
      return true;
    }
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
  void dispose() {
    _windowBoundsTimer?.cancel();
    _hotkeyPollTimer?.cancel();
    _dropPollTimer?.cancel();
    HardwareKeyboard.instance.removeHandler(_handleKeyEvent);
    widget.controller.removeListener(_onControllerStateChanged);
    widget.controller.dictationController
        .removeListener(_onControllerStateChanged);
    widget.prefsController.removeListener(_onControllerStateChanged);
    if (_isDesktopHost) {
      final window = _window;
      if (window != null && _windowListenerId != null) {
        window.removeListener(_windowListenerId!);
        _windowListenerId = null;
      }
      _teardownTray();
    }
    super.dispose();
  }

  Widget _navItem({
    required BuildContext context,
    required int index,
    required IconData icon,
    required String label,
    required bool selected,
    required bool collapsed,
  }) {
    final colors = AppThemeColors.of(context);
    final tile = InkWell(
      onTap: () => widget.controller.selectTab(index),
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: collapsed ? 0 : 18,
          vertical: 13,
        ),
        decoration: BoxDecoration(
          color: selected
              ? colors.surfaceHighlight.withValues(alpha: 0.65)
              : Colors.transparent,
          border: Border(
            left: BorderSide(
              color: selected ? colors.primaryAccent : Colors.transparent,
              width: 2,
            ),
            bottom: BorderSide(color: colors.border.withValues(alpha: 0.5)),
          ),
        ),
        child: collapsed
            ? Center(
                child: Icon(
                  icon,
                  size: 18,
                  color: selected ? colors.primaryAccent : colors.textMuted,
                ),
              )
            : Row(
                children: [
                  Icon(
                    icon,
                    size: 17,
                    color: selected ? colors.primaryAccent : colors.textMuted,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      label,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: selected ? colors.textMain : colors.textBody,
                        fontSize: 13,
                        fontWeight: selected
                            ? KoeStreamTheme.weightW590
                            : KoeStreamTheme.weightRegular,
                      ),
                    ),
                  ),
                ],
              ),
      ),
    );
    return collapsed ? Tooltip(message: label, child: tile) : tile;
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
          2 => AudioMonitorScreen(controller: widget.controller),
          3 => FileShareScreen(
              hasConnectedPeer: widget.controller.canShareFiles,
              peerLabel: widget.controller.fileShareTargetLabel,
              activeTransfer: widget.controller.activeTransfer,
              lastCompletedTransfer: widget.controller.lastCompletedTransfer,
              onDismissCompleted: widget.controller.dismissLastCompletedTransfer,
              onOpenDownloads: widget.controller.openDownloadsFolder,
              downloadsHint: i18n.tr('file_share_dest_desktop'),
              showDropHint: true,
              onSendClipboard: widget.controller.sendClipboard,
              onCancelTransfer: widget.controller.cancelTransfer,
              onPickFiles: widget.controller.pickAndSendFiles,
              onPickFolder: widget.controller.pickAndSendFolder,
            ),
          _ => SettingsScreen(
              prefsController: widget.prefsController,
              controller: widget.controller,
            ),
        };

        final collapsed = widget.controller.sidebarCollapsed;
        return Scaffold(
          backgroundColor: colors.canvas,
          body: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 160),
                curve: Curves.easeOutCubic,
                width: collapsed ? 64 : 220,
                clipBehavior: Clip.hardEdge,
                decoration: BoxDecoration(
                  color: colors.surface,
                  border: Border(right: BorderSide(color: colors.border)),
                ),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final showCompact = collapsed || constraints.maxWidth < 130;
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: EdgeInsets.fromLTRB(
                            showCompact ? 8 : 18,
                            16,
                            showCompact ? 8 : 8,
                            16,
                          ),
                          child: showCompact
                              ? Center(
                                  child: IconButton(
                                    key: const Key('sidebar_toggle_btn'),
                                    tooltip: i18n.tr('sidebar_expand'),
                                    onPressed: widget.controller.toggleSidebar,
                                    icon: Icon(
                                      Icons.chevron_right_rounded,
                                      size: 20,
                                      color: colors.textMuted,
                                    ),
                                  ),
                                )
                              : Row(
                                  children: [
                                    Icon(
                                      Icons.graphic_eq_rounded,
                                      size: 20,
                                      color: colors.primaryAccent,
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        i18n.tr('app_name'),
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: colors.textMain,
                                          fontSize: 16,
                                          fontWeight: KoeStreamTheme.weightW590,
                                          letterSpacing: -0.2,
                                        ),
                                      ),
                                    ),
                                    IconButton(
                                      key: const Key('sidebar_toggle_btn'),
                                      tooltip: i18n.tr('sidebar_collapse'),
                                      onPressed: widget.controller.toggleSidebar,
                                      icon: Icon(
                                        Icons.chevron_left_rounded,
                                        size: 18,
                                        color: colors.textMuted,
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
                          collapsed: showCompact,
                        ),
                        _navItem(
                          context: context,
                          index: 1,
                          icon: Icons.videocam_outlined,
                          label: i18n.tr('nav_video'),
                          selected: tab == 1,
                          collapsed: showCompact,
                        ),
                        _navItem(
                          context: context,
                          index: 2,
                          icon: Icons.mic_none_rounded,
                          label: i18n.tr('nav_audio'),
                          selected: tab == 2,
                          collapsed: showCompact,
                        ),
                        _navItem(
                          context: context,
                          index: 3,
                          icon: Icons.swap_horiz_rounded,
                          label: i18n.tr('nav_file_share'),
                          selected: tab == 3,
                          collapsed: showCompact,
                        ),
                        _navItem(
                          context: context,
                          index: 4,
                          icon: Icons.settings_outlined,
                          label: i18n.tr('nav_settings'),
                          selected: tab == 4,
                          collapsed: showCompact,
                        ),
                        const Spacer(),
                        Padding(
                          padding: const EdgeInsets.all(14),
                          child: showCompact
                              ? Tooltip(
                                  message:
                                      widget.controller.identity?.fingerprint ??
                                          'PQC Ready',
                                  child: Icon(
                                    Icons.verified_user_outlined,
                                    size: 16,
                                    color: colors.textAsh,
                                  ),
                                )
                              : Text(
                                  widget.controller.identity?.fingerprint ??
                                      'PQC Ready',
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontFamily: KoeStreamTheme.monoFontFamily,
                                    fontSize: 10,
                                    color: colors.textAsh,
                                  ),
                                ),
                        ),
                      ],
                    );
                  },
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

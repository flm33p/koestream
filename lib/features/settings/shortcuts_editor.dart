import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../core/i18n/app_localizations.dart';
import '../../core/theme/koe_hairline_controls.dart';
import '../../core/theme/koestream_theme.dart';

/// Customizable global keyboard shortcut binding.
class AppShortcutBinding {
  final bool ctrl;
  final bool alt;
  final bool shift;
  final LogicalKeyboardKey key;
  final String keyLabel;

  const AppShortcutBinding({
    this.ctrl = true,
    this.alt = true,
    this.shift = false,
    required this.key,
    required this.keyLabel,
  });

  AppShortcutBinding copyWith({
    bool? ctrl,
    bool? alt,
    bool? shift,
    LogicalKeyboardKey? key,
    String? keyLabel,
  }) {
    return AppShortcutBinding(
      ctrl: ctrl ?? this.ctrl,
      alt: alt ?? this.alt,
      shift: shift ?? this.shift,
      key: key ?? this.key,
      keyLabel: keyLabel ?? this.keyLabel,
    );
  }

  bool matches(KeyEvent event) {
    if (event is! KeyDownEvent) return false;
    final keys = HardwareKeyboard.instance;
    return ctrl == keys.isControlPressed &&
        alt == keys.isAltPressed &&
        shift == keys.isShiftPressed &&
        event.logicalKey == key;
  }

  String displayString() {
    final parts = <String>[];
    if (ctrl) parts.add('Ctrl');
    if (alt) parts.add('Alt');
    if (shift) parts.add('Shift');
    parts.add(keyLabel);
    return parts.join(' + ');
  }

  /// Win32 `RegisterHotKey` modifier bitmask (`MOD_ALT=1`, `MOD_CONTROL=2`, `MOD_SHIFT=4`).
  int toWin32Modifiers() =>
      (alt ? 0x0001 : 0) | (ctrl ? 0x0002 : 0) | (shift ? 0x0004 : 0);

  /// Win32 virtual-key code for `RegisterHotKey`.
  int toWin32Vk() {
    if (keyLabel.length == 1) {
      final code = keyLabel.toUpperCase().codeUnitAt(0);
      if (code >= 0x41 && code <= 0x5A) {
        return code;
      }
    }
    if (keyLabel.startsWith('F')) {
      final num = int.tryParse(keyLabel.substring(1));
      if (num != null && num >= 1 && num <= 10) {
        return 0x70 + (num - 1);
      }
    }
    return 0x44; // VK_D fallback
  }
}

const Map<String, LogicalKeyboardKey> kAvailableShortcutKeys = {
  'M': LogicalKeyboardKey.keyM,
  'V': LogicalKeyboardKey.keyV,
  'A': LogicalKeyboardKey.keyA,
  'B': LogicalKeyboardKey.keyB,
  'C': LogicalKeyboardKey.keyC,
  'D': LogicalKeyboardKey.keyD,
  'E': LogicalKeyboardKey.keyE,
  'F': LogicalKeyboardKey.keyF,
  'G': LogicalKeyboardKey.keyG,
  'H': LogicalKeyboardKey.keyH,
  'K': LogicalKeyboardKey.keyK,
  'L': LogicalKeyboardKey.keyL,
  'P': LogicalKeyboardKey.keyP,
  'R': LogicalKeyboardKey.keyR,
  'S': LogicalKeyboardKey.keyS,
  'T': LogicalKeyboardKey.keyT,
  'Z': LogicalKeyboardKey.keyZ,
  'F1': LogicalKeyboardKey.f1,
  'F2': LogicalKeyboardKey.f2,
  'F3': LogicalKeyboardKey.f3,
  'F4': LogicalKeyboardKey.f4,
  'F5': LogicalKeyboardKey.f5,
  'F6': LogicalKeyboardKey.f6,
  'F7': LogicalKeyboardKey.f7,
  'F8': LogicalKeyboardKey.f8,
  'F9': LogicalKeyboardKey.f9,
  'F10': LogicalKeyboardKey.f10,
};

/// Settings section displaying and editing global Mute / Freeze / Dictation shortcuts.
class ShortcutsEditor extends StatelessWidget {
  final AppShortcutBinding muteShortcut;
  final AppShortcutBinding freezeShortcut;
  final AppShortcutBinding dictationShortcut;
  final ValueChanged<AppShortcutBinding> onMuteChanged;
  final ValueChanged<AppShortcutBinding> onFreezeChanged;
  final ValueChanged<AppShortcutBinding> onDictationChanged;
  final bool? dictationGlobalEnabled;
  final ValueChanged<bool>? onDictationGlobalChanged;

  const ShortcutsEditor({
    super.key,
    required this.muteShortcut,
    required this.freezeShortcut,
    required this.dictationShortcut,
    required this.onMuteChanged,
    required this.onFreezeChanged,
    required this.onDictationChanged,
    this.dictationGlobalEnabled,
    this.onDictationGlobalChanged,
  });

  void _editShortcut(
    BuildContext context, {
    required String label,
    required AppShortcutBinding current,
    required ValueChanged<AppShortcutBinding> onSave,
  }) {
    final i18n = AppLocalizations.of(context);
    bool ctrl = current.ctrl;
    bool alt = current.alt;
    bool shift = current.shift;
    String selectedKey = kAvailableShortcutKeys.containsKey(current.keyLabel)
        ? current.keyLabel
        : 'M';

    showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) => AlertDialog(
          title: Text('${i18n.tr('settings_edit_shortcut_title')}: $label'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                children: [
                  FilterChip(
                    label: const Text('Ctrl'),
                    selected: ctrl,
                    onSelected: (v) => setState(() => ctrl = v),
                  ),
                  FilterChip(
                    label: const Text('Alt'),
                    selected: alt,
                    onSelected: (v) => setState(() => alt = v),
                  ),
                  FilterChip(
                    label: const Text('Shift'),
                    selected: shift,
                    onSelected: (v) => setState(() => shift = v),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              DropdownButtonFormField<String>(
                initialValue: selectedKey,
                decoration: InputDecoration(
                  labelText: i18n.tr('settings_edit_shortcut_key'),
                ),
                items: kAvailableShortcutKeys.keys
                    .map((k) => DropdownMenuItem(value: k, child: Text(k)))
                    .toList(),
                onChanged: (v) {
                  if (v != null) setState(() => selectedKey = v);
                },
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(i18n.tr('cancel_btn')),
            ),
            FilledButton(
              onPressed: () {
                onSave(AppShortcutBinding(
                  ctrl: ctrl,
                  alt: alt,
                  shift: shift,
                  key: kAvailableShortcutKeys[selectedKey]!,
                  keyLabel: selectedKey,
                ));
                Navigator.pop(ctx);
              },
              child: Text(i18n.tr('settings_edit_shortcut_save')),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context);

    Widget row(
      String label,
      AppShortcutBinding binding,
      ValueChanged<AppShortcutBinding> onSave, {
      Key? buttonKey,
    }) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: TextStyle(color: colors.textBody, fontSize: 13),
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: colors.surfaceElevated,
                borderRadius: BorderRadius.circular(4),
                border: Border.all(color: colors.border),
              ),
              child: Text(
                binding.displayString(),
                style: TextStyle(
                  fontFamily: KoeStreamTheme.monoFontFamily,
                  fontSize: 12,
                  color: colors.textMain,
                ),
              ),
            ),
            const SizedBox(width: 8),
            OutlinedButton(
              key: buttonKey,
              onPressed: () => _editShortcut(context, label: label, current: binding, onSave: onSave),
              child: Text(i18n.tr('settings_change_shortcut'), style: const TextStyle(fontSize: 12)),
            ),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        KoeSectionHeader(title: i18n.tr('settings_shortcuts_title')),
        const SizedBox(height: 8),
        row(i18n.tr('settings_shortcut_mute'), muteShortcut, onMuteChanged),
        Divider(color: colors.border, height: 1),
        row(i18n.tr('settings_shortcut_freeze'), freezeShortcut, onFreezeChanged),
        Divider(color: colors.border, height: 1),
        row(
          i18n.tr('settings_shortcut_dictation'),
          dictationShortcut,
          onDictationChanged,
          buttonKey: const Key('change_dictation_shortcut_btn'),
        ),
        if (onDictationGlobalChanged != null) ...[
          Divider(color: colors.border, height: 1),
          KoeHairlineSwitch(
            key: const Key('stt_global_hotkey_switch'),
            title: i18n.tr('stt_global_hotkey_title'),
            subtitle: i18n.tr(
              'stt_global_hotkey_desc',
              params: {'shortcut': dictationShortcut.displayString()},
            ),
            value: dictationGlobalEnabled ?? true,
            onChanged: onDictationGlobalChanged!,
          ),
        ],
      ],
    );
  }
}

import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../core/i18n/app_localizations.dart';
import '../../core/stt/dictation_controller.dart';
import '../../core/stt/stt_catalog.dart';
import '../../core/theme/koe_hairline_controls.dart';
import '../../core/theme/koestream_theme.dart';

/// Optional offline local speech-to-text dictation panel for Desktop.
/// Streams phone PCM audio directly from Rust (works without VB-CABLE).
class LocalDictationPanel extends StatelessWidget {
  final DictationController controller;
  final bool isConnected;

  const LocalDictationPanel({
    super.key,
    required this.controller,
    required this.isConnected,
  });

  String _statusLabel(AppLocalizations i18n, DictationController c) {
    if (c.busyTranscribing) return i18n.tr('stt_status_transcribing');
    return switch (c.state) {
      DictationState.idle => i18n.tr('stt_status_not_downloaded'),
      DictationState.downloading => i18n.tr('stt_status_downloading'),
      DictationState.loading => i18n.tr('stt_status_loading'),
      DictationState.ready => i18n.tr('stt_status_ready'),
      DictationState.listening => i18n.tr('stt_status_listening'),
      DictationState.error => i18n.tr('stt_status_error'),
    };
  }

  Color _statusColor(AppThemeColors colors, DictationController c) {
    if (c.busyTranscribing) return colors.primaryAccent;
    return switch (c.state) {
      DictationState.listening => colors.pulseGreen,
      DictationState.ready => colors.signalTeal,
      DictationState.downloading || DictationState.loading => colors.primaryAccent,
      DictationState.error => colors.coralRed,
      DictationState.idle => colors.textAsh,
    };
  }

  String _errorMessage(AppLocalizations i18n, DictationController c) {
    return switch (c.errorCode) {
      'sha256_mismatch' => i18n.tr('stt_error_sha256'),
      'network_error' => i18n.tr('stt_error_network'),
      'extract_failed' => i18n.tr('stt_error_extract'),
      _ => c.errorDetail ?? i18n.tr('stt_error_generic'),
    };
  }

  @override
  Widget build(BuildContext context) {
    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context);
    final isWindows = !kIsWeb && Platform.isWindows;

    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final model = controller.selectedModel;
        final installed = controller.isSelectedModelInstalled;
        final isDownloading = controller.state == DictationState.downloading;
        final isLoading = controller.state == DictationState.loading;
        final progress = controller.downloadProgress;
        final transcript = controller.fullTranscript;

        return Container(
          key: const Key('local_dictation_panel'),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: colors.surface,
            border: Border.all(color: colors.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              KoeSectionHeader(
                title: i18n.tr('stt_section_title'),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        border: Border.all(color: colors.border),
                        borderRadius: BorderRadius.circular(2),
                      ),
                      child: Text(
                        i18n.tr(
                          'stt_profile_badge',
                          params: {
                            'license': model.license,
                            'size': '${model.sizeMb}',
                          },
                        ),
                        style: KoeStreamTheme.mono(
                          context: context,
                          fontSize: 10,
                          color: colors.textMuted,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      width: 6,
                      height: 6,
                      decoration: BoxDecoration(
                        color: _statusColor(colors, controller),
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      _statusLabel(i18n, controller),
                      style: KoeStreamTheme.mono(
                        context: context,
                        fontSize: 10.5,
                        color: _statusColor(colors, controller),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              KoeHairlineStrip<String>(
                key: const Key('stt_model_strip'),
                options: kSttModelCatalog.map((m) {
                  final hasPack = controller.installedModelIds.contains(m.id) &&
                      controller.runtimeInstalled;
                  return KoeStripOption(
                    value: m.id,
                    label:
                        '${hasPack ? "✓ " : ""}${m.displayName} · ${m.sizeMb} MB',
                  );
                }).toList(),
                selected: controller.selectedModelId,
                onSelected: controller.selectModel,
              ),
              const SizedBox(height: 12),
              if (isDownloading) ...[
                Text(
                  progress == null
                      ? i18n.tr('stt_preparing_download')
                      : i18n.tr(
                          progress.phase == 'runtime'
                              ? 'stt_downloading_runtime'
                              : progress.phase == 'extracting'
                                  ? 'stt_extracting_runtime'
                                  : progress.phase == 'verifying'
                                      ? 'stt_verifying_sha256'
                                      : 'stt_downloading_model',
                          params: {
                            'file': progress.currentFile,
                            'idx': '${progress.fileIndex}',
                            'total': '${progress.totalFiles}',
                          },
                        ),
                  style: TextStyle(color: colors.textMuted, fontSize: 12),
                ),
                const SizedBox(height: 8),
                LinearProgressIndicator(
                  value: (progress != null &&
                          progress.phase != 'verifying' &&
                          progress.phase != 'extracting' &&
                          progress.totalBytes > 0)
                      ? progress.fraction
                      : null,
                  minHeight: 6,
                  backgroundColor: colors.surfaceElevated,
                  color: colors.primaryAccent,
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    onPressed: controller.cancelDownload,
                    child: Text(i18n.tr('stt_cancel_btn')),
                  ),
                ),
              ] else if (!installed) ...[
                Text(
                  i18n.tr('stt_download_desc'),
                  style: TextStyle(
                    color: colors.textMuted,
                    fontSize: 12,
                    height: 1.35,
                  ),
                ),
                const SizedBox(height: 10),
                Align(
                  alignment: Alignment.centerLeft,
                  child: FilledButton.icon(
                    key: const Key('stt_download_btn'),
                    onPressed: () => controller.downloadAndActivate(model.id),
                    icon: const Icon(Icons.download_rounded, size: 16),
                    label: Text(i18n.tr('stt_download_enable_btn')),
                  ),
                ),
              ] else ...[
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    FilledButton.icon(
                      key: const Key('stt_toggle_btn'),
                      style: controller.isListening
                          ? FilledButton.styleFrom(
                              backgroundColor: colors.coralRed,
                            )
                          : null,
                      onPressed: isLoading
                          ? null
                          : (isConnected || controller.isListening
                              ? controller.toggleListening
                              : null),
                      icon: Icon(
                        controller.isListening
                            ? Icons.stop_rounded
                            : Icons.mic_rounded,
                        size: 16,
                      ),
                      label: Text(
                        controller.isListening
                            ? i18n.tr('stt_stop_btn')
                            : i18n.tr('stt_start_btn'),
                      ),
                    ),
                    Text(
                      isConnected || controller.isListening
                          ? i18n.tr('stt_shortcut_hint')
                          : i18n.tr('stt_connect_phone_hint'),
                      style: TextStyle(
                        color: colors.textMuted,
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                KoeHairlineSwitch(
                  key: const Key('stt_auto_type_switch'),
                  title: i18n.tr('stt_auto_type_title'),
                  subtitle: i18n.tr('stt_auto_type_desc'),
                  value: controller.typeIntoActiveWindow,
                  onChanged: controller.setTypeIntoActiveWindow,
                ),
                if (isWindows) ...[
                  Divider(color: colors.border, height: 1),
                  KoeHairlineSwitch(
                    key: const Key('stt_global_hotkey_switch'),
                    title: i18n.tr('stt_global_hotkey_title'),
                    subtitle: i18n.tr('stt_global_hotkey_desc'),
                    value: controller.globalHotkeyEnabled,
                    onChanged: controller.setGlobalHotkeyEnabled,
                  ),
                ],
                const SizedBox(height: 10),
                Container(
                  key: const Key('stt_transcript_box'),
                  width: double.infinity,
                  constraints: const BoxConstraints(minHeight: 74),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: colors.canvas,
                    border: Border.all(color: colors.border),
                  ),
                  child: SelectableText(
                    transcript.isEmpty
                        ? i18n.tr('stt_transcript_placeholder')
                        : transcript,
                    style: TextStyle(
                      color: transcript.isEmpty
                          ? colors.textAsh
                          : colors.textMain,
                      fontSize: 13,
                      height: 1.4,
                    ),
                  ),
                ),
                if (controller.copiedFallbackNotice) ...[
                  const SizedBox(height: 6),
                  Text(
                    i18n.tr('stt_linux_clipboard_fallback'),
                    style: TextStyle(color: colors.signalTeal, fontSize: 11.5),
                  ),
                ],
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  alignment: WrapAlignment.spaceBetween,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        OutlinedButton.icon(
                          key: const Key('stt_copy_btn'),
                          onPressed: transcript.isEmpty
                              ? null
                              : () {
                                  Clipboard.setData(
                                    ClipboardData(text: transcript),
                                  );
                                  ScaffoldMessenger.maybeOf(context)
                                      ?.showSnackBar(
                                    SnackBar(
                                      content: Text(i18n.tr('stt_copied_notice')),
                                    ),
                                  );
                                },
                          icon: const Icon(Icons.copy_rounded, size: 14),
                          label: Text(i18n.tr('stt_copy_btn')),
                        ),
                        const SizedBox(width: 8),
                        TextButton(
                          onPressed: transcript.isEmpty
                              ? null
                              : controller.clearTranscript,
                          child: Text(i18n.tr('stt_clear_btn')),
                        ),
                      ],
                    ),
                    TextButton.icon(
                      onPressed: controller.removeSelectedModel,
                      icon: Icon(
                        Icons.delete_outline_rounded,
                        size: 14,
                        color: colors.textMuted,
                      ),
                      label: Text(
                        i18n.tr('stt_remove_model_btn'),
                        style: TextStyle(
                          color: colors.textMuted,
                          fontSize: 11.5,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
              if (controller.errorCode != null) ...[
                const SizedBox(height: 10),
                Text(
                  _errorMessage(i18n, controller),
                  style: TextStyle(color: colors.coralRed, fontSize: 12),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

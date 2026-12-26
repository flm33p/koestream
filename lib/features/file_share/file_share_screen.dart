import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../core/bridge/koestream_client.dart';
import '../../core/i18n/app_localizations.dart';
import '../../core/theme/koestream_theme.dart';
import 'transfer_progress_banner.dart';

/// Shared Desktop/Mobile E2EE File & Clipboard view.
/// Always runs over TLS 1.3 PQC (`X25519MLKEM768`) regardless of media security mode.
class FileShareScreen extends StatelessWidget {
  final bool hasConnectedPeer;
  final String? peerLabel;
  final FfiTransferProgress? activeTransfer;
  final bool confirmBeforeReceiving;
  final ValueChanged<bool> onConfirmChanged;
  final ValueChanged<String> onSendClipboard;
  final VoidCallback onCancelTransfer;
  final Future<void> Function()? onPickFiles;
  final Future<void> Function()? onPickFolder;

  const FileShareScreen({
    super.key,
    required this.hasConnectedPeer,
    this.peerLabel,
    this.activeTransfer,
    required this.confirmBeforeReceiving,
    required this.onConfirmChanged,
    required this.onSendClipboard,
    required this.onCancelTransfer,
    this.onPickFiles,
    this.onPickFolder,
  });

  Future<void> _sendClipboard(BuildContext context) async {
    final i18n = AppLocalizations.of(context);
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text ?? '';
    if (text.trim().isEmpty) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(i18n.tr('clipboard_empty_notice'))),
        );
      }
      return;
    }
    onSendClipboard(text);
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(i18n.tr('clipboard_sent_notice'))),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context);

    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 10,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                i18n.tr('file_share_title'),
                style: TextStyle(
                  color: colors.textMain,
                  fontSize: 20,
                  fontWeight: KoeStreamTheme.weightW590,
                  letterSpacing: -0.24,
                ),
              ),
              Container(
                key: const Key('file_share_pqc_badge'),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: colors.pulseGreen.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(
                    color: colors.pulseGreen.withValues(alpha: 0.45),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.verified_user_outlined,
                      size: 13,
                      color: colors.pulseGreen,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      i18n.tr('file_share_always_pqc_badge'),
                      style: TextStyle(
                        fontFamily: KoeStreamTheme.monoFontFamily,
                        fontSize: 10,
                        color: colors.pulseGreen,
                        fontWeight: KoeStreamTheme.weightW510,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            i18n.tr('file_share_subtitle'),
            style: TextStyle(color: colors.textMuted, fontSize: 13),
          ),
          const SizedBox(height: 20),
          if (activeTransfer != null) ...[
            TransferProgressBanner(
              progress: activeTransfer!,
              onCancel: onCancelTransfer,
            ),
            const SizedBox(height: 16),
          ],
          Card(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                children: [
                  Icon(
                    Icons.folder_copy_outlined,
                    size: 36,
                    color: hasConnectedPeer ? colors.textBody : colors.textAsh,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    hasConnectedPeer
                        ? '${i18n.tr('file_share_target_device')}: ${peerLabel ?? ""}'
                        : i18n.tr('file_share_no_paired_target'),
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: colors.textMain,
                      fontSize: 14,
                      fontWeight: KoeStreamTheme.weightW510,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    i18n.tr('file_share_drag_drop_subtitle'),
                    textAlign: TextAlign.center,
                    style: TextStyle(color: colors.textMuted, fontSize: 12),
                  ),
                  const SizedBox(height: 20),
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    alignment: WrapAlignment.center,
                    children: [
                      FilledButton.icon(
                        onPressed: hasConnectedPeer ? onPickFiles : null,
                        icon: const Icon(Icons.attach_file_rounded, size: 16),
                        label: Text(i18n.tr('pick_files_btn')),
                      ),
                      OutlinedButton.icon(
                        onPressed: hasConnectedPeer ? onPickFolder : null,
                        icon: const Icon(Icons.folder_open_rounded, size: 16),
                        label: Text(i18n.tr('pick_folder_btn')),
                      ),
                      OutlinedButton.icon(
                        onPressed:
                            hasConnectedPeer ? () => _sendClipboard(context) : null,
                        icon: const Icon(Icons.content_paste_go_rounded, size: 16),
                        label: Text(i18n.tr('send_clipboard_btn')),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          Card(
            child: SwitchListTile(
              title: Text(
                i18n.tr('confirm_before_receiving_toggle'),
                style: TextStyle(color: colors.textBody, fontSize: 13),
              ),
              value: confirmBeforeReceiving,
              onChanged: onConfirmChanged,
            ),
          ),
        ],
      ),
    );
  }
}

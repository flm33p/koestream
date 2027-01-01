import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../core/bridge/koestream_client.dart';
import '../../core/i18n/app_localizations.dart';
import '../../core/theme/koe_hairline_controls.dart';
import '../../core/theme/koestream_theme.dart';
import 'transfer_progress_banner.dart';

/// Shared Desktop/Mobile E2EE File & Clipboard view.
/// Always runs over TLS 1.3 PQC (`X25519MLKEM768`) regardless of media security mode.
class FileShareScreen extends StatefulWidget {
  final bool hasConnectedPeer;
  final String? peerLabel;
  final FfiTransferProgress? activeTransfer;
  final FfiTransferProgress? lastCompletedTransfer;
  final String? lastSavedPath;
  final VoidCallback? onDismissCompleted;
  final VoidCallback? onOpenDownloads;
  final String? downloadsHint;
  final bool showDropHint;
  final String? initialClipboardText;
  final Future<String?> Function(String) onSendClipboard;
  final VoidCallback onCancelTransfer;
  final Future<String?> Function()? onPickFiles;
  final Future<String?> Function()? onPickFolder;

  const FileShareScreen({
    super.key,
    required this.hasConnectedPeer,
    this.peerLabel,
    this.activeTransfer,
    this.lastCompletedTransfer,
    this.lastSavedPath,
    this.onDismissCompleted,
    this.onOpenDownloads,
    this.downloadsHint,
    this.showDropHint = false,
    this.initialClipboardText,
    required this.onSendClipboard,
    required this.onCancelTransfer,
    this.onPickFiles,
    this.onPickFolder,
  });

  @override
  State<FileShareScreen> createState() => _FileShareScreenState();
}

class _FileShareScreenState extends State<FileShareScreen> {
  final TextEditingController _textController = TextEditingController();
  bool _sendingClipboard = false;
  bool _sendingFiles = false;

  @override
  void initState() {
    super.initState();
    final initial = widget.initialClipboardText;
    if (initial != null && initial.isNotEmpty) {
      _textController.text = initial;
    }
  }

  @override
  void dispose() {
    _textController.dispose();
    super.dispose();
  }

  String _localizeTransferError(AppLocalizations i18n, String raw) {
    final low = raw.toLowerCase();
    if (low.contains('transfer_declined_by_peer') || low.contains('declined')) {
      return i18n.tr('transfer_declined_notice');
    }
    if (low.contains('transfer cancelled') || low.contains('canceled')) {
      return i18n.tr('transfer_cancelled_notice');
    }
    return raw;
  }

  void _showResult(String? error, String successMessage) {
    if (!mounted) return;
    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          error == null ? successMessage : _localizeTransferError(i18n, error),
        ),
        backgroundColor: error == null ? colors.pulseGreen : colors.coralRed,
      ),
    );
  }

  Future<void> _pasteFromClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text ?? '';
    if (!mounted) return;
    if (text.isEmpty) {
      final i18n = AppLocalizations.of(context);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(i18n.tr('clipboard_empty_notice'))),
      );
      return;
    }
    setState(() {
      _textController.text = text;
      _textController.selection = TextSelection.collapsed(offset: text.length);
    });
  }

  Future<void> _sendClipboardText() async {
    final i18n = AppLocalizations.of(context);
    final text = _textController.text;
    if (text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(i18n.tr('clipboard_empty_notice'))),
      );
      return;
    }
    setState(() => _sendingClipboard = true);
    final error = await widget.onSendClipboard(text);
    if (!mounted) return;
    setState(() => _sendingClipboard = false);
    _showResult(error, i18n.tr('clipboard_sent_notice'));
  }

  Future<void> _runPick(Future<String?> Function()? picker) async {
    if (picker == null) return;
    final i18n = AppLocalizations.of(context);
    setState(() => _sendingFiles = true);
    final error = await picker();
    if (!mounted) return;
    setState(() => _sendingFiles = false);
    if (error != null && error.isNotEmpty) {
      _showResult(error, '');
    } else if (error == '') {
      // User cancelled picker cleanly.
    } else {
      _showResult(null, i18n.tr('file_share_sent_notice'));
    }
  }

  Widget _buildCompletedBanner(BuildContext context, FfiTransferProgress done) {
    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context);
    final isReceiving = done.direction == 'receiving';
    final pathLabel = widget.lastSavedPath ?? done.savedFilePath;
    final title = isReceiving
        ? '${i18n.tr('transfer_completed_received')} ${done.peerName}: ${done.currentFileName}'
        : '${i18n.tr('transfer_completed_sent')} ${done.peerName}: ${done.currentFileName}';

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: colors.pulseGreen.withValues(alpha: 0.06),
        border: Border(
          left: BorderSide(color: colors.pulseGreen, width: 2),
          top: BorderSide(color: colors.border),
          right: BorderSide(color: colors.border),
          bottom: BorderSide(color: colors.border),
        ),
      ),
      child: Row(
        children: [
          Icon(Icons.check_circle_outline_rounded,
              size: 16, color: colors.pulseGreen),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: colors.textMain,
                    fontSize: 12.5,
                    fontWeight: KoeStreamTheme.weightW510,
                  ),
                ),
                if (isReceiving && pathLabel != null && pathLabel.isNotEmpty)
                  Text(
                    pathLabel,
                    overflow: TextOverflow.ellipsis,
                    style: KoeStreamTheme.mono(
                      context: context,
                      fontSize: 10.5,
                      color: colors.textMuted,
                    ),
                  ),
              ],
            ),
          ),
          if (isReceiving && widget.onOpenDownloads != null)
            TextButton(
              onPressed: widget.onOpenDownloads,
              child: Text(
                i18n.tr('open_downloads_btn'),
                style: TextStyle(color: colors.primaryAccent, fontSize: 11.5),
              ),
            ),
          if (widget.onDismissCompleted != null)
            IconButton(
              visualDensity: VisualDensity.compact,
              icon: Icon(Icons.close_rounded, size: 16, color: colors.textAsh),
              onPressed: widget.onDismissCompleted,
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context);
    final canSend = widget.hasConnectedPeer && !_sendingFiles;
    final canSendText = widget.hasConnectedPeer && !_sendingClipboard;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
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
                  color: colors.pulseGreen.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(2),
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
          const SizedBox(height: 16),
          if (widget.activeTransfer != null) ...[
            TransferProgressBanner(
              progress: widget.activeTransfer!,
              onCancel: widget.onCancelTransfer,
            ),
            const SizedBox(height: 14),
          ] else if (widget.lastCompletedTransfer != null) ...[
            _buildCompletedBanner(context, widget.lastCompletedTransfer!),
            const SizedBox(height: 14),
          ],

          // Files & Folders (borderless hairline section)
          KoeSectionHeader(
            title: i18n.tr('file_share_files_section'),
            trailing: widget.hasConnectedPeer
                ? Text(
                    widget.peerLabel ?? '',
                    style: KoeStreamTheme.mono(
                      context: context,
                      fontSize: 11,
                      color: colors.pulseGreen,
                    ),
                  )
                : null,
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Icon(
                widget.hasConnectedPeer
                    ? Icons.link_rounded
                    : Icons.link_off_rounded,
                size: 18,
                color:
                    widget.hasConnectedPeer ? colors.pulseGreen : colors.textAsh,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  widget.hasConnectedPeer
                      ? '${i18n.tr('file_share_target_device')}: ${widget.peerLabel ?? ""}'
                      : i18n.tr('file_share_no_paired_target'),
                  style: TextStyle(
                    color: widget.hasConnectedPeer
                        ? colors.textMain
                        : colors.textMuted,
                    fontSize: 13.5,
                    fontWeight: KoeStreamTheme.weightW510,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                widget.downloadsHint ?? i18n.tr('file_share_drag_drop_subtitle'),
                style: TextStyle(color: colors.textMuted, fontSize: 12),
              ),
              if (widget.onOpenDownloads != null)
                TextButton.icon(
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: const Size(0, 28),
                  ),
                  onPressed: widget.onOpenDownloads,
                  icon: Icon(Icons.folder_open_rounded,
                      size: 14, color: colors.primaryAccent),
                  label: Text(
                    i18n.tr('open_downloads_btn'),
                    style: TextStyle(
                      color: colors.primaryAccent,
                      fontSize: 11.5,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              FilledButton.icon(
                key: const Key('pick_files_btn'),
                style: FilledButton.styleFrom(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                onPressed: canSend && widget.onPickFiles != null
                    ? () => _runPick(widget.onPickFiles)
                    : null,
                icon: const Icon(Icons.attach_file_rounded, size: 16),
                label: Text(i18n.tr('pick_files_btn')),
              ),
              OutlinedButton.icon(
                key: const Key('pick_folder_btn'),
                style: OutlinedButton.styleFrom(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(2),
                  ),
                  side: BorderSide(
                    color: canSend && widget.onPickFolder != null
                        ? colors.borderSmoke
                        : colors.border,
                  ),
                ),
                onPressed: canSend && widget.onPickFolder != null
                    ? () => _runPick(widget.onPickFolder)
                    : null,
                icon: const Icon(Icons.folder_open_rounded, size: 16),
                label: Text(i18n.tr('pick_folder_btn')),
              ),
            ],
          ),
          if (widget.showDropHint) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Icon(Icons.file_download_outlined,
                    size: 14, color: colors.textAsh),
                const SizedBox(width: 6),
                Text(
                  i18n.tr('file_share_drag_drop_title'),
                  style: TextStyle(color: colors.textAsh, fontSize: 11.5),
                ),
              ],
            ),
          ],
          const SizedBox(height: 28),

          // Inline Text-to-Clipboard Composer
          KoeSectionHeader(
            title: i18n.tr('clipboard_composer_title'),
          ),
          const SizedBox(height: 14),
          Container(
            decoration: BoxDecoration(
              color: colors.surface,
              border: Border.all(color: colors.border),
              borderRadius: BorderRadius.circular(2),
            ),
            child: TextField(
              key: const Key('clipboard_text_input'),
              controller: _textController,
              minLines: 4,
              maxLines: 6,
              style: TextStyle(
                color: colors.textMain,
                fontSize: 13.5,
                height: 1.45,
              ),
              decoration: InputDecoration(
                hintText: i18n.tr('clipboard_composer_hint'),
                hintStyle: TextStyle(color: colors.textAsh, fontSize: 13),
                contentPadding: const EdgeInsets.all(14),
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
              ),
              onChanged: (_) => setState(() {}),
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 10,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilledButton.icon(
                key: const Key('send_clipboard_btn'),
                style: FilledButton.styleFrom(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                onPressed: canSendText ? _sendClipboardText : null,
                icon: Icon(
                  _sendingClipboard
                      ? Icons.hourglass_top_rounded
                      : Icons.content_paste_go_rounded,
                  size: 16,
                ),
                label: Text(i18n.tr('clipboard_send_text_btn')),
              ),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(2),
                  ),
                  side: BorderSide(color: colors.border),
                ),
                onPressed: _pasteFromClipboard,
                icon: const Icon(Icons.content_paste_rounded, size: 15),
                label: Text(i18n.tr('clipboard_paste_btn')),
              ),
              if (_textController.text.isNotEmpty)
                TextButton(
                  onPressed: () => setState(() => _textController.clear()),
                  child: Text(
                    i18n.tr('clipboard_clear_btn'),
                    style: TextStyle(color: colors.textMuted, fontSize: 12.5),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

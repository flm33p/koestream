import 'package:flutter/material.dart';
import '../../core/i18n/app_localizations.dart';
import '../../core/theme/koestream_theme.dart';

/// Confirmation dialog shown when an incoming E2EE file transfer requires approval.
class IncomingTransferDialog extends StatelessWidget {
  final String peerName;
  final String fileName;
  final int totalBytes;
  final int totalFilesCount;

  const IncomingTransferDialog({
    super.key,
    required this.peerName,
    required this.fileName,
    required this.totalBytes,
    this.totalFilesCount = 1,
  });

  static Future<bool> show(
    BuildContext context, {
    required String peerName,
    required String fileName,
    required int totalBytes,
    int totalFilesCount = 1,
  }) async {
    final accepted = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => IncomingTransferDialog(
        peerName: peerName,
        fileName: fileName,
        totalBytes: totalBytes,
        totalFilesCount: totalFilesCount,
      ),
    );
    return accepted ?? false;
  }

  String _formatSize(int bytes) {
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    if (bytes >= 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '$bytes B';
  }

  @override
  Widget build(BuildContext context) {
    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context);

    return AlertDialog(
      title: Row(
        children: [
          Icon(Icons.shield_outlined, size: 20, color: colors.pulseGreen),
          const SizedBox(width: 8),
          Text(i18n.tr('incoming_transfer_dialog_title')),
        ],
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            peerName,
            style: TextStyle(
              color: colors.textMain,
              fontSize: 14,
              fontWeight: KoeStreamTheme.weightW590,
            ),
          ),
          const SizedBox(height: 8),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: colors.surfaceElevated,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: colors.border),
            ),
            child: Text(
              totalFilesCount > 1
                  ? '$fileName (+${totalFilesCount - 1}) • ${_formatSize(totalBytes)}'
                  : '$fileName • ${_formatSize(totalBytes)}',
              style: TextStyle(
                fontFamily: KoeStreamTheme.monoFontFamily,
                fontSize: 12,
                color: colors.textBody,
              ),
            ),
          ),
        ],
      ),
      actions: [
        OutlinedButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(i18n.tr('incoming_transfer_reject')),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(i18n.tr('incoming_transfer_accept')),
        ),
      ],
    );
  }
}

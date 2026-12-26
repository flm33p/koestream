import 'package:flutter/material.dart';
import '../../core/bridge/koestream_client.dart';
import '../../core/i18n/app_localizations.dart';
import '../../core/theme/koestream_theme.dart';

/// Ephemeral progress banner shown while an E2EE file transfer is active.
class TransferProgressBanner extends StatelessWidget {
  final FfiTransferProgress progress;
  final VoidCallback onCancel;

  const TransferProgressBanner({
    super.key,
    required this.progress,
    required this.onCancel,
  });

  @override
  Widget build(BuildContext context) {
    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context);
    final fraction = progress.totalBytes > BigInt.zero
        ? (progress.transferredBytes.toDouble() / progress.totalBytes.toDouble())
            .clamp(0.0, 1.0)
        : 0.0;
    final speedMb = (progress.speedBytesPerSec / (1024 * 1024)).toStringAsFixed(1);
    final dirLabel = progress.direction == 'sending'
        ? i18n.tr('transfer_sending_label')
        : i18n.tr('transfer_receiving_label');

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.lock_outline_rounded, size: 16, color: colors.pulseGreen),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '$dirLabel ${progress.peerName} • ${progress.currentFileName} (${progress.currentFileIndex}/${progress.totalFilesCount})',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: colors.textMain,
                      fontSize: 13,
                      fontWeight: KoeStreamTheme.weightW510,
                    ),
                  ),
                ),
                Text(
                  '$speedMb MB/s',
                  style: TextStyle(
                    fontFamily: KoeStreamTheme.monoFontFamily,
                    color: colors.textMuted,
                    fontSize: 11,
                  ),
                ),
                const SizedBox(width: 8),
                TextButton(
                  onPressed: onCancel,
                  child: Text(i18n.tr('transfer_cancel_btn')),
                ),
              ],
            ),
            const SizedBox(height: 8),
            LinearProgressIndicator(
              value: fraction,
              backgroundColor: colors.surfaceElevated,
              color: colors.pulseGreen,
              minHeight: 4,
              borderRadius: BorderRadius.circular(2),
            ),
          ],
        ),
      ),
    );
  }
}

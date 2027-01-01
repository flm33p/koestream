import 'package:flutter/material.dart';
import '../../core/bridge/koestream_client.dart';
import '../../core/i18n/app_localizations.dart';
import '../../core/theme/koestream_theme.dart';

/// Hairline progress strip shown while an E2EE file transfer is active.
class TransferProgressBanner extends StatelessWidget {
  final FfiTransferProgress progress;
  final VoidCallback onCancel;

  const TransferProgressBanner({
    super.key,
    required this.progress,
    required this.onCancel,
  });

  String _formatBytes(BigInt bytes) {
    final b = bytes.toDouble();
    if (b >= 1024 * 1024) {
      return '${(b / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    if (b >= 1024) {
      return '${(b / 1024).toStringAsFixed(0)} KB';
    }
    return '${bytes.toInt()} B';
  }

  @override
  Widget build(BuildContext context) {
    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context);
    final isWaiting = progress.state == 'awaiting_confirmation';
    final fraction = progress.totalBytes > BigInt.zero
        ? (progress.transferredBytes.toDouble() / progress.totalBytes.toDouble())
            .clamp(0.0, 1.0)
        : 0.0;
    final pct = (fraction * 100).round();
    final speedMb =
        (progress.speedBytesPerSec / (1024 * 1024)).toStringAsFixed(1);
    final dirLabel = progress.direction == 'sending'
        ? i18n.tr('transfer_sending_label')
        : i18n.tr('transfer_receiving_label');

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border(
          left: BorderSide(
            color: isWaiting ? colors.primaryAccent : colors.pulseGreen,
            width: 2,
          ),
          top: BorderSide(color: colors.border),
          right: BorderSide(color: colors.border),
          bottom: BorderSide(color: colors.border),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                isWaiting
                    ? Icons.hourglass_top_rounded
                    : Icons.lock_outline_rounded,
                size: 15,
                color: isWaiting ? colors.primaryAccent : colors.pulseGreen,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  isWaiting
                      ? (progress.direction == 'sending'
                          ? '${i18n.tr('transfer_waiting_peer_accept', params: {'peer': progress.peerName})} · ${progress.currentFileName}'
                          : '${i18n.tr('transfer_waiting_confirm')} · ${progress.currentFileName}')
                      : '$dirLabel ${progress.peerName} · ${progress.currentFileName} (${progress.currentFileIndex}/${progress.totalFilesCount})',
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: colors.textMain,
                    fontSize: 12.5,
                    fontWeight: KoeStreamTheme.weightW510,
                  ),
                ),
              ),
              if (!isWaiting) ...[
                Text(
                  '$pct% · $speedMb MB/s',
                  style: KoeStreamTheme.mono(
                    context: context,
                    fontSize: 11,
                    color: colors.textMuted,
                  ),
                ),
                const SizedBox(width: 8),
              ],
              TextButton(
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: const Size(0, 28),
                ),
                onPressed: onCancel,
                child: Text(
                  i18n.tr('transfer_cancel_btn'),
                  style: TextStyle(color: colors.coralRed, fontSize: 12),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '${_formatBytes(progress.transferredBytes)} / ${_formatBytes(progress.totalBytes)}',
            style: KoeStreamTheme.mono(
              context: context,
              fontSize: 10.5,
              color: colors.textAsh,
            ),
          ),
          const SizedBox(height: 6),
          LinearProgressIndicator(
            value: isWaiting ? null : fraction,
            backgroundColor: colors.surfaceElevated,
            color: isWaiting ? colors.primaryAccent : colors.pulseGreen,
            minHeight: 3,
          ),
        ],
      ),
    );
  }
}

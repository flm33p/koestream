import 'package:flutter/material.dart';
import '../../core/bridge/koestream_client.dart';
import '../../core/i18n/app_localizations.dart';
import '../../core/theme/koestream_theme.dart';

/// Bottom sheet listing mutually paired trusted computers with Revoke controls
/// and an inline `+ Pair PC` trigger.
class TrustedPeersSheet extends StatelessWidget {
  final List<FfiTrustedPeer> peers;
  final ValueChanged<String> onRevoke;
  final VoidCallback? onPairNewPc;

  const TrustedPeersSheet({
    super.key,
    required this.peers,
    required this.onRevoke,
    this.onPairNewPc,
  });

  static Future<void> show(
    BuildContext context, {
    required List<FfiTrustedPeer> peers,
    required ValueChanged<String> onRevoke,
    VoidCallback? onPairNewPc,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (_) => TrustedPeersSheet(
        peers: peers,
        onRevoke: onRevoke,
        onPairNewPc: onPairNewPc,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context);

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    i18n.tr('trusted_pcs_title'),
                    style: TextStyle(
                      color: colors.textMain,
                      fontSize: 16,
                      fontWeight: KoeStreamTheme.weightW590,
                    ),
                  ),
                ),
                if (onPairNewPc != null)
                  OutlinedButton.icon(
                    key: const Key('trusted_sheet_pair_pc_btn'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: colors.primaryAccent,
                      side: BorderSide(
                        color: colors.primaryAccent.withValues(alpha: 0.55),
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(2),
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                    ),
                    onPressed: () {
                      Navigator.of(context).pop();
                      onPairNewPc!();
                    },
                    icon: const Icon(Icons.qr_code_scanner_rounded, size: 16),
                    label: Text(
                      i18n.tr('pair_new_pc_btn'),
                      style: const TextStyle(fontSize: 12.5),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            Divider(color: colors.border, height: 1),
            if (peers.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 20),
                child: Text(
                  i18n.tr('trusted_pcs_empty'),
                  style: TextStyle(color: colors.textMuted, fontSize: 13),
                ),
              )
            else
              ...peers.map(
                (peer) => Column(
                  children: [
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        Icons.computer_rounded,
                        color: colors.pulseGreen,
                        size: 20,
                      ),
                      title: Text(
                        peer.computerName,
                        style: TextStyle(color: colors.textMain, fontSize: 14),
                      ),
                      subtitle: Text(
                        peer.fingerprint,
                        style: TextStyle(
                          fontFamily: KoeStreamTheme.monoFontFamily,
                          color: colors.textMuted,
                          fontSize: 11,
                        ),
                      ),
                      trailing: TextButton(
                        onPressed: () {
                          onRevoke(peer.peerId);
                          Navigator.of(context).pop();
                        },
                        child: Text(
                          i18n.tr('revoke_access'),
                          style: TextStyle(color: colors.coralRed),
                        ),
                      ),
                    ),
                    Divider(color: colors.border, height: 1),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

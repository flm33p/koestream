import 'package:flutter/material.dart';
import '../../core/bridge/koestream_client.dart';
import '../../core/i18n/app_localizations.dart';
import '../../core/theme/koestream_theme.dart';

/// Bottom sheet listing mutually paired trusted computers with Revoke controls.
class TrustedPeersSheet extends StatelessWidget {
  final List<FfiTrustedPeer> peers;
  final ValueChanged<String> onRevoke;

  const TrustedPeersSheet({
    super.key,
    required this.peers,
    required this.onRevoke,
  });

  static Future<void> show(
    BuildContext context, {
    required List<FfiTrustedPeer> peers,
    required ValueChanged<String> onRevoke,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      builder: (_) => TrustedPeersSheet(peers: peers, onRevoke: onRevoke),
    );
  }

  @override
  Widget build(BuildContext context) {
    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context);

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              i18n.tr('trusted_pcs_title'),
              style: TextStyle(
                color: colors.textMain,
                fontSize: 16,
                fontWeight: KoeStreamTheme.weightW590,
              ),
            ),
            const SizedBox(height: 12),
            if (peers.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: Text(
                  i18n.tr('trusted_pcs_empty'),
                  style: TextStyle(color: colors.textMuted, fontSize: 13),
                ),
              )
            else
              ...peers.map(
                (peer) => ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.computer_rounded, color: colors.pulseGreen),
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
              ),
          ],
        ),
      ),
    );
  }
}

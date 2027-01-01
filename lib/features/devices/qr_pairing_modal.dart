import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';
import '../../core/bridge/koestream_client.dart';
import '../../core/i18n/app_localizations.dart';
import '../../core/theme/koestream_theme.dart';

/// Modal displaying the compact `koestream://pair?data=...` QR code
/// (X25519 public key + ML-KEM-768 SHA-256 commitment) and 6-digit OTP PIN.
/// Automatically closes with `true` when a new or refreshed pairing completes.
class QrPairingModal extends StatefulWidget {
  final String qrUri;
  final String otpToken;
  final List<String> localIps;
  final String? infoBanner;
  final Future<List<FfiTrustedPeer>> Function()? pollTrustedPeers;

  const QrPairingModal({
    super.key,
    required this.qrUri,
    required this.otpToken,
    required this.localIps,
    this.infoBanner,
    this.pollTrustedPeers,
  });

  static Future<bool?> show(
    BuildContext context, {
    required String qrUri,
    required String otpToken,
    required List<String> localIps,
    String? infoBanner,
    Future<List<FfiTrustedPeer>> Function()? pollTrustedPeers,
  }) {
    return showDialog<bool>(
      context: context,
      builder: (_) => QrPairingModal(
        qrUri: qrUri,
        otpToken: otpToken,
        localIps: localIps,
        infoBanner: infoBanner,
        pollTrustedPeers: pollTrustedPeers,
      ),
    );
  }

  @override
  State<QrPairingModal> createState() => _QrPairingModalState();
}

class _QrPairingModalState extends State<QrPairingModal> {
  Timer? _pollTimer;
  Map<String, String>? _initialPeers;
  bool _checking = false;
  bool _closed = false;

  @override
  void initState() {
    super.initState();
    final poller = widget.pollTrustedPeers;
    if (poller != null) {
      unawaited(_initPoller(poller));
    }
  }

  Future<void> _initPoller(
    Future<List<FfiTrustedPeer>> Function() poller,
  ) async {
    try {
      final list = await poller();
      _initialPeers = {for (final p in list) p.peerId: p.pairedAtIso};
    } catch (_) {
      _initialPeers = {};
    }
    if (!mounted || _closed) return;
    _pollTimer = Timer.periodic(
      const Duration(milliseconds: 800),
      (_) => unawaited(_checkForNewPairing(poller)),
    );
  }

  Future<void> _checkForNewPairing(
    Future<List<FfiTrustedPeer>> Function() poller,
  ) async {
    if (_checking || _closed || !mounted || _initialPeers == null) return;
    _checking = true;
    try {
      final current = await poller();
      final baseline = _initialPeers!;
      final pairedNow = current.any(
        (p) => !baseline.containsKey(p.peerId) || baseline[p.peerId] != p.pairedAtIso,
      );
      if (pairedNow && mounted && !_closed) {
        _closed = true;
        _pollTimer?.cancel();
        Navigator.of(context).pop(true);
      }
    } catch (_) {
    } finally {
      _checking = false;
    }
  }

  @override
  void dispose() {
    _closed = true;
    _pollTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context);

    return AlertDialog(
      title: Text(i18n.tr('desktop_qr_modal_title')),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.infoBanner != null && widget.infoBanner!.isNotEmpty) ...[
              Container(
                key: const Key('qr_pairing_info_banner'),
                width: double.infinity,
                margin: const EdgeInsets.only(bottom: 12),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: colors.primaryAccent.withValues(alpha: 0.12),
                  border: Border(
                    left: BorderSide(color: colors.primaryAccent, width: 2),
                  ),
                ),
                child: Text(
                  widget.infoBanner!,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: colors.textMain,
                    fontSize: 12,
                    fontWeight: KoeStreamTheme.weightW510,
                  ),
                ),
              ),
            ],
            Text(
              i18n.tr('desktop_qr_modal_sub'),
              textAlign: TextAlign.center,
              style: TextStyle(color: colors.textMuted, fontSize: 12),
            ),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(2),
                border: Border.all(color: colors.border),
              ),
              child: QrImageView(
                data: widget.qrUri,
                size: 260,
                gapless: true,
                errorCorrectionLevel: QrErrorCorrectLevel.L,
                backgroundColor: Colors.white,
                eyeStyle: const QrEyeStyle(
                  eyeShape: QrEyeShape.square,
                  color: Color(0xFF08090A),
                ),
                dataModuleStyle: const QrDataModuleStyle(
                  dataModuleShape: QrDataModuleShape.square,
                  color: Color(0xFF08090A),
                ),
              ),
            ),
            const SizedBox(height: 16),
            InkWell(
              borderRadius: BorderRadius.circular(6),
              onTap: () {
                Clipboard.setData(ClipboardData(text: widget.otpToken));
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text(i18n.tr('pairing_code_authorized'))),
                );
              },
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                decoration: BoxDecoration(
                  color: colors.surfaceElevated,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: colors.border),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '${i18n.tr('qr_pairing_code_label')}: ',
                      style: TextStyle(color: colors.textMuted, fontSize: 12),
                    ),
                    Text(
                      widget.otpToken,
                      style: TextStyle(
                        fontFamily: KoeStreamTheme.monoFontFamily,
                        fontSize: 16,
                        fontWeight: KoeStreamTheme.weightW590,
                        letterSpacing: 2.0,
                        color: colors.textMain,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Icon(Icons.copy_rounded, size: 14, color: colors.textMuted),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 10),
            Text(
              widget.localIps.join(' • '),
              textAlign: TextAlign.center,
              style: TextStyle(
                fontFamily: KoeStreamTheme.monoFontFamily,
                fontSize: 11,
                color: colors.textAsh,
              ),
            ),
          ],
        ),
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('OK'),
        ),
      ],
    );
  }
}

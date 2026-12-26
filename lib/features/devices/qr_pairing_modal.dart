import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';
import '../../core/i18n/app_localizations.dart';
import '../../core/theme/koestream_theme.dart';

/// Modal displaying the compact `koestream://pair?data=...` QR code
/// (X25519 public key + ML-KEM-768 SHA-256 commitment) and 6-digit OTP PIN.
class QrPairingModal extends StatelessWidget {
  final String qrUri;
  final String otpToken;
  final List<String> localIps;

  const QrPairingModal({
    super.key,
    required this.qrUri,
    required this.otpToken,
    required this.localIps,
  });

  static Future<void> show(
    BuildContext context, {
    required String qrUri,
    required String otpToken,
    required List<String> localIps,
  }) {
    return showDialog<void>(
      context: context,
      builder: (_) => QrPairingModal(
        qrUri: qrUri,
        otpToken: otpToken,
        localIps: localIps,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context);

    return AlertDialog(
      title: Text(i18n.tr('desktop_qr_modal_title')),
      content: SizedBox(
        width: 340,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              i18n.tr('desktop_qr_modal_sub'),
              textAlign: TextAlign.center,
              style: TextStyle(color: colors.textMuted, fontSize: 12),
            ),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: colors.border),
              ),
              child: QrImageView(
                data: qrUri,
                size: 200,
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
                Clipboard.setData(ClipboardData(text: otpToken));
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
                      otpToken,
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
              localIps.join(' • '),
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
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('OK'),
        ),
      ],
    );
  }
}

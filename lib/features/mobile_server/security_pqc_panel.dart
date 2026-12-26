import 'package:flutter/material.dart';
import '../../core/bridge/koestream_client.dart';
import '../../core/i18n/app_localizations.dart';
import '../../core/theme/koestream_theme.dart';

/// Explicit Open vs Zero-Trust PQC security mode selector with local key
/// fingerprint and manual 6-digit PIN authorization.
class SecurityPqcPanel extends StatefulWidget {
  final FfiStreamConfig config;
  final String? fingerprint;
  final ValueChanged<FfiStreamConfig> onConfigChanged;
  final ValueChanged<String> onAuthorizePin;

  const SecurityPqcPanel({
    super.key,
    required this.config,
    required this.fingerprint,
    required this.onConfigChanged,
    required this.onAuthorizePin,
  });

  @override
  State<SecurityPqcPanel> createState() => _SecurityPqcPanelState();
}

class _SecurityPqcPanelState extends State<SecurityPqcPanel> {
  final _pinController = TextEditingController();

  @override
  void dispose() {
    _pinController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context);
    final isPqc = widget.config.securityMode == FfiSecurityMode.zeroTrustPqc;
    final isOpenWebRtc =
        !isPqc && widget.config.protocol == FfiStreamingProtocol.webRtc;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  isPqc ? Icons.shield_rounded : Icons.public_rounded,
                  size: 18,
                  color: isPqc ? colors.pulseGreen : colors.signalTeal,
                ),
                const SizedBox(width: 8),
                Text(
                  i18n.tr('security_mode_title'),
                  style: TextStyle(
                    color: colors.textMain,
                    fontSize: 14,
                    fontWeight: KoeStreamTheme.weightW590,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: SegmentedButton<FfiSecurityMode>(
                segments: [
                  ButtonSegment(
                    value: FfiSecurityMode.zeroTrustPqc,
                    label: Text(i18n.tr('security_mode_pqc')),
                    icon: const Icon(Icons.lock_outline_rounded, size: 16),
                  ),
                  ButtonSegment(
                    value: FfiSecurityMode.open,
                    label: Text(i18n.tr('security_mode_open')),
                    icon: const Icon(Icons.public_rounded, size: 16),
                  ),
                ],
                selected: {widget.config.securityMode},
                onSelectionChanged: (sel) {
                  widget.onConfigChanged(
                    StreamConfigHelpers.copyWith(
                      widget.config,
                      securityMode: sel.first,
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: 8),
            Text(
              isPqc
                  ? i18n.tr('security_mode_pqc_desc')
                  : i18n.tr('security_mode_open_desc'),
              style: TextStyle(color: colors.textMuted, fontSize: 12),
            ),
            if (isOpenWebRtc) ...[
              const SizedBox(height: 10),
              Container(
                key: const Key('webrtc_rfc8827_badge'),
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: colors.signalTeal.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(
                    color: colors.signalTeal.withValues(alpha: 0.4),
                  ),
                ),
                child: Text(
                  i18n.tr('webrtc_dtls_open_note'),
                  style: TextStyle(color: colors.signalTeal, fontSize: 11),
                ),
              ),
            ],
            if (widget.fingerprint != null && widget.fingerprint!.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text(
                '${i18n.tr('security_fingerprint')}: ${widget.fingerprint}',
                style: TextStyle(
                  fontFamily: KoeStreamTheme.monoFontFamily,
                  color: colors.textAsh,
                  fontSize: 11,
                ),
              ),
            ],
            if (isPqc) ...[
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _pinController,
                      keyboardType: TextInputType.number,
                      maxLength: 6,
                      style: TextStyle(
                        fontFamily: KoeStreamTheme.monoFontFamily,
                        fontSize: 13,
                        color: colors.textMain,
                      ),
                      decoration: InputDecoration(
                        counterText: '',
                        hintText: i18n.tr('enter_pairing_code_hint'),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton(
                    onPressed: () {
                      final pin = _pinController.text.trim();
                      if (pin.isNotEmpty) {
                        widget.onAuthorizePin(pin);
                        _pinController.clear();
                      }
                    },
                    child: Text(i18n.tr('authorize_code_btn')),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

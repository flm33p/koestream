import 'package:flutter/material.dart';
import '../../core/bridge/koestream_client.dart';
import '../../core/i18n/app_localizations.dart';
import '../../core/theme/koe_hairline_controls.dart';
import '../../core/theme/koestream_theme.dart';

/// Borderless hairline security mode selector (Zero-Trust PQC vs Open / External).
/// Keeps RFC 8827 DTLS-SRTP notice for Open WebRTC.
class SecurityPqcPanel extends StatelessWidget {
  final FfiStreamConfig config;
  final String? fingerprint;
  final ValueChanged<FfiStreamConfig> onConfigChanged;
  final ValueChanged<String> onAuthorizePin;
  final bool showAdvancedAuth;

  const SecurityPqcPanel({
    super.key,
    required this.config,
    required this.fingerprint,
    required this.onConfigChanged,
    required this.onAuthorizePin,
    this.showAdvancedAuth = false,
  });

  @override
  Widget build(BuildContext context) {
    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context);
    final isPqc = config.securityMode == FfiSecurityMode.zeroTrustPqc;
    final isOpenWebRtc =
        !isPqc && config.protocol == FfiStreamingProtocol.webRtc;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        KoeHairlineStrip<FfiSecurityMode>(
          options: [
            KoeStripOption(
              value: FfiSecurityMode.zeroTrustPqc,
              label: i18n.tr('security_mode_pqc'),
              icon: Icons.lock_outline_rounded,
            ),
            KoeStripOption(
              value: FfiSecurityMode.open,
              label: i18n.tr('security_mode_open'),
              icon: Icons.public_rounded,
            ),
          ],
          selected: config.securityMode,
          onSelected: (mode) => onConfigChanged(
            StreamConfigHelpers.copyWith(config, securityMode: mode),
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
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: colors.signalTeal.withValues(alpha: 0.08),
              border: Border(
                left: BorderSide(color: colors.signalTeal, width: 2),
              ),
            ),
            child: Text(
              i18n.tr('webrtc_dtls_open_note'),
              style: TextStyle(color: colors.signalTeal, fontSize: 11.5),
            ),
          ),
        ],
        if (showAdvancedAuth) ...[
          if (fingerprint != null && fingerprint!.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text(
              '${i18n.tr('security_fingerprint')}: $fingerprint',
              style: KoeStreamTheme.mono(
                context: context,
                fontSize: 11,
                color: colors.textAsh,
              ),
            ),
          ],
          if (isPqc) ...[
            const SizedBox(height: 10),
            ManualPinAuthorizeRow(onAuthorizePin: onAuthorizePin),
          ],
        ],
      ],
    );
  }
}

/// Compact inline 6-digit PIN authorization field placed in Advanced Network tools.
class ManualPinAuthorizeRow extends StatefulWidget {
  final ValueChanged<String> onAuthorizePin;

  const ManualPinAuthorizeRow({super.key, required this.onAuthorizePin});

  @override
  State<ManualPinAuthorizeRow> createState() => _ManualPinAuthorizeRowState();
}

class _ManualPinAuthorizeRowState extends State<ManualPinAuthorizeRow> {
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
    return Row(
      children: [
        Expanded(
          child: TextField(
            controller: _pinController,
            keyboardType: TextInputType.number,
            maxLength: 6,
            style: KoeStreamTheme.mono(
              context: context,
              fontSize: 13,
              color: colors.textMain,
            ),
            decoration: InputDecoration(
              counterText: '',
              isDense: true,
              hintText: i18n.tr('enter_pairing_code_hint'),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(2),
                borderSide: BorderSide(color: colors.border),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(2),
                borderSide: BorderSide(color: colors.border),
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        OutlinedButton(
          style: OutlinedButton.styleFrom(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(2),
            ),
            side: BorderSide(color: colors.borderSmoke),
          ),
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
    );
  }
}

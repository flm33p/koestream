import 'package:flutter/material.dart';
import '../../core/i18n/app_localizations.dart';
import '../../core/theme/koestream_theme.dart';

/// Result returned from [ManualConnectDialog].
class ManualConnectRequest {
  final String ip;
  final int port;
  final String? otpToken;

  const ManualConnectRequest({
    required this.ip,
    required this.port,
    this.otpToken,
  });
}

/// Modal dialog for connecting to a phone manually by `IP:Port` and optional 6-digit PIN.
class ManualConnectDialog extends StatefulWidget {
  final int defaultPort;

  const ManualConnectDialog({
    super.key,
    this.defaultPort = 8765,
  });

  static Future<ManualConnectRequest?> show(
    BuildContext context, {
    int defaultPort = 8765,
  }) {
    return showDialog<ManualConnectRequest>(
      context: context,
      builder: (_) => ManualConnectDialog(defaultPort: defaultPort),
    );
  }

  @override
  State<ManualConnectDialog> createState() => _ManualConnectDialogState();
}

class _ManualConnectDialogState extends State<ManualConnectDialog> {
  final _endpointController = TextEditingController();
  final _pinController = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _endpointController.dispose();
    _pinController.dispose();
    super.dispose();
  }

  void _submit() {
    final raw = _endpointController.text.trim();
    if (raw.isEmpty) {
      setState(() => _error = 'IP:Port required');
      return;
    }
    String ip = raw;
    int port = widget.defaultPort;
    final colon = raw.lastIndexOf(':');
    if (colon > 0) {
      ip = raw.substring(0, colon).trim();
      port = int.tryParse(raw.substring(colon + 1).trim()) ?? widget.defaultPort;
    }
    if (ip.isEmpty) {
      setState(() => _error = 'Invalid IP');
      return;
    }
    final pin = _pinController.text.trim();
    Navigator.of(context).pop(ManualConnectRequest(
      ip: ip,
      port: port,
      otpToken: pin.isEmpty ? null : pin,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context);

    return AlertDialog(
      title: Text(i18n.tr('desktop_manual_connect')),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: _endpointController,
            autofocus: true,
            style: TextStyle(
              fontFamily: KoeStreamTheme.monoFontFamily,
              fontSize: 13,
              color: colors.textMain,
            ),
            decoration: InputDecoration(
              labelText: 'IP:Port',
              hintText: '192.168.1.50:${widget.defaultPort}',
              errorText: _error,
            ),
            onSubmitted: (_) => _submit(),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _pinController,
            keyboardType: TextInputType.number,
            maxLength: 6,
            style: TextStyle(
              fontFamily: KoeStreamTheme.monoFontFamily,
              fontSize: 13,
              color: colors.textMain,
            ),
            decoration: InputDecoration(
              labelText: i18n.tr('pin_label'),
              hintText: i18n.tr('enter_pairing_code_hint'),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(i18n.tr('cancel_btn')),
        ),
        FilledButton(
          onPressed: _submit,
          child: Text(i18n.tr('desktop_connect_btn')),
        ),
      ],
    );
  }
}

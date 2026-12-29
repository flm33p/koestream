import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../core/i18n/app_localizations.dart';
import '../../core/theme/koestream_theme.dart';

/// Native Android Camera2 + ZXing QR scanner page with torch, lens switch,
/// and 6-digit manual PIN fallback.
class NativeQrScannerPage extends StatefulWidget {
  final ValueChanged<String> onQrDetected;
  final ValueChanged<String> onManualPin;

  const NativeQrScannerPage({
    super.key,
    required this.onQrDetected,
    required this.onManualPin,
  });

  @override
  State<NativeQrScannerPage> createState() => _NativeQrScannerPageState();
}

class _NativeQrScannerPageState extends State<NativeQrScannerPage> {
  static const MethodChannel _nativeChannel =
      MethodChannel('com.koestream.server/native');
  static const EventChannel _mediaChannel =
      EventChannel('com.koestream.server/media_stream');

  int? _textureId;
  bool _torchOn = false;
  bool _handled = false;
  StreamSubscription<dynamic>? _qrSub;

  @override
  void initState() {
    super.initState();
    _initScanner();
  }

  Future<void> _initScanner() async {
    _qrSub = _mediaChannel.receiveBroadcastStream().listen((event) {
      if (_handled || event is! Map) return;
      if (event['type']?.toString() == 'qr_detected') {
        final raw = event['rawValue']?.toString() ?? '';
        if (raw.isNotEmpty) {
          _handled = true;
          widget.onQrDetected(raw);
          if (mounted) Navigator.of(context).pop();
        }
      }
    }, onError: (_) {});

    try {
      final id = await _nativeChannel.invokeMethod<int>('startQrScanner');
      if (mounted && id != null && id >= 0) {
        setState(() => _textureId = id);
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    _qrSub?.cancel();
    _nativeChannel.invokeMethod<void>('stopQrScanner').catchError((_) {});
    super.dispose();
  }

  Future<void> _toggleTorch() async {
    try {
      final on = await _nativeChannel.invokeMethod<bool>('toggleScannerTorch');
      if (mounted && on != null) setState(() => _torchOn = on);
    } catch (_) {}
  }

  Future<void> _switchCamera() async {
    try {
      await _nativeChannel.invokeMethod<String>('switchScannerCamera');
    } catch (_) {}
  }

  void _showManualPinDialog() {
    final i18n = AppLocalizations.of(context);
    final controller = TextEditingController();
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(i18n.tr('manual_pairing_code_dialog_title')),
        content: TextField(
          controller: controller,
          keyboardType: TextInputType.number,
          maxLength: 6,
          decoration: InputDecoration(
            hintText: i18n.tr('enter_pairing_code_hint'),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(i18n.tr('cancel_btn')),
          ),
          FilledButton(
            onPressed: () {
              final pin = controller.text.trim();
              Navigator.pop(ctx);
              if (pin.isNotEmpty) {
                widget.onManualPin(pin);
                Navigator.of(context).pop();
              }
            },
            child: Text(i18n.tr('authorize_code_btn')),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context);

    return Scaffold(
      backgroundColor: LinearPalette.oledBlack,
      appBar: AppBar(
        backgroundColor: LinearPalette.oledBlack,
        title: Text(i18n.tr('qr_scanner_title')),
        actions: [
          IconButton(
            icon: Icon(_torchOn ? Icons.flash_on : Icons.flash_off),
            onPressed: _toggleTorch,
          ),
          IconButton(
            icon: const Icon(Icons.cameraswitch_outlined),
            onPressed: _switchCamera,
          ),
        ],
      ),
      body: Stack(
        children: [
          if (_textureId != null)
            Positioned.fill(
              child: ClipRect(
                child: FittedBox(
                  fit: BoxFit.cover,
                  child: SizedBox(
                    width: 720,
                    height: 1280,
                    child: Texture(textureId: _textureId!),
                  ),
                ),
              ),
            )
          else
            const Center(
              child: Icon(Icons.qr_code_scanner, size: 72, color: LinearPalette.ash),
            ),
          const Center(
            child: SizedBox(
              width: 260,
              height: 260,
              child: CustomPaint(
                painter: _CornerReticlePainter(color: LinearPalette.acidLime),
              ),
            ),
          ),
          Positioned(
            left: 20,
            right: 20,
            bottom: 36,
            child: Column(
              children: [
                Text(
                  i18n.tr('qr_scanner_hint'),
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: LinearPalette.mist, fontSize: 13),
                ),
                const SizedBox(height: 16),
                OutlinedButton.icon(
                  onPressed: _showManualPinDialog,
                  icon: const Icon(Icons.pin_outlined, size: 18),
                  label: Text(i18n.tr('qr_manual_input')),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: colors.textMain,
                    side: BorderSide(color: colors.borderSmoke),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _CornerReticlePainter extends CustomPainter {
  final Color color;

  const _CornerReticlePainter({required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 2.0
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.square;

    const len = 28.0;
    final w = size.width;
    final h = size.height;

    final path = Path()
      // Top-left
      ..moveTo(0, len)
      ..lineTo(0, 0)
      ..lineTo(len, 0)
      // Top-right
      ..moveTo(w - len, 0)
      ..lineTo(w, 0)
      ..lineTo(w, len)
      // Bottom-left
      ..moveTo(0, h - len)
      ..lineTo(0, h)
      ..lineTo(len, h)
      // Bottom-right
      ..moveTo(w - len, h)
      ..lineTo(w, h)
      ..lineTo(w, h - len);

    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _CornerReticlePainter oldDelegate) {
    return oldDelegate.color != color;
  }
}

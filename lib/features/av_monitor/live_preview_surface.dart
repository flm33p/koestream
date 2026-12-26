import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import '../../core/bridge/koestream_client.dart';
import '../../core/i18n/app_localizations.dart';
import '../../core/theme/koestream_theme.dart';

/// Throttled RGBA preview viewport for the A/V Test Monitor tab.
/// Only receives frames while the monitor tab is active.
class LivePreviewSurface extends StatefulWidget {
  final FfiPreviewFrame? frame;
  final FfiStreamTelemetry telemetry;
  final int rotationQuarters;
  final bool mirror;
  final bool freeze;
  final bool cover;
  final VoidCallback onRotate90;
  final VoidCallback onResetRotation;
  final VoidCallback onToggleMirror;
  final VoidCallback onToggleFreeze;
  final VoidCallback onToggleCover;

  const LivePreviewSurface({
    super.key,
    required this.frame,
    required this.telemetry,
    required this.rotationQuarters,
    required this.mirror,
    required this.freeze,
    required this.cover,
    required this.onRotate90,
    required this.onResetRotation,
    required this.onToggleMirror,
    required this.onToggleFreeze,
    required this.onToggleCover,
  });

  @override
  State<LivePreviewSurface> createState() => _LivePreviewSurfaceState();
}

class _LivePreviewSurfaceState extends State<LivePreviewSurface> {
  ui.Image? _decoded;
  int _lastPts = -1;

  @override
  void didUpdateWidget(covariant LivePreviewSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    final next = widget.frame;
    if (next == null) {
      if (_decoded != null) {
        _decoded?.dispose();
        _decoded = null;
        _lastPts = -1;
      }
      return;
    }
    if (next.ptsUs != _lastPts &&
        next.width > 0 &&
        next.height > 0 &&
        next.rgbaBytes.length >= next.width * next.height * 4) {
      _lastPts = next.ptsUs;
      ui.decodeImageFromPixels(
        next.rgbaBytes,
        next.width,
        next.height,
        ui.PixelFormat.rgba8888,
        (img) {
          if (!mounted) {
            img.dispose();
            return;
          }
          setState(() {
            _decoded?.dispose();
            _decoded = img;
          });
        },
      );
    }
  }

  @override
  void dispose() {
    _decoded?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context);
    final deg = widget.rotationQuarters * 90;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 12,
              runSpacing: 4,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  i18n.tr('av_test_video_title'),
                  style: TextStyle(
                    color: colors.textMain,
                    fontSize: 14,
                    fontWeight: KoeStreamTheme.weightW590,
                  ),
                ),
                Text(
                  '${widget.telemetry.rttMs.toStringAsFixed(1)} ms RTT • ${widget.telemetry.jitterMs.toStringAsFixed(1)} ms jitter • ${widget.telemetry.bitrateKbps.toStringAsFixed(0)} kbps',
                  style: TextStyle(
                    fontFamily: KoeStreamTheme.monoFontFamily,
                    fontSize: 11,
                    color: colors.textMuted,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            AspectRatio(
              aspectRatio: 16 / 9,
              child: Container(
                decoration: BoxDecoration(
                  color: LinearPalette.oledBlack,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: colors.border),
                ),
                clipBehavior: Clip.antiAlias,
                child: _decoded != null
                    ? RawImage(
                        image: _decoded,
                        fit: widget.cover ? BoxFit.cover : BoxFit.contain,
                      )
                    : Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.videocam_outlined,
                              size: 40,
                              color: LinearPalette.ash,
                            ),
                            const SizedBox(height: 8),
                            Text(
                              widget.telemetry.cipherSuite.isEmpty
                                  ? i18n.tr('waiting_clients')
                                  : widget.telemetry.cipherSuite,
                              style: const TextStyle(
                                fontFamily: KoeStreamTheme.monoFontFamily,
                                fontSize: 11,
                                color: LinearPalette.fog,
                              ),
                            ),
                          ],
                        ),
                      ),
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: widget.onRotate90,
                  icon: const Icon(Icons.rotate_right_rounded, size: 16),
                  label: Text(i18n.tr('rotate_90_label', params: {'deg': '$deg'})),
                ),
                OutlinedButton(
                  onPressed: widget.onResetRotation,
                  child: Text(i18n.tr('reset_horizontal_label')),
                ),
                FilterChip(
                  label: Text(i18n.tr('mirror_horizontal')),
                  selected: widget.mirror,
                  onSelected: (_) => widget.onToggleMirror(),
                ),
                FilterChip(
                  label: Text(i18n.tr('cover_preview_label')),
                  selected: widget.cover,
                  onSelected: (_) => widget.onToggleCover(),
                ),
                FilterChip(
                  label: Text(widget.freeze ? 'Frozen' : 'Freeze'),
                  selected: widget.freeze,
                  onSelected: (_) => widget.onToggleFreeze(),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

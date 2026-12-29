import 'package:flutter/material.dart';
import '../../core/bridge/desktop_controller.dart';
import '../../core/bridge/koestream_client.dart';
import '../../core/i18n/app_localizations.dart';
import '../../core/theme/koe_hairline_controls.dart';
import '../../core/theme/koestream_theme.dart';

/// Modal dialog to configure, run, cancel, copy, and save real-device
/// Mobile->PC benchmark suites (10s per scenario).
class BenchmarkSuiteDialog extends StatefulWidget {
  final DesktopController controller;

  const BenchmarkSuiteDialog({super.key, required this.controller});

  static Future<void> show(BuildContext context, DesktopController controller) {
    return showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => BenchmarkSuiteDialog(controller: controller),
    );
  }

  @override
  State<BenchmarkSuiteDialog> createState() => _BenchmarkSuiteDialogState();
}

class _BenchmarkSuiteDialogState extends State<BenchmarkSuiteDialog> {
  String _preset = 'protocols'; // 'quick' | 'protocols' | 'full'
  bool _includeWebRtc = true;
  bool _includeRtspTcp = true;
  bool _includeRtspUdp = true;
  bool _includeSrt = true;
  bool _includePqc = true;
  bool _includeOpen = true;
  bool _res720p30 = true;
  bool _res1080p30 = true;
  bool _res1080p60 = false;
  bool _finished = false;
  String? _savedPath;

  void _applyPreset(String preset) {
    setState(() {
      _preset = preset;
      if (preset == 'protocols') {
        _includeWebRtc = true;
        _includeRtspTcp = true;
        _includeRtspUdp = true;
        _includeSrt = true;
        _includePqc = true;
        _includeOpen = true;
      } else if (preset == 'full') {
        _includeWebRtc = true;
        _includeRtspTcp = true;
        _includeRtspUdp = true;
        _includeSrt = true;
        _includePqc = true;
        _includeOpen = true;
        _res720p30 = true;
        _res1080p30 = true;
        _res1080p60 = true;
      }
    });
  }

  List<BenchmarkScenarioSpec> _buildScenarios() {
    final protos = <(FfiStreamingProtocol, FfiRtspTransportMode)>[
      if (_includeWebRtc)
        (FfiStreamingProtocol.webRtc, FfiRtspTransportMode.udpUnicast),
      if (_includeRtspTcp)
        (FfiStreamingProtocol.rtsp, FfiRtspTransportMode.tcpInterleaved),
      if (_includeRtspUdp)
        (FfiStreamingProtocol.rtsp, FfiRtspTransportMode.udpUnicast),
      if (_includeSrt)
        (FfiStreamingProtocol.srt, FfiRtspTransportMode.udpUnicast),
    ];
    final modes = <FfiSecurityMode>[
      if (_includePqc) FfiSecurityMode.zeroTrustPqc,
      if (_includeOpen) FfiSecurityMode.open,
    ];
    final resolutions = _preset == 'full'
        ? <(int, int, int)>[
            if (_res720p30) (1280, 720, 30),
            if (_res1080p30) (1920, 1080, 30),
            if (_res1080p60) (1920, 1080, 60),
          ]
        : <(int, int, int)>[(0, 0, 0)];

    final list = <BenchmarkScenarioSpec>[];
    for (final (w, h, fps) in resolutions) {
      for (final mode in modes) {
        for (final (proto, rtspTx) in protos) {
          list.add(BenchmarkScenarioSpec(
            protocol: proto,
            securityMode: mode,
            rtspTransport: rtspTx,
            width: w,
            height: h,
            fps: fps,
          ));
        }
      }
    }
    return list;
  }

  Future<void> _start() async {
    setState(() {
      _finished = false;
      _savedPath = null;
    });
    if (_preset == 'quick') {
      await widget.controller.runRealDeviceBenchmark(durationSeconds: 10);
      if (mounted) setState(() => _finished = true);
      return;
    }
    final scenarios = _buildScenarios();
    if (scenarios.isEmpty) return;
    await widget.controller.runBenchmarkSuite(
      scenarios: scenarios,
      warmupSeconds: 2,
      measureSeconds: 10,
    );
    if (mounted) setState(() => _finished = true);
  }

  @override
  Widget build(BuildContext context) {
    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context);

    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final running = widget.controller.isBenchmarking;
        final prog = widget.controller.suiteProgress;
        final scenarios = _buildScenarios();
        final estSecs = _preset == 'quick' ? 10 : scenarios.length * 13;

        return AlertDialog(
          title: Text(i18n.tr('bench_suite_title')),
          content: SizedBox(
            width: 480,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (!running && !_finished) ...[
                    Text(
                      i18n.tr('bench_suite_desc'),
                      style: TextStyle(color: colors.textMuted, fontSize: 12.5),
                    ),
                    const SizedBox(height: 14),
                    KoeHairlineStrip<String>(
                      options: [
                        KoeStripOption(
                          value: 'quick',
                          label: i18n.tr('bench_preset_quick'),
                        ),
                        KoeStripOption(
                          value: 'protocols',
                          label: i18n.tr('bench_preset_protocols'),
                        ),
                        KoeStripOption(
                          value: 'full',
                          label: i18n.tr('bench_preset_full'),
                        ),
                      ],
                      selected: _preset,
                      onSelected: _applyPreset,
                    ),
                    if (_preset != 'quick') ...[
                      const SizedBox(height: 14),
                      Text(
                        i18n.tr('bench_protocols_label'),
                        style: KoeStreamTheme.mono(
                          context: context,
                          fontSize: 10.5,
                          color: colors.textMuted,
                        ),
                      ),
                      Wrap(
                        spacing: 8,
                        children: [
                          FilterChip(
                            label: const Text('WebRTC'),
                            selected: _includeWebRtc,
                            onSelected: (v) =>
                                setState(() => _includeWebRtc = v),
                          ),
                          FilterChip(
                            label: const Text('RTSP-TCP'),
                            selected: _includeRtspTcp,
                            onSelected: (v) =>
                                setState(() => _includeRtspTcp = v),
                          ),
                          FilterChip(
                            label: const Text('RTSP-UDP'),
                            selected: _includeRtspUdp,
                            onSelected: (v) =>
                                setState(() => _includeRtspUdp = v),
                          ),
                          FilterChip(
                            label: const Text('SRT'),
                            selected: _includeSrt,
                            onSelected: (v) => setState(() => _includeSrt = v),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Text(
                        i18n.tr('bench_security_label'),
                        style: KoeStreamTheme.mono(
                          context: context,
                          fontSize: 10.5,
                          color: colors.textMuted,
                        ),
                      ),
                      Wrap(
                        spacing: 8,
                        children: [
                          FilterChip(
                            label: const Text('ZeroTrustPqc'),
                            selected: _includePqc,
                            onSelected: (v) => setState(() => _includePqc = v),
                          ),
                          FilterChip(
                            label: const Text('Open'),
                            selected: _includeOpen,
                            onSelected: (v) => setState(() => _includeOpen = v),
                          ),
                        ],
                      ),
                      if (_preset == 'full') ...[
                        const SizedBox(height: 10),
                        Text(
                          i18n.tr('bench_resolutions_label'),
                          style: KoeStreamTheme.mono(
                            context: context,
                            fontSize: 10.5,
                            color: colors.textMuted,
                          ),
                        ),
                        Wrap(
                          spacing: 8,
                          children: [
                            FilterChip(
                              label: const Text('720p @ 30'),
                              selected: _res720p30,
                              onSelected: (v) =>
                                  setState(() => _res720p30 = v),
                            ),
                            FilterChip(
                              label: const Text('1080p @ 30'),
                              selected: _res1080p30,
                              onSelected: (v) =>
                                  setState(() => _res1080p30 = v),
                            ),
                            FilterChip(
                              label: const Text('1080p @ 60'),
                              selected: _res1080p60,
                              onSelected: (v) =>
                                  setState(() => _res1080p60 = v),
                            ),
                          ],
                        ),
                      ],
                    ],
                    const SizedBox(height: 14),
                    Text(
                      _preset == 'quick'
                          ? '~10s'
                          : '${scenarios.length} × 10s (≈ ${(estSecs / 60).toStringAsFixed(1)} min)',
                      style: KoeStreamTheme.mono(
                        context: context,
                        fontSize: 11.5,
                        color: colors.primaryAccent,
                      ),
                    ),
                  ],
                  if (running) ...[
                    LinearProgressIndicator(
                      value: prog == null
                          ? null
                          : (prog.total > 0
                              ? (prog.currentIndex - 1) / prog.total
                              : 0),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      prog == null
                          ? '${i18n.tr('av_bench_running')} ${widget.controller.benchmarkRemainingSecs}s'
                          : '${prog.currentIndex}/${prog.total} · ${prog.currentLabel}',
                      style: TextStyle(
                        color: colors.textMain,
                        fontSize: 13.5,
                        fontWeight: KoeStreamTheme.weightW590,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      prog == null
                          ? '10s'
                          : '${prog.phase} · ${prog.remainingSecs}s',
                      style: KoeStreamTheme.mono(
                        context: context,
                        fontSize: 11.5,
                        color: colors.textMuted,
                      ),
                    ),
                  ],
                  if (!running && _finished) ...[
                    Text(
                      widget.controller.lastBenchmarkSummary ??
                          i18n.tr('bench_suite_done'),
                      style: TextStyle(
                        color: widget.controller.lastSuiteResults.isNotEmpty &&
                                widget.controller.lastSuiteResults
                                    .every((r) => r['status'] != 'ok')
                            ? colors.coralRed
                            : colors.pulseGreen,
                        fontSize: 13.5,
                        fontWeight: KoeStreamTheme.weightW590,
                      ),
                    ),
                    if (widget.controller.lastSuiteResults.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      for (final r in widget.controller.lastSuiteResults)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 4),
                          child: Text(
                            r['status'] == 'ok'
                                ? '${r['protocol']} · ${r['security_mode']} (${r['resolution']}) → p50 ${r['rtt_p50_ms']} ms · jit ${r['jitter_mean_ms']} ms · ${r['fps_avg']} fps'
                                : '${r['protocol']} · ${r['security_mode']} → ${r['status']} (${r['error']})',
                            style: KoeStreamTheme.mono(
                              context: context,
                              fontSize: 11,
                              color: r['status'] == 'ok'
                                  ? colors.textBody
                                  : colors.coralRed,
                            ),
                          ),
                        ),
                    ],
                    if (_savedPath != null && _savedPath!.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Text(
                        '${i18n.tr('bench_saved_ok')}: $_savedPath',
                        style: KoeStreamTheme.mono(
                          context: context,
                          fontSize: 11,
                          color: colors.pulseGreen,
                        ),
                      ),
                    ],
                  ],
                ],
              ),
            ),
          ),
          actions: [
            if (running)
              TextButton(
                onPressed: () {
                  widget.controller.cancelBenchmarkSuite();
                  Navigator.of(context).pop();
                },
                child: Text(i18n.tr('transfer_cancel_btn')),
              )
            else if (_finished) ...[
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: Text(i18n.tr('close_btn')),
              ),
              OutlinedButton.icon(
                onPressed: () async {
                  await widget.controller.copyLastBenchmarkJson();
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(i18n.tr('bench_copied_ok'))),
                    );
                  }
                },
                icon: const Icon(Icons.copy_rounded, size: 15),
                label: Text(i18n.tr('bench_copy_json_btn')),
              ),
              FilledButton.icon(
                key: const Key('bench_save_json_btn'),
                onPressed: () async {
                  final path =
                      await widget.controller.saveBenchmarkJsonToFile();
                  if (mounted && path != null && path.isNotEmpty) {
                    setState(() => _savedPath = path);
                  }
                },
                icon: const Icon(Icons.save_outlined, size: 15),
                label: Text(i18n.tr('bench_save_json_btn')),
              ),
            ] else ...[
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: Text(i18n.tr('cancel_btn')),
              ),
              FilledButton.icon(
                key: const Key('bench_start_suite_btn'),
                onPressed: (_preset != 'quick' && scenarios.isEmpty)
                    ? null
                    : _start,
                icon: const Icon(Icons.speed_rounded, size: 15),
                label: Text(i18n.tr('bench_start_btn')),
              ),
            ],
          ],
        );
      },
    );
  }
}

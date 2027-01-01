import 'package:flutter/material.dart';
import '../i18n/app_localizations.dart';
import '../theme/koestream_theme.dart';
import 'update_controller.dart';

/// Subtle hairline banner shown when a new KoeStream release is available.
class UpdateBanner extends StatelessWidget {
  final UpdateController controller;

  const UpdateBanner({super.key, required this.controller});

  @override
  Widget build(BuildContext context) {
    final i18n = AppLocalizations.of(context);
    final colors = AppThemeColors.of(context);

    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        if (!controller.shouldShowBanner) {
          return const SizedBox.shrink();
        }
        final ver = controller.availableRelease?.version ?? '';
        final prog = controller.progress;
        final isDownloading = controller.state == UpdateCheckState.downloading;
        final isVerifying = controller.state == UpdateCheckState.verifying;
        final needsPerm = controller.state == UpdateCheckState.permissionRequired;
        final isReady = controller.state == UpdateCheckState.readyToInstall;

        final fraction = (prog != null && prog.totalBytes > 0)
            ? (prog.receivedBytes / prog.totalBytes).clamp(0.0, 1.0)
            : null;

        final label = isVerifying
            ? i18n.tr('update_verifying_sha256')
            : isDownloading
                ? i18n.tr('update_downloading_ver', params: {'ver': ver})
                : needsPerm
                    ? i18n.tr('update_android_perm_hint')
                    : isReady
                        ? i18n.tr('update_ready_notice', params: {'ver': ver})
                        : i18n.tr('update_available_notice', params: {'ver': ver});

        return Container(
          key: const Key('update_available_banner'),
          margin: const EdgeInsets.only(bottom: 14),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: colors.pulseGreen.withValues(alpha: 0.08),
            border: Border(
              left: BorderSide(color: colors.pulseGreen, width: 2),
              top: BorderSide(color: colors.border),
              right: BorderSide(color: colors.border),
              bottom: BorderSide(color: colors.border),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.system_update_rounded,
                    size: 16,
                    color: colors.pulseGreen,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      label,
                      style: TextStyle(
                        color: colors.textMain,
                        fontSize: 12.5,
                        fontWeight: KoeStreamTheme.weightW510,
                      ),
                    ),
                  ),
                  if (!isDownloading && !isVerifying) ...[
                    FilledButton(
                      key: const Key('update_install_btn'),
                      style: FilledButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                        minimumSize: const Size(0, 30),
                      ),
                      onPressed: controller.downloadAndInstall,
                      child: Text(
                        needsPerm
                            ? i18n.tr('update_retry_install_btn')
                            : i18n.tr('update_now_btn'),
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      icon: Icon(
                        Icons.close_rounded,
                        size: 16,
                        color: colors.textAsh,
                      ),
                      onPressed: controller.dismissBanner,
                    ),
                  ],
                ],
              ),
              if (isDownloading || isVerifying) ...[
                const SizedBox(height: 8),
                LinearProgressIndicator(
                  value: isVerifying ? null : fraction,
                  minHeight: 3,
                  color: colors.pulseGreen,
                  backgroundColor: colors.surfaceElevated,
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

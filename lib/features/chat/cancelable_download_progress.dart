import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../../state/messaging.dart' show MessagingService;

Future<void> cancelFileDownload(
  BuildContext context,
  MessagingService service,
  String contentId, {
  bool discardPartial = false,
}) async {
  final l = AppL10n.of(context);
  try {
    await service.cancelContentDownload(
      contentId,
      discardPartial: discardPartial,
    );
  } catch (_) {
    if (!context.mounted) return;
    ScaffoldMessenger.maybeOf(
      context,
    )?.showSnackBar(SnackBar(content: Text(l.fileDownloadCancelSaveFailed)));
  }
}

/// Progress ring whose centre is an explicit cancel affordance. The whole
/// circular hit target is tappable, while the visual remains compact enough for
/// file rows, voice notes, image previews, and round video messages.
class CancelableDownloadProgress extends StatelessWidget {
  const CancelableDownloadProgress({
    super.key,
    required this.progress,
    required this.onCancel,
    this.paused = false,
    this.size = 36,
    this.strokeWidth = 2.5,
    this.color,
  });

  final double? progress;
  final VoidCallback onCancel;
  final bool paused;
  final double size;
  final double strokeWidth;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final resolved = color ?? Theme.of(context).colorScheme.primary;
    final l = AppL10n.of(context);
    final target = InkResponse(
      onTap: onCancel,
      radius: size / 2 + 6,
      customBorder: const CircleBorder(),
      child: SizedBox.square(
        dimension: size,
        child: paused
            ? Icon(Icons.cancel_outlined, size: size, color: resolved)
            : Stack(
                alignment: Alignment.center,
                children: [
                  SizedBox.expand(
                    child: CircularProgressIndicator(
                      value: progress == null || progress == 0
                          ? null
                          : progress,
                      strokeWidth: strokeWidth,
                      color: resolved,
                    ),
                  ),
                  Icon(Icons.close_rounded, size: size * 0.48, color: resolved),
                ],
              ),
      ),
    );
    return Semantics(
      button: true,
      label: paused ? l.fileDownloadPaused : l.actionCancel,
      hint: paused ? l.actionCancel : null,
      child: paused
          ? Tooltip(
              message: l.fileDownloadPaused,
              excludeFromSemantics: true,
              child: target,
            )
          : target,
    );
  }
}

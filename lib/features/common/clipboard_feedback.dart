import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/error_journal.dart';
import '../../l10n/app_localizations.dart';

/// Wait for the platform's acknowledgement, rather than claiming success
/// when the method call is merely dispatched. A timed-out native operation
/// may still finish later, so the failure notice is deliberately uncertain.
///
/// Credential copy controls that schedule a secret's clipboard lifetime have
/// their own path; this helper does not replace or change that policy.
Future<bool> copyTextToClipboard(String text) async {
  try {
    await Clipboard.setData(
      ClipboardData(text: text),
    ).timeout(const Duration(seconds: 5));
    return true;
  } catch (error, stack) {
    errorJournal.record(
      kind: 'clipboard-copy',
      error: error,
      stack: stack,
      atMs: DateTime.now().millisecondsSinceEpoch,
    );
    return false;
  }
}

/// Common feedback for ordinary copy actions. Neither a disposed route nor
/// a retired identity should be used to publish a late completion.
Future<bool> copyTextWithFeedback(
  BuildContext context,
  String text, {
  required String successMessage,
  bool Function()? stillCurrent,
}) async {
  if (!context.mounted || stillCurrent?.call() == false) return false;
  final messenger = ScaffoldMessenger.maybeOf(context);
  final failed = AppL10n.of(context).clipboardCopyUnconfirmed;
  final copied = await copyTextToClipboard(text);
  if (!context.mounted ||
      stillCurrent?.call() == false ||
      messenger?.mounted != true) {
    return copied;
  }
  messenger!.showSnackBar(
    SnackBar(
      content: Text(copied ? successMessage : failed),
      duration: copied
          ? const Duration(seconds: 1)
          : const Duration(seconds: 4),
    ),
  );
  return copied;
}

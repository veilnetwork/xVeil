import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/app_localizations.dart';
import '../../state/app_controller.dart';
import '../splash/splash_screen.dart';

/// Shown while the in-process node is provisioned post-unlock. On the FIRST run
/// of an identity this includes a one-time identity proof-of-work (tens of
/// seconds) — the message says so explicitly so a switch doesn't read as "always
/// slow". The heavy work runs off the UI isolate, so this screen stays animated.
class PreparingScreen extends ConsumerWidget {
  const PreparingScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppL10n.of(context);

    final reason = ref.watch(
      appControllerProvider.select((s) => s.preparingReason),
    );
    final (title, body) = switch (reason) {
      PreparingReason.unlocking => (
        l10n.preparingUnlockTitle,
        l10n.preparingUnlockBody,
      ),
      PreparingReason.firstRunMining => (
        l10n.preparingFirstRunTitle,
        l10n.preparingFirstRunBody,
      ),
      PreparingReason.node => (l10n.preparingTitle, l10n.preparingBody),
    };
    return SplashScreen(
      stage: reason == PreparingReason.unlocking ? 2 : 3,
      title: title,
      body: body,
    );
  }
}

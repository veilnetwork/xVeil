import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/app_localizations.dart';
import '../../state/translation_model_controller.dart';
import '../../state/whisper_model_controller.dart';
import '../common/translation_github_sheet.dart';
import '../common/whisper_model_tile.dart';

class FirstModelOffer extends ConsumerWidget {
  const FirstModelOffer({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppL10n.of(context);
    final speech = ref.watch(whisperModelControllerProvider);
    final languages = ref.watch(translationModelsControllerProvider).installed;
    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      scrollable: true,
      title: Text(l.firstModelsTitle),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l.firstModelsBody(l.settingsTitle, l.settingsCatData)),
            const SizedBox(height: 12),
            ListTileTheme(
              contentPadding: EdgeInsets.zero,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const WhisperModelTile(downloadOnly: true),
                  const Divider(),
                  ListTile(
                    leading: const Icon(Icons.translate),
                    title: Text(l.translationGithubTitle),
                    subtitle: languages.isEmpty
                        ? null
                        : Text(
                            languages
                                .map((p) => '${p.from} → ${p.to}')
                                .join(', '),
                          ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => showTranslationGithubSheet(context),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(
            speech.isBusy || speech.isReady || languages.isNotEmpty
                ? l.actionDone
                : l.firstModelsLater,
          ),
        ),
      ],
    );
  }
}

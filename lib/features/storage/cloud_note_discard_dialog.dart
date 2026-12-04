import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';

Future<bool> confirmDiscardCloudNote(BuildContext context) async {
  final l = AppL10n.of(context);
  return await showDialog<bool>(
        context: context,
        useRootNavigator: false,
        builder: (context) => AlertDialog(
          title: Text(l.cloudNoteDiscardTitle),
          content: Text(l.cloudNoteDiscardBody),
          actions: [
            TextButton(
              autofocus: true,
              onPressed: () => Navigator.pop(context, false),
              child: Text(l.actionCancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(l.cloudNoteDiscard),
            ),
          ],
        ),
      ) ??
      false;
}

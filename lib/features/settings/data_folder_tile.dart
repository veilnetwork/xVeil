import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../data/storage/app_profile.dart';
import '../../l10n/app_localizations.dart';
import '../../state/storage_router_providers.dart';

bool get hasDesktopFolders =>
    Platform.isMacOS || Platform.isWindows || Platform.isLinux;

final dataFolderProvider = Provider<Future<Directory> Function()>((ref) {
  return () async {
    final path = ref.read(profileStorageRouterProvider)?.profileDirectory;
    return Directory(
      path ?? activeProfileDir((await getApplicationSupportDirectory()).path),
    );
  };
});

class DataFolderTile extends ConsumerWidget {
  const DataFolderTile({super.key, this.open = _open});

  final Future<bool> Function(Uri) open;

  static Future<bool> _open(Uri uri) =>
      launchUrl(uri, mode: LaunchMode.externalApplication);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppL10n.of(context);
    return ListTile(
      leading: const Icon(Icons.folder_open_outlined),
      title: Text(l.settingsOpenDataFolder),
      subtitle: Text(l.settingsOpenDataFolderHint),
      trailing: const Icon(Icons.open_in_new),
      onTap: () async {
        try {
          final directory = await ref.read(dataFolderProvider)();
          if (await directory.exists() &&
              context.mounted &&
              await open(directory.absolute.uri)) {
            return;
          }
        } catch (_) {
          // Don't expose the profile path in errors or logs.
        }
        if (context.mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text(l.settingsDataFolderError)));
        }
      },
    );
  }
}

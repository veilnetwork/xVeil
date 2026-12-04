import 'dart:convert';
import 'dart:typed_data';

import '../domain/content_manifest.dart';

/// File records share storage with container control files. An archive may
/// carry attachments and content manifests, but never create a master roster
/// (nor future files in that reserved namespace). Identity transfer has its
/// own explicit record and admission rules.
bool isTransferableFileId(String id) =>
    id.isNotEmpty && !id.startsWith('master:');

/// Decode the manifest and bind its piece layout to the archived file's id.
ContentManifest? archivedFileManifest(String id, Uint8List? bytes) {
  if (bytes == null || bytes.isEmpty) return null;
  try {
    final json = jsonDecode(utf8.decode(bytes));
    if (json is! Map<String, dynamic>) return null;
    final manifest = ContentManifest.fromJson(json);
    return manifest?.contentId == id ? manifest : null;
  } on FormatException {
    return null;
  }
}

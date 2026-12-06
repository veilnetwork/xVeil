import 'dart:convert';
import 'dart:typed_data';

import '../domain/content_manifest.dart';
import '../data/node/sovereign_identity_material.dart'
    show kSovereignBundleSetting, kSovereignIdentitySetting;

/// File records share storage with container control files. An archive may
/// carry attachments and content manifests, but never create a master roster
/// (nor future files in that reserved namespace). Identity transfer has its
/// own explicit record and admission rules, never a generic file record.
bool isTransferableFileId(String id) =>
    id.isNotEmpty &&
    !id.startsWith('master:') &&
    id != kSovereignBundleSetting &&
    id != kSovereignIdentitySetting;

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

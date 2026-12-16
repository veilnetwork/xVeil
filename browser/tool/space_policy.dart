import 'dart:convert';
import 'dart:js_interop';

// The host Flutter app imports native plugins. Compile its pure domain
// sources directly into this standalone worker without linking those plugins.
// ignore: avoid_relative_lib_imports
import '../../lib/domain/group.dart';
// ignore: avoid_relative_lib_imports
import '../../lib/domain/group_policy.dart';
// ignore: avoid_relative_lib_imports
import '../../lib/domain/space_channel.dart';

@JS('xveilFold')
external set fold(JSFunction value);

@JS('xveilVerifyEntry')
external JSBoolean verify(
  JSUint8Array pk,
  JSUint8Array bytes,
  JSUint8Array sig,
);

JSString evaluate(JSString data) {
  try {
    final bundle = jsonDecode(data.toDart) as Map;
    final manifest = SpaceManifest.fromJson(bundle['m']);
    final rows = bundle['c'] as List;
    if (manifest == null || !manifest.isSpace || rows.length > 64) {
      return ''.toJS;
    }
    final entries = rows.map((entry) => ControlEntry.fromJson(entry)!).toList();
    final result = foldControlLog(
      owner: manifest.owner,
      entries: entries,
      initialName: manifest.name,
      initialDescription: manifest.description ?? '',
      verify: (entry) =>
          entry.author == manifest.owner &&
          entry.groupId == manifest.groupId &&
          entry.isStructurallyValid &&
          verify(
            entry.authorPubKey.toJS,
            entry.canonicalBytes().toJS,
            entry.signature.toJS,
          ).toDart,
    );
    if (result.rejected.isNotEmpty ||
        result.accepted.length != entries.length) {
      return ''.toJS;
    }
    return jsonEncode([
      for (final channel in result.state.channels.values)
        if (!channel.archived && channel.access == SpaceChannelAccess.space)
          channel.name,
    ]).toJS;
  } catch (_) {
    return ''.toJS;
  }
}

void main() {
  fold = evaluate.toJS;
}

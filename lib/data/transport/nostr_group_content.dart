import 'dart:convert';

import '../../core/ids.dart';
import '../../domain/group_content.dart';
import 'wire_envelope.dart';

/// Request correlation for one contact and one mailbox direction. The holder
/// still verifies the signature, ACL and reference in GroupService. Nothing
/// here grants permission to serve a stream or to dial a peer.
class NostrGroupRequests {
  NostrGroupRequests(this.requester, this.holder);

  final NodeId requester;
  final NodeId holder;
  final _requests = <String, ({String cid, int ts})>{};
  static final _cid = RegExp(r'^[0-9a-f]{64}$');
  static final _nonce = RegExp(r'^[0-9a-f]{24}$');

  bool _fresh(int ts) {
    final now = DateTime.now().millisecondsSinceEpoch;
    return ts >= now - kGroupContentRequestWindow.inMilliseconds &&
        ts <= now + 30000;
  }

  String? admit(WireEnvelope frame) {
    final fid = frame.frameId;
    if (frame.kind != WireKind.groupContentRequest ||
        fid == null ||
        frame.id != null) {
      return null;
    }
    try {
      final r = GroupContentRequest.fromJson(jsonDecode(frame.body));
      if (r == null ||
          r.requester != requester ||
          !_cid.hasMatch(r.contentId) ||
          !_nonce.hasMatch(r.nonce) ||
          !_fresh(r.tsMs) ||
          r.signature.isEmpty ||
          fid !=
              'gcr:${r.groupId.hex}:${r.contentId}:${r.nonce}:${holder.hex}' ||
          frame.body != jsonEncode(r.toJson())) {
        return null;
      }
      final prior = _requests[fid];
      if (prior != null && prior.ts != r.tsMs) return null;
      _requests[fid] = (cid: r.contentId, ts: r.tsMs);
      if (_requests.length > 128) _requests.remove(_requests.keys.first);
      return fid;
    } on FormatException {
      return null;
    }
  }

  bool active(String id) {
    final request = _requests[id];
    return request != null && _fresh(request.ts);
  }

  /// Send only a small reference. Strip previews, piece hashes and any
  /// unrelated direct-chat metadata from the normal live manifest.
  WireEnvelope? reference(WireEnvelope frame, {required bool sending}) {
    if (frame.kind != WireKind.groupContentManifest ||
        frame.id != null ||
        (sending && frame.frameId != null)) {
      return null;
    }
    try {
      final data = jsonDecode(frame.body);
      if (data is! Map) return null;
      final cid = data['id'], name = data['name'], size = data['size'];
      if (cid is! String ||
          name is! String ||
          name.length > 512 ||
          size is! int ||
          size < 0) {
        return null;
      }
      final ref = jsonEncode({'ref': 1, 'id': cid, 'name': name, 'size': size});
      if (!sending && frame.body != ref) return null;
      String? match;
      for (final entry in _requests.entries) {
        if (entry.value.cid == cid &&
            _fresh(entry.value.ts) &&
            (sending || frame.frameId == entry.key)) {
          match = entry.key;
        }
      }
      if (match == null) return null;
      return groupContentManifestEnvelope(ref).withFrameId(match);
    } on FormatException {
      return null;
    }
  }
}

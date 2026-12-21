import 'dart:convert';

import '../../core/ids.dart';
import '../storage/storage.dart';
import '../transport/bootstrap_invite.dart';
import 'yggdrasil.dart';

/// One authenticated offer per contact, inside the active encrypted profile.
/// Never use the remote clock to extend a route's lifetime.
class YggdrasilContacts {
  YggdrasilContacts(this._store);
  final Storage _store;
  static const lifetime = Duration(days: 7);
  // Ignore pre-signature contact hints after upgrading.
  String _key(NodeId contact) => 'ygg.2.${contact.hex}';

  static BootstrapInvite? _parse(String raw) {
    try {
      final invite = BootstrapInvite.parse(raw);
      final t = invite.transport;
      if (t == null ||
          !isCanonicalYggdrasilEndpoint(t) ||
          raw != invite.toUri()) {
        return null;
      }
      return invite;
    } catch (_) {
      return null;
    }
  }

  // An imported address is a hint for one outgoing request. Never promote
  // it to an authenticated contact announcement or a discovery seed.
  static ContactRequestRoute? requestRoute(
    BootstrapInvite invite,
    String requestId,
    DateTime now,
  ) {
    try {
      final uri = invite.toUri();
      if (requestId.isEmpty ||
          invite.nonce.isEmpty ||
          _parse(uri)?.nodeId != invite.nodeId) {
        return null;
      }
      final value = jsonEncode([now.millisecondsSinceEpoch, uri, requestId]);
      if (utf8.encode(value).length <= 2048) {
        return (peer: invite.nodeId, requestId: requestId, value: value);
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  /// A fresh import can also update a previously queued request.
  Future<void> rememberRequest(
    BootstrapInvite invite,
    String requestId,
    DateTime now,
  ) async {
    final route = requestRoute(invite, requestId, now);
    if (route == null) return;
    try {
      await _store.putSetting(contactRequestRouteKey(route.peer), route.value);
    } catch (_) {
      // The current dial can still succeed without a durable refresh.
    }
  }

  Future<BootstrapInvite?> pendingRequest(
    NodeId peer,
    DateTime now, {
    String? requestId,
  }) async {
    try {
      final raw = await _store.getSetting(contactRequestRouteKey(peer));
      if (raw == null || raw.isEmpty) return null;
      final row = jsonDecode(raw);
      if (row is! List ||
          row.length != 3 ||
          row[2] is! String ||
          row[2] == '') {
        return null;
      }
      if (requestId != null && requestId != row[2]) return null;
      final age = Duration(
        milliseconds: now.millisecondsSinceEpoch - (row[0] as int),
      );
      if (age.isNegative || age >= lifetime) return null;
      final invite = _parse(row[1] as String);
      if (invite == null || invite.nodeId != peer || invite.nonce.isEmpty) {
        return null;
      }
      if (await _store.getSetting(yggdrasilSetting) != '1') return null;
      final contact = await _store.getContact(peer);
      return contact?.outgoingRequestId == row[2] ? invite : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> remember(
    NodeId contact,
    NodeId owner,
    List<String> offers,
    DateTime now,
  ) async {
    try {
      String? route;
      for (final raw in offers) {
        if (_parse(raw)?.nodeId == owner) {
          route = raw;
          break;
        }
      }
      final key = _key(contact);
      final old = await _store.getSetting(key);
      if (route == null) {
        if (old != null && old.isNotEmpty) await _store.putSetting(key, '');
        return;
      }
      // Avoid a padded volume commit on each repeated announcement.
      final previous = _decode(old, now);
      if (previous != null &&
          previous.uri == route &&
          previous.age < const Duration(days: 1)) {
        return;
      }
      final value = jsonEncode([now.millisecondsSinceEpoch, route]);
      if (utf8.encode(value).length <= 2048) {
        await _store.putSetting(key, value);
      }
    } catch (_) {
      // Best effort only. Never log the endpoint or stop a live dial.
    }
  }

  ({String uri, Duration age})? _decode(String? raw, DateTime now) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final row = jsonDecode(raw);
      if (row is! List || row.length != 2) return null;
      final age = Duration(
        milliseconds: now.millisecondsSinceEpoch - (row[0] as int),
      );
      if (age.isNegative || age >= lifetime) return null;
      return (uri: row[1] as String, age: age);
    } catch (_) {
      return null;
    }
  }

  Future<BootstrapInvite?> lookup(NodeId contact, DateTime now) async {
    try {
      final row = _decode(await _store.getSetting(_key(contact)), now);
      return row == null ? null : _parse(row.uri);
    } catch (_) {
      return null;
    }
  }
}

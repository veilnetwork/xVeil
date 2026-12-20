// The addresses this device reached before, kept across restarts.
//
// Reported from the field: "узлы, которые получаем через Nostr / mainline DHT
// не сохраняются между перезапусками — клиент их заново набирает как будто".
// True, and visible in the code rather than only in the behaviour: a peer met
// at a meeting point goes into the runtime's in-memory table and nowhere else.
// `save_config` is called from an admin command and from tests, by nothing on
// any discovery path — so every launch paid the whole discovery round again,
// and a client that came up while its seed was between announce windows found
// nobody at all.
//
// Fixing it inside veil does not work for this app: the config a node boots
// from is composed fresh each time and laid into a runtime directory that is
// recreated, so anything the node wrote there would be gone before it could be
// read. The durable place is the container, which only the app can reach.
//
// WHAT IS KEPT IS AN ADDRESS AND NOTHING ELSE. Not a key, not a claim about
// who is there — the snapshot the node gives has no public key in it, and a
// remembered address takes the same road a rendezvous address does: dial, and
// let the handshake say who answered. That is why this feeds
// `global.remembered_peers` rather than `[[bootstrap_peers]]`, which demands a
// public key this device never had.

import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../storage/storage.dart';
import 'network_flavor.dart';
import 'rendezvous_settings.dart';
import 'yggdrasil.dart';

/// The old unscoped list cannot prove which meeting point produced it.
/// Keep it untouched, but do not use it for a new scoped boot.
const String kRememberedPeersSetting = 'peers:remembered.v2';
const int kMaxRememberedPeerScopes = 4;

/// Scope of a local discovery shortcut, not a membership credential.
/// The name/key combination and build network are snapshotted at boot.
/// Do not include this value or its inputs in diagnostics.
String? rememberedPeerScope(RendezvousSettings? settings) {
  if (settings == null || !settings.isValid) return null;
  return sha256
      .convert(
        utf8.encode(
          jsonEncode([
            'xveil.remembered-peers.v2',
            veilNetwork.assetDir,
            settings.effectiveName,
            settings.key,
            settings.isDefault,
          ]),
        ),
      )
      .toString();
}

final _scopePattern = RegExp(r'^[0-9a-f]{64}$');

/// How many to keep.
///
/// Small on purpose. The list is dialled at boot under the same budget the
/// rendezvous uses, so a long one buys nothing but time spent on addresses
/// that went away — and the point is to be in session before the first
/// meeting-point pass, not to rebuild the whole network from disk.
const int kMaxRememberedPeers = 12;

/// One address, and when this device last saw somebody at it.
class RememberedPeer {
  const RememberedPeer({required this.transport, required this.lastSeenMs});

  final String transport;
  final int lastSeenMs;

  Map<String, Object?> toJson() => {'t': transport, 's': lastSeenMs};

  static RememberedPeer? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final transport = raw['t'];
    final seen = raw['s'];
    if (transport is! String || transport.isEmpty) return null;
    return RememberedPeer(
      transport: transport,
      lastSeenMs: seen is int ? seen : 0,
    );
  }
}

/// Fold what was just seen into what was already known.
///
/// The persisted list is already in observation order (newest batch first).
/// This order, rather than a calendar timestamp, is the recency record:
/// correcting the clock must not make old addresses outrank a live snapshot.
/// [RememberedPeer.lastSeenMs] remains calendar metadata.
List<RememberedPeer> mergeRemembered(
  Iterable<RememberedPeer> held,
  Iterable<String> seenNow, {
  required int nowMs,
  int max = kMaxRememberedPeers,
}) {
  final byTransport = <String, RememberedPeer>{};
  for (final transport in seenNow) {
    final clean = transport.trim();
    // Contact addresses must never become unpinned discovery seeds.
    if (clean.isEmpty || isYggdrasilTransport(clean)) continue;
    byTransport.putIfAbsent(
      clean,
      () => RememberedPeer(transport: clean, lastSeenMs: nowMs),
    );
  }
  for (final peer in held) {
    if (peer.transport.isEmpty || isYggdrasilTransport(peer.transport)) {
      continue;
    }
    byTransport.putIfAbsent(peer.transport, () => peer);
  }
  return byTransport.values.take(max).toList();
}

/// Read only the cache for the requested boot scope. A corrupt or absent
/// cache costs a shortcut; it never grants another scope's discovery record.
Future<List<RememberedPeer>> readRememberedPeers(
  Storage storage, {
  required String scope,
}) async => (await _readRememberedScopes(storage))[scope] ?? const [];

Future<Map<String, List<RememberedPeer>>> _readRememberedScopes(
  Storage storage,
) async {
  try {
    final raw = await storage.getSetting(kRememberedPeersSetting);
    if (raw == null || raw.isEmpty) return {};
    final decoded = jsonDecode(raw);
    if (decoded is! List) return {};
    final scopes = <String, List<RememberedPeer>>{};
    for (final entry in decoded) {
      if (entry is! Map) continue;
      final scope = entry['scope'];
      final peers = entry['peers'];
      if (scope is! String ||
          !_scopePattern.hasMatch(scope) ||
          peers is! List) {
        continue;
      }
      scopes.putIfAbsent(
        scope,
        () => mergeRemembered(
          [for (final peer in peers) ?RememberedPeer.fromJson(peer)],
          const [],
          nowMs: 0,
        ),
      );
      if (scopes.length >= kMaxRememberedPeerScopes) break;
    }
    return scopes;
  } catch (_) {
    return {};
  }
}

/// Fold [seenNow] in and write the result back.
///
/// Answers what is now held, so a caller can log it without reading again —
/// and WHETHER IT LANDED. A failed write is not worth failing a session over,
/// but a caller that records the set as remembered on the strength of this
/// call alone never retries it: the same peers are already "remembered", so
/// nothing changes, so nothing is written for the rest of the session
/// (report27 X22).
Future<({List<RememberedPeer> kept, bool stored})> rememberPeers(
  Storage storage,
  Iterable<String> seenNow, {
  required String scope,
  int? nowMs,
  int max = kMaxRememberedPeers,
  bool Function()? current,
  void Function(Future<void>)? onWrite,
}) async {
  if (!_scopePattern.hasMatch(scope)) {
    return (kept: const <RememberedPeer>[], stored: false);
  }
  final scopes = await _readRememberedScopes(storage);
  final held = scopes.remove(scope) ?? const <RememberedPeer>[];
  final merged = mergeRemembered(
    held,
    seenNow,
    nowMs: nowMs ?? DateTime.now().millisecondsSinceEpoch,
    max: max,
  );
  if (current?.call() == false) return (kept: held, stored: false);
  try {
    final write = storage.putSetting(
      kRememberedPeersSetting,
      jsonEncode([
        {
          'scope': scope,
          'peers': [for (final peer in merged) peer.toJson()],
        },
        for (final entry in scopes.entries.take(kMaxRememberedPeerScopes - 1))
          {
            'scope': entry.key,
            'peers': [for (final peer in entry.value) peer.toJson()],
          },
      ]),
    );
    onWrite?.call(write);
    await write;
  } catch (_) {
    // A write that will not land is not worth failing a session over: the
    // next launch simply starts from the meeting points, which is where it
    // started before any of this existed. The caller is told, so it can try
    // again rather than believe this one.
    return (kept: merged, stored: false);
  }
  return (kept: merged, stored: true);
}

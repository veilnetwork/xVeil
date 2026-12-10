// Peer nickname bindings — brick 4-3 of the nicknames epic
// (doc/NICKNAMES-DESIGN.md, "Безопасность перехвата").
//
// When a contact is added via @name, the RESOLVED node id is pinned and the
// name is stored NEXT TO it (encrypted settings KV, per identity). From then
// on the binding is display-only: a nickname changing owners NEVER re-points
// the contact. Instead, a periodic re-verify marks the binding
// `ownerChanged`, and the chat UI shows a warning next to the name — the
// user talks to the SAME person; only the public label moved.
//
// The LOCAL alias always outranks the nickname in UI (alias is what the
// user chose; the @name is network metadata).

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:veil_flutter/veil_flutter.dart' as veil;

import '../core/boot_session_clock.dart';
import '../core/ids.dart';
import '../data/storage/storage.dart';
import 'messaging.dart';
import 'providers.dart';

/// A `@name` remembered for a contact (pinned by node id).
class PeerNickname {
  const PeerNickname({
    required this.name,
    required this.checkedAtUnix,
    required this.ownerChanged,
    this.checkBootMarker,
    this.checkUptimeUs,
  });

  factory PeerNickname.checked({
    required String name,
    required int checkedAtUnix,
    required bool ownerChanged,
    required BootSessionClock? boot,
  }) {
    final uptime = boot?.read();
    return PeerNickname(
      name: name,
      checkedAtUnix: checkedAtUnix,
      ownerChanged: ownerChanged,
      checkBootMarker: uptime == null ? null : boot!.marker,
      checkUptimeUs: uptime?.inMicroseconds,
    );
  }

  /// Normalized name (no `@`).
  final String name;

  /// Unix seconds of the last resolve-verify (0 = never verified).
  final int checkedAtUnix;
  // Encrypted profile-local evidence only, never sent to the resolver.
  final String? checkBootMarker;
  final int? checkUptimeUs;

  /// The last verify resolved this name to a DIFFERENT node id — the name
  /// has a new public owner. The contact stays pinned; UI must warn.
  final bool ownerChanged;

  bool needsRecheck(int nowUnix, BootSessionClock? boot) {
    if (checkedAtUnix == 0) return true;
    final checked = checkUptimeUs;
    if (checked != null && checked >= 0 && boot?.marker == checkBootMarker) {
      final now = boot?.read()?.inMicroseconds;
      if (now != null && now >= checked) {
        return now - checked >= _recheckAfter.inMicroseconds;
      }
    }
    // Old records / different boot: a future local stamp cannot establish
    // recent verification. It must not freeze the warning for years.
    return nowUnix < checkedAtUnix ||
        nowUnix - checkedAtUnix >= _recheckAfter.inSeconds;
  }

  Map<String, dynamic> toJson() => {
    'name': name,
    'at': checkedAtUnix,
    'changed': ownerChanged,
    if (checkBootMarker != null && checkUptimeUs != null)
      'elapsed': {
        'boot': checkBootMarker,
        'uptimeUs': checkUptimeUs,
        'wall': checkedAtUnix,
      },
  };

  static PeerNickname? fromJson(Object? raw) {
    if (raw is! Map<String, dynamic>) return null;
    final name = raw['name'];
    if (name is! String || name.isEmpty) return null;
    final at = raw['at'];
    final checked = at is num && at.isFinite ? at.toInt() : 0;
    final elapsed = raw['elapsed'];
    final valid =
        elapsed is Map &&
        elapsed['boot'] is String &&
        RegExp(r'^[0-9a-f]{64}$').hasMatch(elapsed['boot'] as String) &&
        elapsed['uptimeUs'] is int &&
        (elapsed['uptimeUs'] as int) >= 0 &&
        elapsed['wall'] == checked;
    return PeerNickname(
      name: name,
      checkedAtUnix: checked,
      ownerChanged: raw['changed'] == true,
      checkBootMarker: valid ? elapsed['boot'] as String : null,
      checkUptimeUs: valid ? elapsed['uptimeUs'] as int : null,
    );
  }
}

String _kPeerNickname(String peerHex) => 'nickname.peer:$peerHex';

/// Re-verify cadence: a binding older than this is re-resolved on next view.
const _recheckAfter = Duration(hours: 6);

/// Remember `name` (normalized) for `peerHex` — called when a contact is
/// added via @name resolve, with the freshly proven owner. Callers holding a
/// ref should `ref.invalidate(peerNicknameProvider(peerHex))` afterwards.
Future<void> savePeerNickname(
  Storage storage,
  String peerHex,
  String name,
) async {
  final boot = await discoverBootSessionClock();
  final binding = PeerNickname.checked(
    name: name,
    checkedAtUnix: DateTime.now().millisecondsSinceEpoch ~/ 1000,
    ownerChanged: false,
    boot: boot,
  );
  await storage.putSetting(_kPeerNickname(peerHex), jsonEncode(binding));
}

/// Smoke/debug driver: mark the stored binding stale (checkedAtUnix=0) so
/// the next [peerNicknameProvider] read re-verifies immediately — the
/// production cadence is [_recheckAfter], undrivable in a device smoke.
/// Returns false when the peer has no binding.
Future<bool> markPeerNicknameStale(Storage storage, String peerHex) async {
  final raw = await storage.getSetting(_kPeerNickname(peerHex));
  if (raw == null) return false;
  PeerNickname? binding;
  try {
    binding = PeerNickname.fromJson(jsonDecode(raw));
  } catch (_) {
    return false;
  }
  if (binding == null) return false;
  final stale = PeerNickname(
    name: binding.name,
    checkedAtUnix: 0,
    ownerChanged: binding.ownerChanged,
  );
  await storage.putSetting(_kPeerNickname(peerHex), jsonEncode(stale));
  return true;
}

/// The stored binding for a peer, re-verified in the background when stale:
/// resolve the name and compare the CURRENT owner to the pinned node id.
/// Resolve failures (offline, timeout) leave the binding as-is — `changed`
/// only flips on a POSITIVE mismatch, never on a lookup error.
final peerNicknameBootClockProvider = FutureProvider<BootSessionClock?>(
  (ref) => discoverBootSessionClock(),
);
final peerNicknameWallClockProvider = Provider<int Function()>(
  (ref) =>
      () => DateTime.now().millisecondsSinceEpoch ~/ 1000,
);
final peerNicknameResolverProvider = Provider<Future<String?> Function(String)>(
  (ref) => (name) async {
    final selfHex = await ref.read(messagingServiceProvider).savedSelfHex();
    final Uint8List self = NodeId.fromHex(selfHex).bytes;
    final resolved = await veil.resolveNicknameAsync(
      selfNodeId: self,
      name: name,
    );
    return resolved == null ? null : NodeId(resolved.ownerNodeId).hex;
  },
);

final peerNicknameProvider = FutureProvider.family<PeerNickname?, String>((
  ref,
  peerHex,
) async {
  final storage = ref.watch(storageProvider);
  final raw = await storage.getSetting(_kPeerNickname(peerHex));
  if (raw == null) return null;
  PeerNickname? binding;
  try {
    binding = PeerNickname.fromJson(jsonDecode(raw));
  } catch (_) {
    return null;
  }
  if (binding == null) return null;

  final boot = await ref.read(peerNicknameBootClockProvider.future);
  if (!ref.mounted) return binding;
  final now = ref.read(peerNicknameWallClockProvider)();
  if (!binding.needsRecheck(now, boot)) return binding;

  try {
    final ownerHex = await ref.read(peerNicknameResolverProvider)(binding.name);
    if (!ref.mounted) return binding;
    // No positive result: retain the previous warning and retry later.
    final updated = PeerNickname.checked(
      name: binding.name,
      checkedAtUnix: ref.read(peerNicknameWallClockProvider)(),
      ownerChanged: ownerHex == null
          ? binding.ownerChanged
          : ownerHex != peerHex,
      boot: boot,
    );
    await storage.putSetting(_kPeerNickname(peerHex), jsonEncode(updated));
    return updated;
  } catch (_) {
    // Lookup machinery unavailable (no embedded node yet) — show as stored.
    return binding;
  }
});

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/crypto/blake3.dart';
import 'package:xveil/data/node/space_discovery_transport.dart';
import 'package:xveil/domain/cloud_capability.dart';
import 'package:xveil/domain/public_directory_pointer.dart';
import 'package:xveil/domain/space_discovery_carrier.dart';
import 'package:xveil/state/public_directory_service.dart';

/// A deterministic stand-in for identity signing: the "signature" is a hash
/// over (secret || message) and verification recomputes it, so a wrong signer
/// or tampered message fails exactly like real Ed25519 would for these tests.
class _FakeIdentity {
  _FakeIdentity(int seed)
    : publicKey = Uint8List.fromList(List.filled(32, seed)) {
    nodeId = NodeId(blake3Hash(publicKey));
  }

  final Uint8List publicKey;
  late final NodeId nodeId;

  ({Uint8List signature, Uint8List publicKey}) sign(Uint8List message) {
    final sig = blake3Hash(
      (BytesBuilder(copy: false)
            ..add(publicKey)
            ..add(message))
          .toBytes(),
    );
    return (
      signature: Uint8List.fromList([...sig, ...sig]),
      publicKey: publicKey,
    );
  }
}

bool _fakeVerify({
  required NodeId signer,
  required Uint8List publicKey,
  required Uint8List message,
  required Uint8List signature,
}) {
  if (signature.length != 64) return false;
  final expected = blake3Hash(
    (BytesBuilder(copy: false)
          ..add(publicKey)
          ..add(message))
        .toBytes(),
  );
  final want = Uint8List.fromList([...expected, ...expected]);
  if (want.length != signature.length) return false;
  for (var i = 0; i < want.length; i++) {
    if (want[i] != signature[i]) return false;
  }
  return true;
}

/// In-memory DHT keyed by (routeKind, routeBody). publish stores under the
/// signer-declared route; resolve returns everything under the queried route.
class _FakeDiscoveryTransport implements SpaceDiscoveryTransport {
  final Map<String, List<Uint8List>> _store = {};
  int publishCount = 0;
  Future<void> Function()? beforePublish;

  String _key(SpaceDiscoveryCarrierRoute route) =>
      '${route.kind.index}:${route.body.join(',')}';

  @override
  Future<void> publish(Uint8List record) async {
    publishCount++;
    await beforePublish?.call();
    final carrier = SpaceDiscoveryCarrier.fromBytes(record);
    if (carrier == null) throw StateError('bad record');
    // Mimic the native store: one value per (key), last-writer wins for the
    // same holder (a fresh republish replaces the stale one).
    _store[_key(carrier.route)] = [record];
  }

  @override
  Future<List<Uint8List>> resolve(
    SpaceDiscoveryCarrierRoute route, {
    Duration timeout = const Duration(seconds: 8),
  }) async => List.of(_store[_key(route)] ?? const []);
}

void main() {
  group('public directory capability lifetime', () {
    const key = 'publicdir.published.v1';
    final owner = _FakeIdentity(42);
    const expiry = 200000;
    var clock = 100000;
    Future<({String link, String shareId})> folderLink() async {
      final link = await CloudCapabilityCodec.createFolder(
        folderName: 'Fixture',
        listingRevision: 1,
        expiresAtMs: expiry,
        servicePublicKey: Uint8List(32),
        appId: Uint8List(32),
        endpointId: 42,
      );
      final parsed =
          await CloudCapabilityCodec.parseLink(link) as ParsedCloudFolderLink;
      return (
        link: link,
        shareId: base64Url
            .encode(parsed.capability.shareId)
            .replaceAll('=', ''),
      );
    }

    PublicDirectoryService open(
      _FakeDiscoveryTransport transport,
      Map<String, String> kv,
      Future<bool> Function(String) revoke, {
      Future<HostedFolderLifetime> Function(String, String)? lifetime,
    }) {
      final service = PublicDirectoryService(
        transport: transport,
        selfId: owner.nodeId,
        selfPublicKey: owner.publicKey,
        sign: owner.sign,
        verify: _fakeVerify,
        putSetting: (k, v) async => kv[k] = v,
        getSetting: (k) async => kv[k],
        resolveNickname: (_) async => owner.nodeId,
        revokeShare: revoke,
        localFolderLifetime: lifetime,
        now: () => DateTime.fromMillisecondsSinceEpoch(clock),
        republishEvery: null,
      );
      addTearDown(service.close);
      return service;
    }

    setUp(() => clock = 100000);

    test('carrier expires with folder; expired directory withdraws', () async {
      final transport = _FakeDiscoveryTransport();
      final kv = <String, String>{};
      final revoked = <String>[];
      final service = open(transport, kv, (id) async {
        revoked.add(id);
        return true;
      });
      final folder = await folderLink();
      expect(
        await service.publish(
          folderId: 'folder',
          shareId: folder.shareId,
          link: folder.link,
          title: 'Fixture',
        ),
        isTrue,
      );
      expect(
        (await service.resolveByNodeId(owner.nodeId))!.expiresAtUnixMs,
        expiry,
      );
      clock = expiry;
      await service.republishNow();
      expect(revoked, [folder.shareId]);
      expect(transport.publishCount, 1);
      expect(await service.resolveByNodeId(owner.nodeId), isNull);
      expect(service.status.isPublished, isFalse);
      expect(kv[key], '{}');
    });

    test(
      'a calendar refusal pauses the owned directory across restart',
      () async {
        final transport = _FakeDiscoveryTransport();
        final kv = <String, String>{};
        final revoked = <String>[];
        final folder = await folderLink();
        var lifetime = HostedFolderLifetime.live;
        PublicDirectoryService make() => open(
          transport,
          kv,
          (id) async {
            revoked.add(id);
            return true;
          },
          lifetime: (id, link) async {
            expect(id, folder.shareId);
            expect(link, folder.link);
            return lifetime;
          },
        );
        final service = make();
        expect(
          await service.publish(
            folderId: 'folder',
            shareId: folder.shareId,
            link: folder.link,
            title: 'Fixture',
          ),
          isTrue,
        );
        final saved = kv[key];
        expect(transport.publishCount, 1);

        clock = expiry + const Duration(days: 3650).inMilliseconds;
        lifetime = HostedFolderLifetime.calendarRefused;
        await service.republishNow();
        expect(service.status.isPublished, isTrue);
        expect(service.status.withdrawalPending, isFalse);
        expect(kv[key], saved);
        expect(revoked, isEmpty);
        expect(transport.publishCount, 1);
        final again = await service.publishWithStatus(
          folderId: 'folder',
          shareId: folder.shareId,
          link: folder.link,
          title: 'Fixture',
        );
        expect(again.accepted, isTrue);
        expect(again.published, isFalse);
        await service.close();

        final reopened = make();
        await reopened.start();
        expect(reopened.status.isPublished, isTrue);
        expect(revoked, isEmpty);
        expect(transport.publishCount, 1);
        clock = 150000;
        lifetime = HostedFolderLifetime.live;
        await reopened.republishNow();
        expect(transport.publishCount, 2);
        expect(
          (await reopened.resolveByNodeId(owner.nodeId))!.link,
          folder.link,
        );
        expect(revoked, isEmpty);

        // The original local duration has ended. A calendar that still admits
        // the signed link cannot keep this locally hosted directory published.
        lifetime = HostedFolderLifetime.ended;
        await reopened.republishNow();
        expect(revoked, [folder.shareId]);
        expect(transport.publishCount, 2);
        expect(kv[key], '{}');
      },
    );

    test('an unavailable owner lifetime defers instead of revoking', () async {
      final transport = _FakeDiscoveryTransport();
      final kv = <String, String>{};
      final revoked = <String>[];
      final folder = await folderLink();
      var unavailable = false;
      final service = open(
        transport,
        kv,
        (id) async {
          revoked.add(id);
          return true;
        },
        lifetime: (_, _) async {
          if (unavailable) {
            throw StateError('temporary fixture storage refusal');
          }
          return HostedFolderLifetime.live;
        },
      );
      expect(
        await service.publish(
          folderId: 'folder',
          shareId: folder.shareId,
          link: folder.link,
          title: 'Fixture',
        ),
        isTrue,
      );
      unavailable = true;
      clock = expiry;
      await service.republishNow();
      expect(revoked, isEmpty);
      expect(transport.publishCount, 1);
      expect(service.status.withdrawalPending, isFalse);
      // Explicit withdrawal is independent of the optional lifetime lookup.
      await service.withdraw();
      expect(revoked, [folder.shareId]);
      expect(kv[key], '{}');
    });

    test(
      'a timed-out local lifetime check is coalesced until it settles',
      () async {
        final transport = _FakeDiscoveryTransport();
        final folder = await folderLink();
        final pending = Completer<HostedFolderLifetime>();
        var blocked = false;
        var reads = 0;
        final revoked = <String>[];
        final service = open(
          transport,
          {},
          (id) async {
            revoked.add(id);
            return true;
          },
          lifetime: (_, _) async {
            if (!blocked) return HostedFolderLifetime.live;
            reads++;
            return pending.future;
          },
        );
        expect(
          await service.publish(
            folderId: 'folder',
            shareId: folder.shareId,
            link: folder.link,
            title: 'Fixture',
          ),
          isTrue,
        );
        blocked = true;
        try {
          await runZoned(
            () async {
              await service.republishNow();
              await service.republishNow();
            },
            zoneSpecification: ZoneSpecification(
              createTimer: (_, parent, zone, duration, callback) =>
                  parent.createTimer(
                    zone,
                    duration == const Duration(seconds: 5)
                        ? const Duration(milliseconds: 20)
                        : duration,
                    callback,
                  ),
            ),
          );
          expect(reads, 1);
          expect(transport.publishCount, 1);
          expect(revoked, isEmpty);
        } finally {
          pending.complete(HostedFolderLifetime.live);
          blocked = false;
        }
        await pumpEventQueue();
        await service.republishNow();
        expect(transport.publishCount, 2);
      },
    );

    test('expired pending publication never sends after restart', () async {
      final transport = _FakeDiscoveryTransport();
      final folder = await folderLink();
      final kv = <String, String>{
        key: jsonEncode(
          PublicDirectoryStatus(
            folderId: 'folder',
            shareId: folder.shareId,
            link: folder.link,
            publicationPending: true,
          ).toJson(),
        ),
      };
      var revokeWorks = false;
      final service = open(transport, kv, (_) async => revokeWorks);
      clock = expiry;
      await service.start();
      expect(transport.publishCount, 0);
      expect(service.status.withdrawalPending, isTrue);
      expect(service.status.shareId, folder.shareId);
      expect((jsonDecode(kv[key]!) as Map)['withdrawalPending'], isTrue);
      revokeWorks = true;
      await service.republishNow();
      expect(kv[key], '{}');
      expect(transport.publishCount, 0);
    });

    test('legacy carrier with longer lifetime hides expired link', () async {
      final transport = _FakeDiscoveryTransport();
      final folder = await folderLink();
      await transport.publish(
        signPublicDirectoryRecord(
          owner: owner.nodeId,
          ownerPublicKey: owner.publicKey,
          title: 'Fixture',
          link: folder.link,
          issuedAtUnixMs: clock,
          expiresAtUnixMs:
              clock + kSpaceDiscoveryCarrierLifetime.inMilliseconds,
          sign: owner.sign,
        ),
      );
      final service = open(transport, {}, (_) async => true);
      expect(await service.resolveByNodeId(owner.nodeId), isNotNull);
      clock = expiry;
      expect(await service.resolveByNodeId(owner.nodeId), isNull);
      expect(
        (await service.publishWithStatus(
          folderId: 'folder',
          shareId: folder.shareId,
          link: folder.link,
          title: 'Fixture',
        )).accepted,
        isFalse,
      );
      expect(transport.publishCount, 1);
    });
  });

  group('durable directory replacement', () {
    const key = 'publicdir.published.v1';
    const old =
        '{"folderId":"old","shareId":"old-share",'
        '"link":"xveil://cloud/v1#old","title":"Old","ts":1}';
    PublicDirectoryService build(
      _FakeDiscoveryTransport transport,
      Map<String, String> kv, {
      Future<void> Function(String, String)? write,
      Future<bool> Function(String)? revoke,
      DateTime Function()? now,
      Duration Function()? elapsed,
    }) {
      final owner = _FakeIdentity(22);
      final service = PublicDirectoryService(
        transport: transport,
        selfId: owner.nodeId,
        selfPublicKey: owner.publicKey,
        sign: owner.sign,
        verify: _fakeVerify,
        putSetting: write ?? ((k, v) async => kv[k] = v),
        getSetting: (k) async => kv[k],
        resolveNickname: (_) async => null,
        revokeShare: revoke ?? ((_) async => true),
        now: now ?? (() => DateTime.fromMillisecondsSinceEpoch(100000)),
        elapsed: elapsed,
        republishEvery: null,
      );
      addTearDown(service.close);
      return service;
    }

    Future<PublicDirectoryPublishResult> replace(PublicDirectoryService s) =>
        s.publishWithStatus(
          folderId: 'new',
          shareId: 'new-share',
          link: 'xveil://cloud/v1#new',
          title: 'New',
        );

    test(
      'verified intent refusal does not send or forget previous directory',
      () async {
        final transport = _FakeDiscoveryTransport();
        final kv = <String, String>{key: old};
        final revokes = <String>[];
        final service = build(
          transport,
          kv,
          write: (k, v) async {
            if ((jsonDecode(v) as Map)['publicationPending'] == true) {
              throw StateError('fixture intent refused');
            }
            kv[k] = v;
          },
          revoke: (id) async {
            revokes.add(id);
            return true;
          },
        );
        final result = await replace(service);
        expect(result.accepted, isFalse);
        expect(result.published, isFalse);
        expect(transport.publishCount, 0);
        expect(service.status.shareId, 'old-share');
        expect(kv[key], old);
        expect(revokes, isEmpty);
      },
    );

    test(
      'failed final publication write preserves new and old references across restart',
      () async {
        final transport = _FakeDiscoveryTransport();
        final kv = <String, String>{key: old};
        final revokes = <String>[];
        var refuseFinal = true;
        PublicDirectoryService open() => build(
          transport,
          kv,
          write: (k, v) async {
            final row = jsonDecode(v) as Map;
            if (refuseFinal &&
                row['shareId'] == 'new-share' &&
                row['publicationPending'] != true) {
              throw StateError('fixture confirmation refused');
            }
            kv[k] = v;
          },
          revoke: (id) async {
            revokes.add(id);
            return true;
          },
        );
        final service = open();
        final result = await replace(service);
        expect(result.accepted, isTrue);
        expect(result.published, isFalse);
        expect(service.status.publicationPending, isTrue);
        expect((jsonDecode(kv[key]!) as Map)['retiringShareId'], 'old-share');
        expect(transport.publishCount, 1);
        expect(revokes, isEmpty);
        await service.republishNow();
        expect(
          transport.publishCount,
          1,
          reason: 'save retry needs no duplicate send',
        );
        await service.close();
        refuseFinal = false;
        final reopened = open();
        await reopened.start();
        expect(reopened.status.shareId, 'new-share');
        expect(reopened.status.publicationPending, isFalse);
        expect(reopened.status.cleanupPending, isFalse);
        expect(revokes, ['old-share']);
        expect(transport.publishCount, 2);
      },
    );

    test(
      'pending carrier refresh follows elapsed age and calendar context',
      () async {
        final transport = _FakeDiscoveryTransport();
        final kv = <String, String>{key: old};
        var wall = DateTime.utc(2030);
        var age = Duration.zero;
        var fail = true;
        final service = build(
          transport,
          kv,
          now: () => wall,
          elapsed: () => age,
          write: (k, v) async {
            if (fail && (jsonDecode(v) as Map)['publicationPending'] != true) {
              throw StateError('fixture confirmation deferred');
            }
            kv[k] = v;
          },
        );
        expect((await replace(service)).published, isFalse);
        expect(transport.publishCount, 1);
        age += const Duration(minutes: 30);
        wall = wall.add(const Duration(minutes: 30));
        await service.republishNow();
        expect(transport.publishCount, 1);
        // A correction of the signed carrier's calendar calls for a fresh signed
        // publication even though the local retry interval has not elapsed.
        wall = wall.subtract(const Duration(days: 3650));
        await service.republishNow();
        expect(transport.publishCount, 2);
        // A stopped calendar cannot keep the old carrier cached past its
        // actual local lifetime while the durable acknowledgement is pending.
        age += kSpaceDiscoveryCarrierLifetime;
        fail = false;
        await service.republishNow();
        expect(transport.publishCount, 3);
        expect(service.status.publicationPending, isFalse);
        expect(service.status.cleanupPending, isFalse);
      },
    );

    test(
      'refused retirement remains durable and protects previous folder',
      () async {
        final transport = _FakeDiscoveryTransport();
        final kv = <String, String>{key: old};
        final revokes = <String>[];
        var works = false;
        PublicDirectoryService open() => build(
          transport,
          kv,
          revoke: (id) async {
            revokes.add(id);
            return works;
          },
        );
        final service = open();
        final result = await replace(service);
        expect(result.published, isTrue);
        expect(result.cleanupPending, isTrue);
        expect(service.status.referencesFolder('old'), isTrue);
        expect((jsonDecode(kv[key]!) as Map)['retiringShareId'], 'old-share');
        await service.withdrawIfFolder('old');
        expect(service.status.referencesFolder('old'), isTrue);
        expect(service.status.shareId, 'new-share');
        final third = await service.publishWithStatus(
          folderId: 'third',
          shareId: 'third-share',
          link: 'xveil://cloud/v1#third',
          title: 'Third',
        );
        expect(third.accepted, isFalse);
        expect(service.status.shareId, 'new-share');
        await service.close();
        works = true;
        final reopened = open();
        await reopened.start();
        expect(reopened.status.cleanupPending, isFalse);
        expect(reopened.status.referencesFolder('old'), isFalse);
        expect(reopened.status.shareId, 'new-share');
        expect(revokes.every((id) => id == 'old-share'), isTrue);
      },
    );

    test(
      'network refusal retains candidate; withdrawal cancels both managed links',
      () async {
        final transport = _FakeDiscoveryTransport();
        final kv = <String, String>{key: old};
        final revokes = <String>[];
        transport.beforePublish = () async =>
            throw StateError('fixture network refused');
        final service = build(
          transport,
          kv,
          revoke: (id) async {
            revokes.add(id);
            return true;
          },
        );
        final result = await replace(service);
        expect(result.accepted, isTrue);
        expect(result.published, isFalse);
        expect(service.status.publicationPending, isTrue);
        expect(revokes, isEmpty);
        await service.withdraw();
        expect(service.status.isPublished, isFalse);
        expect(revokes, ['new-share', 'old-share']);
        expect(kv[key], '{}');
        final count = transport.publishCount;
        await service.republishNow();
        expect(transport.publishCount, count);
      },
    );
  });

  group('durable directory restore and withdrawal', () {
    const key = 'publicdir.published.v1';
    const saved =
        '{"folderId":"folder","shareId":"share",'
        '"link":"xveil://cloud/v1#saved","title":"Files","ts":1}';

    PublicDirectoryService build({
      required _FakeDiscoveryTransport transport,
      required Future<String?> Function(String) read,
      required Future<void> Function(String, String) write,
      required Future<bool> Function(String) revoke,
    }) {
      final owner = _FakeIdentity(21);
      final service = PublicDirectoryService(
        transport: transport,
        selfId: owner.nodeId,
        selfPublicKey: owner.publicKey,
        sign: owner.sign,
        verify: _fakeVerify,
        putSetting: write,
        getSetting: read,
        resolveNickname: (_) async => null,
        revokeShare: revoke,
        now: () => DateTime.fromMillisecondsSinceEpoch(100000),
        republishEvery: null,
      );
      addTearDown(service.close);
      return service;
    }

    test(
      'failed read is retryable and direct operations cannot overwrite it',
      () async {
        final transport = _FakeDiscoveryTransport();
        final kv = <String, String>{key: saved};
        var readable = false;
        var writes = 0;
        final revokes = <String>[];
        final service = build(
          transport: transport,
          read: (k) async {
            if (!readable) throw StateError('fixture storage unavailable');
            return kv[k];
          },
          write: (k, v) async {
            writes++;
            kv[k] = v;
          },
          revoke: (id) async {
            revokes.add(id);
            return true;
          },
        );
        await expectLater(service.start(), throwsStateError);
        await expectLater(
          service.publish(
            folderId: 'new',
            shareId: 'new',
            link: 'xveil://cloud/v1#new',
            title: 'New',
          ),
          throwsStateError,
        );
        await expectLater(service.withdrawIfFolder('folder'), throwsStateError);
        expect(kv[key], saved);
        expect(writes, 0);
        expect(revokes, isEmpty);
        expect(transport.publishCount, 0);
        readable = true;
        await service.start();
        expect(service.status.shareId, 'share');
        expect(transport.publishCount, 1);
      },
    );

    for (final raw in ['{', '{"folderId":"folder"}', '{"link":42}']) {
      test('malformed state is preserved: ${raw.length}', () async {
        final transport = _FakeDiscoveryTransport();
        final kv = <String, String>{key: raw};
        final service = build(
          transport: transport,
          read: (k) async => kv[k],
          write: (k, v) async => kv[k] = v,
          revoke: (_) async => true,
        );
        await expectLater(service.start(), throwsFormatException);
        await expectLater(
          service.publish(
            folderId: 'new',
            shareId: 'new',
            link: 'xveil://cloud/v1#new',
            title: 'New',
          ),
          throwsFormatException,
        );
        expect(kv[key], raw);
        expect(transport.publishCount, 0);
        kv[key] = '{}';
        await service.start();
        expect(service.status.isPublished, isFalse);
      });
    }

    test('direct withdrawal loads the saved folder before deciding', () async {
      final transport = _FakeDiscoveryTransport();
      final kv = <String, String>{key: saved};
      final revokes = <String>[];
      final service = build(
        transport: transport,
        read: (k) async => kv[k],
        write: (k, v) async => kv[k] = v,
        revoke: (id) async {
          revokes.add(id);
          return true;
        },
      );
      expect((await service.withdrawIfFolder('folder'))?.shareId, 'share');
      expect(revokes, ['share']);
      expect(transport.publishCount, 0);
      expect(service.status.isPublished, isFalse);
      expect(kv[key], '{}');
    });

    test(
      'refused intent does not revoke or republish and can be retried',
      () async {
        final transport = _FakeDiscoveryTransport();
        final kv = <String, String>{key: saved};
        final revokes = <String>[];
        var refuse = false;
        final service = build(
          transport: transport,
          read: (k) async => kv[k],
          write: (k, v) async {
            if (refuse && (jsonDecode(v) as Map)['withdrawalPending'] == true) {
              throw StateError('fixture intent refused');
            }
            kv[k] = v;
          },
          revoke: (id) async {
            revokes.add(id);
            return true;
          },
        );
        await service.start();
        final before = transport.publishCount;
        refuse = true;
        await service.withdraw();
        expect(service.status.withdrawalPending, isTrue);
        expect(revokes, isEmpty);
        await service.republishNow();
        expect(transport.publishCount, before);
        expect(revokes, isEmpty);
        refuse = false;
        await service.withdraw();
        expect(revokes, ['share']);
        expect(service.status.isPublished, isFalse);
        expect(kv[key], '{}');
      },
    );

    test(
      'failed final clear keeps durable withdrawal and restart never republishes',
      () async {
        final transport = _FakeDiscoveryTransport();
        final kv = <String, String>{key: saved};
        final revokes = <String>[];
        var refuseClear = true;
        PublicDirectoryService open() => build(
          transport: transport,
          read: (k) async => kv[k],
          write: (k, v) async {
            if (refuseClear && v == '{}') {
              throw StateError('fixture clear refused');
            }
            kv[k] = v;
          },
          revoke: (id) async {
            revokes.add(id);
            return true;
          },
        );
        final service = open();
        await service.start();
        final before = transport.publishCount;
        await service.withdraw();
        expect(service.status.withdrawalPending, isTrue);
        expect((jsonDecode(kv[key]!) as Map)['withdrawalPending'], isTrue);
        expect(revokes, ['share']);
        await service.close();
        refuseClear = false;
        final reopened = open();
        await reopened.start();
        expect(transport.publishCount, before);
        expect(revokes, ['share', 'share']);
        expect(reopened.status.isPublished, isFalse);
        expect(kv[key], '{}');
      },
    );

    test(
      'lost acknowledgements of intent and clear are confirmed by readback',
      () async {
        final transport = _FakeDiscoveryTransport();
        final kv = <String, String>{key: saved};
        final revokes = <String>[];
        var loseAck = false;
        final service = build(
          transport: transport,
          read: (k) async => kv[k],
          write: (k, v) async {
            kv[k] = v;
            if (loseAck) throw StateError('fixture acknowledgement lost');
          },
          revoke: (id) async {
            expect((jsonDecode(kv[key]!) as Map)['withdrawalPending'], isTrue);
            revokes.add(id);
            return true;
          },
        );
        await service.start();
        loseAck = true;
        await service.withdraw();
        expect(revokes, ['share']);
        expect(service.status.isPublished, isFalse);
        expect(kv[key], '{}');
      },
    );
  });

  test(
    'directory publication deadline releases the serial lane without repeating raw send',
    () async {
      final owner = _FakeIdentity(5);
      final transport = _FakeDiscoveryTransport();
      final kv = <String, String>{};
      final service = PublicDirectoryService(
        transport: transport,
        selfId: owner.nodeId,
        selfPublicKey: owner.publicKey,
        sign: owner.sign,
        verify: _fakeVerify,
        putSetting: (k, v) async {
          kv[k] = v;
        },
        getSetting: (k) async => kv[k],
        resolveNickname: (_) async => null,
        revokeShare: (_) async => true,
        now: () => DateTime.fromMillisecondsSinceEpoch(100000),
        republishEvery: null,
      );
      await service.start();
      expect(
        await service.publish(
          folderId: 'folder',
          shareId: 'share',
          link: 'xveil://cloud/v1#folderlink',
          title: 'files',
        ),
        true,
      );
      final gate = Completer<void>(), entered = Completer<void>();
      transport.beforePublish = () async {
        if (!entered.isCompleted) entered.complete();
        await gate.future;
      };
      try {
        await runZoned(
          () async {
            final refreshing = service.republishNow();
            await entered.future.timeout(const Duration(seconds: 2));
            await service.withdraw().timeout(const Duration(seconds: 1));
            await refreshing;
            expect(service.status.isPublished, false);
            await service.republishNow();
            expect(transport.publishCount, 2);
          },
          zoneSpecification: ZoneSpecification(
            createTimer: (_, p, z, d, c) => p.createTimer(
              z,
              d == PublicDirectoryService.publishTimeout
                  ? const Duration(milliseconds: 50)
                  : d,
              c,
            ),
          ),
        );
      } finally {
        gate.complete();
        await service.close();
      }
    },
  );

  test(
    'directory timer coalesces publication while a send is pending',
    () async {
      final owner = _FakeIdentity(5);
      final transport = _FakeDiscoveryTransport();
      final kv = <String, String>{};
      final service = PublicDirectoryService(
        transport: transport,
        selfId: owner.nodeId,
        selfPublicKey: owner.publicKey,
        sign: owner.sign,
        verify: _fakeVerify,
        putSetting: (k, v) async {
          kv[k] = v;
        },
        getSetting: (k) async => kv[k],
        resolveNickname: (_) async => null,
        revokeShare: (_) async => true,
        now: () => DateTime.fromMillisecondsSinceEpoch(100000),
        republishEvery: const Duration(milliseconds: 20),
      );
      await service.start();
      expect(
        await service.publish(
          folderId: 'folder',
          shareId: 'share',
          link: 'xveil://cloud/v1#folderlink',
          title: 'files',
        ),
        true,
      );
      final entered = Completer<void>(), gate = Completer<void>();
      transport.beforePublish = () async {
        if (!entered.isCompleted) entered.complete();
        await gate.future;
      };
      await entered.future.timeout(const Duration(seconds: 2));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final withdrawing = service.withdraw();
      try {
        await expectLater(
          withdrawing.timeout(const Duration(milliseconds: 80)),
          throwsA(isA<TimeoutException>()),
        );
      } finally {
        transport.beforePublish = null;
        gate.complete();
        await withdrawing;
        await service.close();
      }
      expect(transport.publishCount, 2);
    },
  );

  test('pointer round-trips and verifies under the owner route', () {
    final owner = _FakeIdentity(7);
    final record = signPublicDirectoryRecord(
      owner: owner.nodeId,
      ownerPublicKey: owner.publicKey,
      title: 'My photos',
      link: 'xveil://cloud/v1#abc',
      issuedAtUnixMs: 1000,
      expiresAtUnixMs: 1000 + kSpaceDiscoveryCarrierLifetime.inMilliseconds,
      sign: owner.sign,
    );
    final pointer = parsePublicDirectoryRecord(
      bytes: record,
      expectedOwner: owner.nodeId,
      nowMs: 2000,
      verify: _fakeVerify,
    );
    expect(pointer, isNotNull);
    expect(pointer!.title, 'My photos');
    expect(pointer.link, 'xveil://cloud/v1#abc');
    expect(pointer.owner, owner.nodeId);
  });

  test('rejects a record whose holder is not the expected owner', () {
    final owner = _FakeIdentity(7);
    final other = _FakeIdentity(9);
    final record = signPublicDirectoryRecord(
      owner: owner.nodeId,
      ownerPublicKey: owner.publicKey,
      title: 't',
      link: 'xveil://cloud/v1#abc',
      issuedAtUnixMs: 1000,
      expiresAtUnixMs: 1000 + kSpaceDiscoveryCarrierLifetime.inMilliseconds,
      sign: owner.sign,
    );
    // A resolver asking for `other` must not accept `owner`'s record even
    // though the signature itself is valid — the route/holder must match.
    expect(
      parsePublicDirectoryRecord(
        bytes: record,
        expectedOwner: other.nodeId,
        nowMs: 2000,
        verify: _fakeVerify,
      ),
      isNull,
    );
  });

  test('rejects an expired record and a tampered payload', () {
    final owner = _FakeIdentity(3);
    final record = signPublicDirectoryRecord(
      owner: owner.nodeId,
      ownerPublicKey: owner.publicKey,
      title: 't',
      link: 'xveil://cloud/v1#abc',
      issuedAtUnixMs: 1000,
      expiresAtUnixMs: 1000 + kSpaceDiscoveryCarrierLifetime.inMilliseconds,
      sign: owner.sign,
    );
    // Past expiry.
    expect(
      parsePublicDirectoryRecord(
        bytes: record,
        expectedOwner: owner.nodeId,
        nowMs: 1000 + kSpaceDiscoveryCarrierLifetime.inMilliseconds + 1,
        verify: _fakeVerify,
      ),
      isNull,
    );
    // Flip a payload byte (near the end, inside the link) → signature breaks.
    final tampered = Uint8List.fromList(record);
    tampered[tampered.length - 70] ^= 0xff;
    expect(
      parsePublicDirectoryRecord(
        bytes: tampered,
        expectedOwner: owner.nodeId,
        nowMs: 2000,
        verify: _fakeVerify,
      ),
      isNull,
    );
  });

  /// THE RESTORE WINDOW, which the sequential tests above never open.
  ///
  /// This screen lists folders as soon as the listing arrives, which can be
  /// well before the saved pointer has been read back. Deleting the published
  /// folder in that window used to read an empty `status`, conclude nothing
  /// was published, skip the withdraw and drop the folder — and then the late
  /// restore republished the pointer to a folder that no longer existed. The
  /// bearer share serves for seven days by default, so the link kept working.
  test('a delete inside the restore window still revokes the share', () async {
    final owner = _FakeIdentity(11);
    final transport = _FakeDiscoveryTransport();
    final revoked = <String>[];

    // The saved state a restore would find.
    final kv = <String, String>{
      'publicdir.published.v1':
          '{"folderId":"folder-1","shareId":"share-1",'
          '"link":"xveil://cloud/v1#saved","title":"Alice files","ts":1}',
    };

    // Hold the settings read open so the delete lands mid-restore.
    final gate = Completer<void>();
    final service = PublicDirectoryService(
      transport: transport,
      selfId: owner.nodeId,
      selfPublicKey: owner.publicKey,
      sign: owner.sign,
      verify: _fakeVerify,
      putSetting: (k, v) async => kv[k] = v,
      getSetting: (k) async {
        await gate.future;
        return kv[k];
      },
      resolveNickname: (_) async => null,
      revokeShare: (shareId) async {
        revoked.add(shareId);
        return true;
      },
      now: () => DateTime.fromMillisecondsSinceEpoch(100000),
      republishEvery: null,
    );

    final starting = service.start();
    // What the screen does on a delete, while the restore is still blocked.
    final deleting = service.withdrawIfFolder('folder-1');
    await pumpEventQueue();
    expect(
      revoked,
      isEmpty,
      reason: 'the withdrawal must wait for the restore, not race it',
    );

    gate.complete();
    await starting;
    final withdrawn = await deleting;

    expect(
      withdrawn?.shareId,
      'share-1',
      reason:
          'the delete saw no published folder and let the share keep serving',
    );
    expect(revoked, ['share-1']);
    expect(service.status.isPublished, isFalse);

    // And nothing republishes it afterwards. The record already on the DHT is
    // not deleted by design — there is no delete, it expires inside 2h — so
    // the property that matters is that no FRESH one is signed.
    final before = transport.publishCount;
    await service.republishNow();
    expect(
      transport.publishCount,
      before,
      reason: 'a late republish put the deleted folder back on the wire',
    );
  });

  /// A folder that is NOT the published one must not take the pointer down.
  test('withdrawing a different folder leaves the directory alone', () async {
    final owner = _FakeIdentity(12);
    final transport = _FakeDiscoveryTransport();
    final revoked = <String>[];
    final kv = <String, String>{};
    final service = PublicDirectoryService(
      transport: transport,
      selfId: owner.nodeId,
      selfPublicKey: owner.publicKey,
      sign: owner.sign,
      verify: _fakeVerify,
      putSetting: (k, v) async => kv[k] = v,
      getSetting: (k) async => kv[k],
      resolveNickname: (_) async => null,
      revokeShare: (shareId) async {
        revoked.add(shareId);
        return true;
      },
      now: () => DateTime.fromMillisecondsSinceEpoch(100000),
      republishEvery: null,
    );
    await service.start();
    await service.publish(
      folderId: 'folder-1',
      shareId: 'share-1',
      link: 'xveil://cloud/v1#one',
      title: 'One',
    );
    expect(await service.withdrawIfFolder('folder-2'), isNull);
    expect(revoked, isEmpty);
    expect(service.status.folderId, 'folder-1');
  });

  /// Two starts are one restore, and the second waits for it.
  test('a second start joins the first instead of racing past it', () async {
    final owner = _FakeIdentity(13);
    final gate = Completer<void>();
    var reads = 0;
    final service = PublicDirectoryService(
      transport: _FakeDiscoveryTransport(),
      selfId: owner.nodeId,
      selfPublicKey: owner.publicKey,
      sign: owner.sign,
      verify: _fakeVerify,
      putSetting: (_, _) async {},
      getSetting: (_) async {
        reads++;
        await gate.future;
        return '{"folderId":"f","shareId":"s","link":"l","title":"t","ts":1}';
      },
      resolveNickname: (_) async => null,
      now: () => DateTime.fromMillisecondsSinceEpoch(100000),
      republishEvery: null,
    );
    // COMPLETION ORDER is the discriminator. Asserting on `status` after
    // awaiting the second start does not discriminate: completing the gate
    // resolves the read in the same microtask drain, so the state looks
    // loaded either way. A second start that finished BEFORE the restore did
    // is the actual defect.
    final order = <String>[];
    final first = service.start().then((_) => order.add('first'));
    final second = service.start().then((_) => order.add('second'));
    await pumpEventQueue();
    expect(
      service.status.isPublished,
      isFalse,
      reason: 'the restore has not read anything yet',
    );
    gate.complete();
    await Future.wait([first, second]);
    expect(order, [
      'first',
      'second',
    ], reason: 'the second start finished before the restore it should join');
    expect(reads, 1, reason: 'the second start ran its own restore');
    expect(service.status.isPublished, isTrue);
  });

  test('a revoke that failed keeps the share, so it can be revoked again '
      '(report24 G3-3)', () async {
    // The old order cleared the published state and then asked for the
    // revocation. When that failed, the directory had already forgotten the
    // share: `withdrawIfFolder` no longer matched the folder and the ordinary
    // withdraw no longer knew the id, so the capability stayed live with
    // nothing left to revoke it by — while every screen said it was withdrawn.
    final owner = _FakeIdentity(7);
    final transport = _FakeDiscoveryTransport();
    final kv = <String, String>{};
    final attempts = <String>[];
    var revokeWorks = false;

    final service = PublicDirectoryService(
      transport: transport,
      selfId: owner.nodeId,
      selfPublicKey: owner.publicKey,
      sign: owner.sign,
      verify: _fakeVerify,
      putSetting: (k, v) async => kv[k] = v,
      getSetting: (k) async => kv[k],
      resolveNickname: (_) async => null,
      revokeShare: (shareId) async {
        attempts.add(shareId);
        return revokeWorks;
      },
      now: () => DateTime.fromMillisecondsSinceEpoch(100000),
      republishEvery: null,
    );

    await service.start();
    expect(
      await service.publish(
        folderId: 'folder-1',
        shareId: 'share-1',
        link: 'xveil://cloud/v1#folderlink',
        title: 'Alice files',
      ),
      isTrue,
    );

    // The revocation fails.
    await service.withdrawIfFolder('folder-1');
    expect(attempts, ['share-1']);
    expect(
      service.status.isPublished,
      isTrue,
      reason: 'a share that is still live must still be known',
    );
    expect(service.status.shareId, 'share-1');

    // And the retry reaches the same share.
    revokeWorks = true;
    await service.withdrawIfFolder('folder-1');
    expect(attempts, ['share-1', 'share-1']);
    expect(service.status.isPublished, isFalse);
  });

  test('service publish → persist → restart republish → resolve', () async {
    final owner = _FakeIdentity(5);
    final transport = _FakeDiscoveryTransport();
    final kv = <String, String>{};
    final revoked = <String>[];
    var clock = 100000;
    PublicDirectoryService build() => PublicDirectoryService(
      transport: transport,
      selfId: owner.nodeId,
      selfPublicKey: owner.publicKey,
      sign: owner.sign,
      verify: _fakeVerify,
      putSetting: (k, v) async => kv[k] = v,
      getSetting: (k) async => kv[k],
      resolveNickname: (name) async => name == 'alice' ? owner.nodeId : null,
      revokeShare: (shareId) async {
        revoked.add(shareId);
        return true;
      },
      now: () => DateTime.fromMillisecondsSinceEpoch(clock),
      republishEvery: null, // deterministic: drive republish manually
    );

    final service = build();
    await service.start();
    expect(service.status.isPublished, isFalse);

    expect(
      await service.publish(
        folderId: 'folder-1',
        shareId: 'share-1',
        link: 'xveil://cloud/v1#folderlink',
        title: 'Alice files',
      ),
      isTrue,
    );
    expect(service.status.isPublished, isTrue);
    expect(service.status.folderId, 'folder-1');
    expect(transport.publishCount, 1);
    expect(revoked, isEmpty); // nothing prior to revoke

    // Publishing a DIFFERENT folder revokes the previous folder's share.
    expect(
      await service.publish(
        folderId: 'folder-2',
        shareId: 'share-2',
        link: 'xveil://cloud/v1#folderlink2',
        title: 'Alice more',
      ),
      isTrue,
    );
    expect(revoked, ['share-1']);
    expect(service.status.shareId, 'share-2');

    // Anyone resolves alice → the current live directory.
    final resolved = await service.resolveByNickname('alice');
    expect(resolved, isNotNull);
    expect(resolved!.link, 'xveil://cloud/v1#folderlink2');
    expect(resolved.title, 'Alice more');

    // Unknown nickname resolves to nothing.
    expect(await service.resolveByNickname('bob'), isNull);

    // Restart: a fresh service over the same KV restores + republishes.
    clock += 60 * 60 * 1000; // 1h later (the record would still be live)
    final republishesBefore = transport.publishCount;
    final restarted = build();
    await restarted.start();
    expect(restarted.status.isPublished, isTrue);
    expect(restarted.status.folderId, 'folder-2');
    expect(transport.publishCount, republishesBefore + 1); // republished
    expect(
      (await restarted.resolveByNodeId(owner.nodeId))!.title,
      'Alice more',
    );

    // Withdraw stops publishing AND revokes the current folder share.
    final prior = await restarted.withdraw();
    expect(prior.shareId, 'share-2');
    expect(revoked, ['share-1', 'share-2']);
    expect(restarted.status.isPublished, isFalse);

    // After withdraw the record still lingers in the DHT until it expires,
    // but a fresh resolve past its expiry returns nothing.
    clock += kSpaceDiscoveryCarrierLifetime.inMilliseconds;
    expect(await restarted.resolveByNodeId(owner.nodeId), isNull);
  });
}

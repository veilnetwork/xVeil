import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/core/log.dart';
import 'package:xveil/data/node/bundled_seeds.dart';
import 'package:xveil/data/node/space_discovery_transport.dart';
import 'package:xveil/data/storage/async_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/transport/veil_flutter_transport.dart';
import 'package:xveil/data/veil_stack.dart'
    show kXVeilDebugMetricsDefine, kXVeilDebugHookDefine;
import 'package:xveil/domain/chat.dart';
import 'package:xveil/domain/group.dart';
import 'package:xveil/domain/space_channel.dart';
import 'package:xveil/domain/message_mention.dart';
import 'package:xveil/domain/space_invite.dart';
import 'package:xveil/domain/space_discovery.dart';
import 'package:xveil/domain/space_discovery_carrier.dart';
import 'package:xveil/domain/space_discovery_search.dart';
import 'package:xveil/features/chat/mentions_screen.dart';
import 'package:xveil/headless/headless_config.dart';
import 'package:xveil/headless/headless_runtime.dart';
import 'package:xveil/state/group_crypto.dart';
import 'package:xveil/state/group_service.dart';

Future<int> _freePort() async {
  final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = socket.port;
  await socket.close();
  return port;
}

Future<void> _waitUntil(
  Future<bool> Function() predicate, {
  String reason = 'live public discovery did not converge',
  Duration timeout = const Duration(seconds: 90),
  Duration interval = const Duration(milliseconds: 300),
}) async {
  final until = DateTime.now().add(timeout);
  Object? lastError;
  while (DateTime.now().isBefore(until)) {
    try {
      if (await predicate()) return;
    } catch (error) {
      lastError = error;
    }
    await Future<void>.delayed(interval);
  }
  throw TimeoutException(
    lastError == null ? reason : '$reason (last error: $lastError)',
  );
}

Future<String> _metrics(int port) async {
  String? lastError;
  for (var attempt = 0; attempt < 30; attempt++) {
    final client = HttpClient();
    try {
      final request = await client.getUrl(
        Uri.parse('http://127.0.0.1:$port/metrics'),
      );
      final response = await request.close();
      final body = await response.transform(const Utf8Decoder()).join();
      if (response.statusCode == HttpStatus.ok) return body;
      lastError = 'HTTP ${response.statusCode}';
    } catch (error) {
      lastError = '$error';
    } finally {
      client.close(force: true);
    }
    await Future<void>.delayed(const Duration(milliseconds: 200));
  }
  throw StateError('metrics endpoint $port unavailable: $lastError');
}

HeadlessConfig _config(String root, String label, int listenPort) =>
    HeadlessConfig(
      storePath: '$root/$label/store.hv',
      runtimeDir: '$root/$label/runtime',
      blobDir: '$root/$label/blobs',
      listenPort: listenPort,
      apiPort: 0,
      anonymous: false,
      bootstrapPeers: const [],
      useBundledSeeds: false,
    );

Future<void> _preprovisionFastIdentity(
  HeadlessConfig config,
  String password,
  int fixtureIndex,
) async {
  await Directory(config.storePath).parent.create(recursive: true);
  final storage = HiddenVolumeStorage.async(
    workerSpaceOpener(config.storePath),
  );
  try {
    expect(
      await storage.open(password: password, createIfMissing: true),
      isTrue,
    );
    expect(await setMeetingPointsInSpace(storage, const []), isTrue);
    await storage.saveNodeConfig(
      await File(
        'test/native/fixtures/public_discovery_identity_$fixtureIndex.toml',
      ).readAsString(),
    );
  } finally {
    await storage.close();
  }
}

Future<void> _join(HeadlessRuntime joining, HeadlessRuntime target) async {
  final joiningTransport = joining.stack.transport as VeilFlutterTransport;
  final targetTransport = target.stack.transport as VeilFlutterTransport;
  await joiningTransport.joinInvite(await targetTransport.createInvite());
}

Future<bool> _hasExpectedPeers(
  VeilFlutterTransport transport,
  Set<NodeId> expected,
) async {
  final active = (await transport.peers())
      .where((peer) => peer.isActive)
      .toList(growable: false);
  return active.length == expected.length &&
      active.every((peer) => expected.contains(peer.nodeId));
}

Future<Map<String, Object?>> _discoverySnapshot(
  HeadlessRuntime runtime,
  String query,
  Map<NodeId, String> roles,
) async {
  final node = await (runtime.stack.transport as VeilFlutterTransport).nodeId();
  final records = await NativeSpaceDiscoveryTransport(node).resolve(
    SpaceDiscoveryCarrierRoute.search(
      spaceDiscoverySearchTokenHash(spaceDiscoveryQueryTerms(query).single),
    ),
    timeout: const Duration(seconds: 1),
  );
  return {
    'recordCount': records.length,
    'records': [
      for (final bytes in records)
        if (SpaceDiscoveryCarrier.fromBytes(bytes) case final carrier?)
          if (SpacePublicDiscoveryPayload.fromBytes(carrier.payload)
              case final payload?)
            {
              'bytes': bytes.length,
              'generation': payload.descriptor.authorityGeneration,
              'holder': roles[payload.holder.holder] ?? 'other',
              'signaturesValid': carrier.verifyAt(
                DateTime.now().millisecondsSinceEpoch,
                verifyDetachedIdentity,
              ),
            },
    ],
  };
}

Future<bool> _containsBytes(Directory root, List<int> needle) async {
  if (needle.isEmpty || !await root.exists()) return false;
  await for (final entity in root.list(recursive: true, followLinks: false)) {
    if (entity is! File) continue;
    final bytes = await entity.readAsBytes();
    if (_indexOf(bytes, needle) >= 0) return true;
  }
  return false;
}

int _indexOf(Uint8List haystack, List<int> needle) {
  if (needle.length > haystack.length) return -1;
  for (var start = 0; start <= haystack.length - needle.length; start++) {
    var matches = true;
    for (var offset = 0; offset < needle.length; offset++) {
      if (haystack[start + offset] != needle[offset]) {
        matches = false;
        break;
      }
    }
    if (matches) return start;
  }
  return -1;
}

void main() {
  final enabled = Platform.environment['PUBLIC_SPACE_DISCOVERY_LIVE'] == '1';

  test(
    'three real nodes discover a public Space and join it without manual approval or plaintext telemetry',
    () async {
      expect(
        kXVeilDebugMetricsDefine || kXVeilDebugHookDefine,
        isTrue,
        reason:
            'the telemetry privacy gate requires '
            '--dart-define=XVEIL_DEBUG_METRICS=true',
      );
      // Native IPC uses Unix-domain sockets with a short platform path cap.
      final temp = await Directory(
        '/tmp',
      ).createTemp('xveil-public-discovery-live-');
      addTearDown(() async {
        if (await temp.exists()) await temp.delete(recursive: true);
      });
      // Every directory here inherits the umask, and a distro that ships 002
      // (Ubuntu does) leaves them group-writable. The node then refuses to
      // bind its admin socket — a group-writable parent lets someone else
      // pre-create the socket path — and the test fails as "did not
      // converge", which is the one thing it does not mean. Pre-create the
      // runtime dirs at 700 rather than depend on whose machine this runs on.
      Future<void> tighten(String path) async {
        await Directory(path).create(recursive: true);
        if (!Platform.isWindows) await Process.run('chmod', ['700', path]);
      }

      await tighten(temp.path);
      for (final label in const ['genesis', 'publisher', 'reader']) {
        await tighten('${temp.path}/$label');
        await tighten('${temp.path}/$label/runtime');
      }
      HeadlessRuntime? genesis;
      HeadlessRuntime? publisher;
      HeadlessRuntime? reader;
      String? plaintextCanary;
      final metricsPorts = <int>[];
      try {
        const password = 'public-discovery-live-password';
        const apiToken =
            'public-discovery-live-token-0123456789abcdef0123456789';
        for (var index = 0; index < 3; index++) {
          metricsPorts.add(await _freePort());
        }
        final genesisConfig = _config(temp.path, 'genesis', await _freePort());
        final publisherConfig = _config(
          temp.path,
          'publisher',
          await _freePort(),
        );
        final readerConfig = _config(temp.path, 'reader', await _freePort());
        await _preprovisionFastIdentity(genesisConfig, password, 0);
        await _preprovisionFastIdentity(publisherConfig, password, 1);
        await _preprovisionFastIdentity(readerConfig, password, 2);
        genesis = await HeadlessRuntime.start(
          config: genesisConfig,
          password: password,
          apiToken: apiToken,
          debugMetricsPort: metricsPorts[0],
        );
        publisher = await HeadlessRuntime.start(
          config: publisherConfig,
          password: password,
          apiToken: apiToken,
          debugMetricsPort: metricsPorts[1],
        );
        reader = await HeadlessRuntime.start(
          config: readerConfig,
          password: password,
          apiToken: apiToken,
          debugMetricsPort: metricsPorts[2],
        );
        final owner = genesis;
        final nextOwner = publisher;
        final subscriber = reader;
        final ownerTransport = owner.stack.transport as VeilFlutterTransport;
        final publisherTransport =
            nextOwner.stack.transport as VeilFlutterTransport;
        final readerTransport =
            subscriber.stack.transport as VeilFlutterTransport;
        final ownerId = await ownerTransport.nodeId();
        final publisherId = await publisherTransport.nodeId();
        final readerId = await readerTransport.nodeId();

        await _join(nextOwner, owner);
        await _join(subscriber, owner);
        await _join(subscriber, nextOwner);
        await _waitUntil(
          () async =>
              await _hasExpectedPeers(ownerTransport, {
                publisherId,
                readerId,
              }) &&
              await _hasExpectedPeers(publisherTransport, {
                ownerId,
                readerId,
              }) &&
              await _hasExpectedPeers(readerTransport, {ownerId, publisherId}),
          reason: 'the three-node transport mesh did not become active',
        );
        await owner.messaging.sendRequest(
          publisherId,
          'public-discovery-live-membership',
        );
        await _waitUntil(
          () async =>
              (await nextOwner.storage.getContact(ownerId))?.status ==
              ContactStatus.pendingIncoming,
          reason: 'the future publisher did not receive the contact request',
        );
        await nextOwner.messaging.acceptContact(ownerId);
        await _waitUntil(
          () async =>
              (await owner.storage.getContact(publisherId))?.status ==
                  ContactStatus.accepted &&
              (await nextOwner.storage.getContact(ownerId))?.status ==
                  ContactStatus.accepted,
          reason: 'the publisher contact relationship did not converge',
        );

        final canary =
            'QzPrivacyCanary${DateTime.now().microsecondsSinceEpoch}';
        plaintextCanary = canary;
        final query = canary.toLowerCase();
        final spaceId = await owner.groups.createSpace(
          canary,
          description: 'Public discovery live boundary',
          visibility: SpaceVisibility.public,
          discoverable: true,
        );
        await _waitUntil(() async {
          final sweep = await owner.groups.publishPublicSpaceDiscovery();
          if (!sweep.complete) return false;
          final results = await subscriber.groups.searchPublicSpaceDiscovery(
            query,
            timeout: const Duration(seconds: 3),
          );
          if (results.isEmpty) return false;
          expect(results.single.descriptor.spaceId, spaceId);
          expect(results.single.holders.single.holder, ownerId);
          return true;
        }, reason: 'a new public listing needs no second holder or first post');
        final channelId = await owner.groups.createChannel(
          spaceId,
          name: 'Evening bulletin',
          kind: SpaceChannelKind.text,
        );
        final channel = (await owner.groups.channelsOf(
          spaceId,
        )).singleWhere((c) => c.channelId == channelId);
        expect(
          await owner.groups.setChannelSearchListing(channel, true),
          isTrue,
        );
        await _waitUntil(() async {
          final sweep = await owner.groups.publishPublicSpaceDiscovery();
          if (!sweep.complete) return false;
          final hits = await subscriber.groups.searchPublicSpaceDiscovery(
            'bulletin',
            timeout: const Duration(seconds: 3),
          );
          if (hits.isEmpty) return false;
          expect(hits.single.descriptor.spaceId, spaceId);
          expect(hits.single.matchedChannels, [channel.name]);
          expect(await subscriber.groups.load(spaceId), isNull);
          return true;
        }, reason: 'single-owner channel name did not reach the public index');
        expect(await owner.groups.inviteToSpace(spaceId, publisherId), isTrue);
        PendingSpaceInvite? incomingInvite;
        await _waitUntil(() async {
          final pending = await nextOwner.groups.pendingSpaceInvites();
          for (final entry in pending) {
            if (entry.invite.spaceId == spaceId) incomingInvite = entry;
          }
          return incomingInvite != null;
        }, reason: 'the future publisher did not receive the Space proposal');
        await _waitUntil(
          () async {
            await nextOwner.groups.decideSpaceInvite(
              incomingInvite!.invite.inviteId,
              accept: true,
            );
            return await nextOwner.groups.load(spaceId) != null;
          },
          reason: 'the future publisher did not receive its member snapshot',
          timeout: const Duration(seconds: 45),
          interval: const Duration(seconds: 3),
        );

        final authored = await owner.groups.publishSpacePost(
          spaceId,
          title: 'Exact mention',
          body: 'Hello ${encodeMessageMention(readerId)}',
        );
        expect(authored, isNotNull);
        await _waitUntil(
          () async =>
              (await nextOwner.groups.load(
                spaceId,
              ))?.posts.any((post) => post.postId == authored!.postId) ==
              true,
          reason: 'the future publisher did not receive the public post',
        );

        expect(
          await owner.groups.transferSpaceOwnership(spaceId, publisherId),
          isTrue,
        );
        SpacePublicDiscoveryPublication? transferred;
        await _waitUntil(() async {
          transferred = await nextOwner.groups
              .buildSpacePublicDiscoveryPublication(spaceId);
          return transferred != null;
        }, reason: 'the transferred owner did not accept its authority chain');
        final publication = transferred!;
        expect(publication.discovery.descriptor.publisher, publisherId);
        expect(publication.discovery.descriptor.authorityGeneration, 1);
        expect(
          publication.discovery.descriptor.authorityChain.single.seen,
          isNotNull,
        );
        final roundTrip = SpacePublicDiscoveryPayload.fromBytes(
          publication.discovery.toBytes(),
        );
        expect(roundTrip, isNotNull);
        expect(
          roundTrip!.verifyAt(
            DateTime.now().millisecondsSinceEpoch,
            verifyDetachedIdentity,
          ),
          isTrue,
          reason: 'native transfer signatures must survive the discovery codec',
        );
        expect(
          await owner.groups.buildSpacePublicDiscoveryPublication(spaceId),
          isNull,
          reason: 'the genesis publisher must be revoked immediately',
        );

        expect(
          await nextOwner.groups.setChannelSearchListing(channel, true),
          isTrue,
        );
        await _waitUntil(() async {
          final sweep = await nextOwner.groups.publishPublicSpaceDiscovery();
          return sweep.spacesPublished >= 1 && sweep.failures == 0;
        }, reason: 'the transferred publisher did not reach the native DHT');
        SpacePublicDiscoveryPublication? formerOwnerHolder;
        await _waitUntil(() async {
          formerOwnerHolder = await owner.groups
              .replicateVerifiedPublicSpaceDiscovery(
                publication.discovery.descriptor,
                [publication.discovery.holder],
              );
          return formerOwnerHolder?.discovery.holder.holder == ownerId;
        }, reason: 'the former owner did not verify and reseed the new feed');
        await _waitUntil(() async {
          final sweep = await owner.groups.publishPublicSpaceDiscovery();
          return sweep.spacesPublished >= 1 && sweep.failures == 0;
        }, reason: 'the former owner did not become an independent holder');

        SpacePublicDiscoverySearchOutcome? outcome;
        try {
          await _waitUntil(() async {
            outcome = await subscriber.groups.searchPublicSpaceDiscoveryOutcome(
              query,
              timeout: const Duration(seconds: 3),
            );
            return outcome!.status ==
                    SpacePublicDiscoverySearchStatus.available &&
                outcome!.results.length == 1 &&
                outcome!.results.single.descriptor.authorityGeneration == 1 &&
                outcome!.results.single.holders.length >= 2;
          }, reason: 'global search did not reach a two-holder quorum');
        } on TimeoutException catch (error) {
          final provisional = await subscriber.groups
              .searchPublicSpaceDiscoveryOutcome(
                query,
                timeout: const Duration(seconds: 3),
                minimumIndependentHolders: 1,
              );
          final roles = <NodeId, String>{
            ownerId: 'formerOwner',
            publisherId: 'publisher',
            readerId: 'reader',
          };
          final snapshots = await Future.wait([
            _discoverySnapshot(owner, query, roles),
            _discoverySnapshot(nextOwner, query, roles),
            _discoverySnapshot(subscriber, query, roles),
          ]);
          final diagnostic = jsonEncode({
            'status': outcome?.status.name,
            'provisionalStatus': provisional.status.name,
            'replicas': snapshots,
            'candidates': [
              for (final result in provisional.results)
                {
                  'generation': result.descriptor.authorityGeneration,
                  'holders': result.holders.length,
                },
            ],
          });
          throw TimeoutException('${error.message}; $diagnostic');
        }
        final result = outcome!.results.single;
        expect(
          result.descriptor.authorityGeneration,
          1,
          reason: jsonEncode({
            'publishedGeneration':
                publication.discovery.descriptor.authorityGeneration,
            'currentPublisherGeneration':
                (await nextOwner.groups.buildSpacePublicDiscoveryPublication(
                  spaceId,
                ))?.discovery.descriptor.authorityGeneration,
            'formerPublisherGeneration':
                (await owner.groups.buildSpacePublicDiscoveryPublication(
                  spaceId,
                ))?.discovery.descriptor.authorityGeneration,
            'holders': result.holders.length,
          }),
        );
        expect({
          for (final holder in result.holders) holder.holder,
        }, containsAll(<Object>[ownerId, publisherId]));

        final subscription = await subscriber.groups
            .subscribeToPublicSpaceDiscovery(result);
        expect(subscription, isNotNull);
        expect(
          await subscriber.groups.load(spaceId),
          isNull,
          reason: 'public-only reading must not mint fake membership',
        );
        await _waitUntil(
          () async {
            await subscriber.groups.publishPublicSpaceDiscovery();
            final hits = await nextOwner.groups.searchPublicSpaceDiscovery(
              'bulletin',
              timeout: const Duration(seconds: 3),
            );
            return hits.any(
              (hit) =>
                  hit.descriptor.publisher == publisherId &&
                  hit.matchedChannels.contains(channel.name) &&
                  hit.holders.any((h) => h.holder == readerId),
            );
          },
          reason: 'public subscriber did not relay the signed channel listing',
        );
        final mentioned = subscription!.feed.posts.singleWhere(
          (post) => post.postId == authored!.postId,
        );
        final inbox = publicSpacePostMentionInboxEntry(
          self: readerId,
          spaceId: spaceId,
          spaceName: subscription.descriptor.name,
          post: mentioned,
        );
        expect(inbox, isNotNull);
        expect(
          inbox!.route,
          '/space/${spaceId.hex}/public-posts?post='
          '${Uri.encodeQueryComponent(authored!.postId)}',
        );

        final renamed = '$canary renamed';
        expect(await nextOwner.groups.renameGroup(spaceId, renamed), isTrue);
        final refreshed = await nextOwner.groups
            .buildSpacePublicDiscoveryPublication(spaceId);
        expect(refreshed?.discovery.descriptor.name, renamed);
        expect(
          refreshed?.discovery.descriptor.joinCode,
          result.descriptor.joinCode,
          reason: 'the link from the original DHT result remains usable',
        );

        var receivedJoins = 0;
        var admittedJoins = 0;
        var receivedSnapshots = 0;
        var admittedSnapshots = 0;
        final joinHandler = nextOwner.messaging.onSpaceJoinRequest!;
        nextOwner.messaging.onSpaceJoinRequest = (peer, body) async {
          receivedJoins++;
          final accepted = await joinHandler(peer, body);
          if (accepted) admittedJoins++;
          return accepted;
        };
        final snapshotHandler = subscriber.messaging.onGroupEntryFromStranger!;
        subscriber.messaging.onGroupEntryFromStranger = (peer, body) async {
          receivedSnapshots++;
          final accepted = await snapshotHandler(peer, body);
          if (accepted) admittedSnapshots++;
          return accepted;
        };
        expect(
          await subscriber.groups.requestToJoinSpace(
            result.descriptor.joinCode,
          ),
          isTrue,
        );
        try {
          await _waitUntil(
            () async =>
                (await subscriber.groups.stateOf(
                      spaceId,
                    ))?.isMember(readerId) ==
                    true &&
                (await nextOwner.groups.stateOf(spaceId))?.isMember(readerId) ==
                    true,
            reason:
                'public join did not deliver its signed membership snapshot',
          );
        } on TimeoutException {
          throw StateError(
            jsonEncode({
              'receivedJoins': receivedJoins,
              'admittedJoins': admittedJoins,
              'receivedSnapshots': receivedSnapshots,
              'admittedSnapshots': admittedSnapshots,
              'publisherHasMember': (await nextOwner.groups.stateOf(
                spaceId,
              ))?.isMember(readerId),
              'readerHasMember': (await subscriber.groups.stateOf(
                spaceId,
              ))?.isMember(readerId),
              'pendingIncoming':
                  (await nextOwner.groups.pendingSpaceJoinRequests(
                    spaceId,
                  )).length,
              'pendingOutgoing':
                  (await subscriber.groups.outgoingSpaceJoinRequests()).length,
              'requestFrames': (await subscriber.storage.pendingOutboxFrames())
                  .where((f) => f.frameId.startsWith('space-join-request:'))
                  .length,
              'decisionFrames': (await nextOwner.storage.pendingOutboxFrames())
                  .where((f) => f.frameId.startsWith('space-join-decision:'))
                  .length,
            }),
          );
        }
        expect(
          await nextOwner.groups.pendingSpaceJoinRequests(spaceId),
          isEmpty,
        );
        expect(await subscriber.groups.outgoingSpaceJoinRequests(), isEmpty);
        expect((await subscriber.groups.stateOf(spaceId))?.name, renamed);

        final readerBody = '$canary from the joined member';
        final publisherBody = '$canary from the publisher';
        expect(
          await subscriber.groups.postMessage(spaceId, readerBody),
          isTrue,
        );
        expect(
          await nextOwner.groups.postMessage(spaceId, publisherBody),
          isTrue,
        );
        await _waitUntil(() async {
          final receivedByOwner = await nextOwner.groups.messagesOf(spaceId);
          final receivedByMember = await subscriber.groups.messagesOf(spaceId);
          return receivedByOwner.any(
                (row) => row.author == readerId && row.body == readerBody,
              ) &&
              receivedByMember.any(
                (row) => row.author == publisherId && row.body == publisherBody,
              );
        }, reason: 'the new member did not exchange decrypted messages');
        final received = (await nextOwner.groups.load(
          spaceId,
        ))!.messages.singleWhere((row) => row.author == readerId);
        expect(received.encryptedPayload, isNotNull);
        expect(received.body, isEmpty);

        final telemetry = StringBuffer();
        for (final port in metricsPorts) {
          telemetry.writeln(await _metrics(port));
        }
        telemetry.writeln(devLogSnapshot(limit: 4000).lines.join('\n'));
        final telemetryLower = telemetry.toString().toLowerCase();
        expect(telemetryLower, isNot(contains(query)));
        expect(telemetryLower, isNot(contains(canary.toLowerCase())));
        expect(telemetryLower, isNot(contains(channel.name.toLowerCase())));
        await reader.close();

        // No local search cache can answer this query. The reader was down
        // for the entire publication, and the sole signer goes away before
        // it boots. Only a separate, non-member DHT replica stays online.
        final unattended = await owner.groups.createSpace(
          'Offline publisher',
          visibility: SpaceVisibility.public,
          discoverable: true,
        );
        final secondChannelId = await owner.groups.createChannel(
          unattended,
          name: 'Evening lighthouse',
          kind: SpaceChannelKind.text,
        );
        final secondChannel = (await owner.groups.channelsOf(
          unattended,
        )).singleWhere((c) => c.channelId == secondChannelId);
        expect(
          await owner.groups.setChannelSearchListing(secondChannel, true),
          isTrue,
        );
        await _waitUntil(() async {
          final rows = await nextOwner.groups.searchPublicSpaceDiscovery(
            'lighthouse',
            timeout: const Duration(seconds: 3),
          );
          return rows.any((row) => row.descriptor.spaceId == unattended);
        }, reason: 'replica did not receive the new channel listing');
        expect(await nextOwner.groups.load(unattended), isNull);
        await owner.close();
        genesis = null;
        reader = await HeadlessRuntime.start(
          config: readerConfig,
          password: password,
          apiToken: apiToken,
        );
        expect(
          (await reader.groups.stateOf(spaceId))?.isMember(readerId),
          isTrue,
        );
        expect(
          (await reader.groups.messagesOf(spaceId)).where(
            (row) => row.author == publisherId && row.body == publisherBody,
          ),
          hasLength(1),
        );
        final rebooted = reader;
        await _join(rebooted, nextOwner);
        await _waitUntil(() async {
          final rows = await rebooted.groups.searchPublicSpaceDiscovery(
            'lighthouse',
            timeout: const Duration(seconds: 3),
          );
          if (rows.isEmpty) return false;
          expect(rows.single.descriptor.spaceId, unattended);
          expect(rows.single.matchedChannels, [secondChannel.name]);
          expect(rows.single.holders.single.holder, ownerId);
          return true;
        }, reason: 'channel name unavailable with its sole publisher offline');
        expect(await rebooted.groups.load(unattended), isNull);
        await reader.close();
        expect(Directory(readerConfig.runtimeDir).listSync(), isEmpty);
        expect(
          devLogSnapshot(limit: 4000).lines,
          isNot(anyElement(contains('boot group sync failed'))),
        );
      } finally {
        await reader?.close();
        await publisher?.close();
        await genesis?.close();
      }

      // Runtime sockets/configs are deleted on close and durable stores are
      // encrypted. The scan is a final live guard against an accidental
      // plaintext side log or metric dump in the per-node directories.
      expect(await _containsBytes(temp, utf8.encode(plaintextCanary)), isFalse);
      expect(
        await _containsBytes(temp, utf8.encode(plaintextCanary.toLowerCase())),
        isFalse,
      );
    },
    skip: enabled
        ? false
        : 'set PUBLIC_SPACE_DISCOVERY_LIVE=1 with both native dylibs',
    timeout: const Timeout(Duration(minutes: 12)),
  );
}

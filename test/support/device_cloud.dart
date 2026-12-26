import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:veil_flutter/veil_flutter.dart' as veil;
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/domain/cloud.dart';
import 'package:xveil/state/cloud_service.dart';
import 'package:xveil/state/group_service.dart';
import 'package:xveil/state/messaging.dart';

import 'stand_services.dart';

// A receipt on the physical path must not hide a stranded copy under
// the shared identity or another address in these disposable profiles.
Future<bool> deviceQueuesEmpty(
  HiddenVolumeStorage source,
  HiddenVolumeStorage target,
) async =>
    (await source.pendingOutboxFrames()).isEmpty &&
    (await target.pendingOutboxFrames()).isEmpty;

Future<CloudService> openStandCloud(
  GroupService group,
  MessagingService messaging,
  HiddenVolumeStorage storage,
) async {
  final service = standCloudService(group, messaging, storage);
  addTearDown(service.close);
  await service.start();
  return service;
}

typedef DeviceWait = Future<void> Function(String, Future<bool> Function());

Future<String> linkStandDevices(
  GroupService primary,
  GroupService secondary,
  HiddenVolumeStorage store,
  DeviceWait wait,
) async {
  final phrase = veil.generateMasterPhrase();
  final bundle = veil.createHybrid512SovereignBundle(phrase);
  await store.storeFile(GroupService.kSovereignBundleSetting, bundle);
  final signer = NativeSovereignGroupSigner.openBundle(bundle, phrase);
  try {
    expect(
      await primary.linkDevice(secondary.selfId, sovereign: signer),
      isTrue,
    );
  } finally {
    signer.close();
  }
  final gid = NodeId.fromHex((await primary.deviceGroupIdHex())!);
  await wait(
    'signed device snapshot',
    () async => await secondary.load(gid) != null,
  );
  expect(await secondary.adoptDeviceGroup(gid), isTrue);
  expect(await secondary.localSovereignBundle(), bundle);
  return phrase;
}

Future<void> exerciseDeviceCloud({
  required GroupService primary,
  required GroupService secondary,
  required MessagingService sender,
  required MessagingService recipient,
  required HiddenVolumeStorage source,
  required HiddenVolumeStorage target,
  required String phrase,
  required DeviceWait wait,
  required Future<void> Function() retireKey,
  required Future<void> Function() disconnect,
  required Future<void> Function() reconnect,
}) async {
  final alice = primary.myDevice!, bob = secondary.myDevice!;
  expect(primary.selfId, secondary.selfId);
  expect(await primary.deviceGroupIdHex(), isNotNull);
  expect(await secondary.deviceGroupIdHex(), await primary.deviceGroupIdHex());
  final origin = await openStandCloud(primary, sender, source);
  final replica = await openStandCloud(secondary, recipient, target);
  Future<CloudItem> verify(
    CloudService cloud,
    CloudItem expected,
    String body,
  ) async {
    await wait(
      'note revision ${expected.revision}',
      () async => (await cloud.listItems()).any(
        (row) => row.contentId == expected.contentId,
      ),
    );
    final item = (await cloud.listItems()).single;
    expect(item.id, expected.id);
    expect(item.revision, expected.revision);
    expect(cloud.noteHeads(item).single.contentId, expected.contentId);
    expect(
      await cloud.loadTextNote(item).timeout(const Duration(seconds: 30)),
      body,
    );
    return item;
  }

  Future<bool> pending(HiddenVolumeStorage store, NodeId peer) async =>
      (await store.pendingOutboxFrames()).any((row) => row.peerHex == peer.hex);
  String? previous;
  Future<bool> drained() async {
    final counts = <String, int>{};
    for (final (side, store, device) in [
      ('source', source, bob),
      ('target', target, alice),
    ]) {
      for (final row in await store.pendingOutboxFrames()) {
        final destination = row.peerHex == device.hex
            ? 'device'
            : row.peerHex == primary.selfId.hex
            ? 'identity'
            : 'other';
        final kind = switch (row.frameId) {
          final id when id.startsWith('p2p:ep:') => 'endpoint',
          final id when id.startsWith('grp:') => 'group',
          final id when id.startsWith('grpc:') => 'chunk',
          _ => 'other',
        };
        counts.update(
          '$side/$destination/$kind',
          (n) => n + 1,
          ifAbsent: () => 1,
        );
      }
    }
    final summary = counts.toString();
    if (previous != summary) {
      previous = summary;
      stdout.writeln('Device cloud pending $summary');
    }
    return counts.isEmpty;
  }

  final first = await origin.saveTextNote(title: 'Embedded', body: 'first');
  final copy = await verify(replica, first, 'first');
  await wait('initial receipts', drained);
  await disconnect();
  final body = '0123456789abcdef' * 32768 + 'offline edit tail';
  final edit = await replica.saveTextNote(
    itemId: copy.id,
    title: copy.name,
    body: body,
    expectedRevision: copy.revision,
    expectedContentId: copy.contentId,
  );
  await wait('queued sibling edit', () => pending(target, alice));
  expect(await source.hasFile(edit.contentId!), isFalse);
  expect((await origin.listItems()).single.contentId, first.contentId);
  await reconnect();
  final current = await verify(origin, edit, body);
  await wait('device receipts', drained);
  final bytes = Uint8List.fromList(
    List.generate(1024 * 1024 + 17, (i) => (i * 13 + (i >> 17)) & 255),
  );
  final file = await origin.importContent(
    name: 'replica.bin',
    size: bytes.length,
    readRange: (offset, length) async =>
        Uint8List.sublistView(bytes, offset, offset + length),
  );
  final cid = file.contentId!;
  await wait(
    'cloud file metadata',
    () async => (await replica.listItems()).any((row) => row.contentId == cid),
  );
  final remote = (await replica.listItems()).singleWhere(
    (row) => row.id == file.id,
  );
  expect(await target.hasFile(cid), isFalse);
  await replica.setItemSelectedForReplication(remote.id, selected: true);
  await replica.setReplicationMode(CloudReplicationMode.selected);
  await wait('automatic file replication', () => target.hasFile(cid));
  expect(await replica.verifyItem(remote), isTrue);
  expect(await target.readFileRange(cid, 0, bytes.length), bytes);
  expect(
    (await replica.listItems()).map((row) => row.id),
    unorderedEquals([edit.id, file.id]),
  );
  await wait('replication receipts', drained);
  expect(await source.loadMessages(bob.hex), isEmpty);
  expect(await target.loadMessages(alice.hex), isEmpty);
  await retireKey();
  primary.onMemberRevoked = (device) async {
    await sender.dropPendingFramesFor(device);
  };
  final signer = NativeSovereignGroupSigner.openBundle(
    (await primary.localSovereignBundle())!,
    phrase,
  );
  try {
    expect(await primary.revokeDevice(bob, sovereign: signer), isTrue);
  } finally {
    signer.close();
  }
  expect(await primary.isMyDeviceOrMaster(bob), isFalse);
  final secret = await origin.saveTextNote(
    itemId: current.id,
    title: current.name,
    body: 'after removal',
    expectedRevision: current.revision,
    expectedContentId: current.contentId,
  );
  expect(await pending(source, bob), isFalse);
  expect(await target.hasFile(secret.contentId!), isFalse);
  expect(
    (await replica.listItems())
        .singleWhere((row) => row.id == edit.id)
        .contentId,
    edit.contentId,
  );
}

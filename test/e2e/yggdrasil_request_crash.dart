// Run only through tool/yggdrasil_request_crash.py. The writer deliberately
// exits without closing its temporary encrypted volume or notifying Flutter.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hidden_volume/hidden_volume.dart' as hv;
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/node/yggdrasil.dart';
import 'package:xveil/data/node/yggdrasil_contacts.dart';
import 'package:xveil/data/storage/async_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/storage/hv_kv_log_store.dart';
import 'package:xveil/data/storage/hv_native.dart';
import 'package:xveil/data/storage/kv_log_store.dart';
import 'package:xveil/data/transport/bootstrap_invite.dart';
import 'package:xveil/data/transport/loopback_transport.dart';
import 'package:xveil/data/transport/wire_envelope.dart';
import 'package:xveil/state/messaging.dart';

class _InterruptedStore extends HvKvLogStore {
  _InterruptedStore(super.space, this.marker, this.phase);
  final File marker;
  final String phase;

  Never _interrupt() {
    marker.writeAsStringSync(phase, flush: true);
    exit(75);
  }

  @override
  int commit(List<KvLogOp> ops) {
    final writes = ops.whereType<PutOp>();
    if (!writes.any((op) => op.namespace == Ns.outboxIndex)) {
      return super.commit(ops);
    }
    expect(
      writes.where(
        (op) =>
            op.namespace == Ns.settings &&
            utf8.decode(op.key).startsWith('set:ygg.req.1.'),
      ),
      hasLength(1),
    );
    if (phase == 'before') _interrupt();
    super.commit(ops);
    _interrupt();
  }
}

void main() {
  test('request and Yggdrasil route survive the same commit', () async {
    final root = Platform.environment['XV_REQUEST_CRASH_DIR']!;
    final phase = Platform.environment['XV_REQUEST_CRASH_PHASE']!;
    expect(['before', 'after', 'read'], contains(phase));
    final marker = File('$root/boundary');
    final path = '$root/fixture.hv';
    const password = 'request-crash-fixture';
    final invite = BootstrapInvite(
      publicKey: Uint8List(32)..fillRange(0, 32, 2),
      nonce: Uint8List.fromList([1, 2, 3]),
      transport: 'tcp://[201::2]:9000',
    );
    final peer = invite.nodeId;
    expect(ensureHiddenVolumeLoaded(), isTrue);
    if (phase != 'read') {
      expect(File(path).existsSync(), isFalse);
      final space = hv.HvSpace.create(
        path: path,
        password: Uint8List.fromList(utf8.encode(password)),
        argon: hv.ArgonPreset.min,
      );
      final raw = _InterruptedStore(space, marker, phase);
      final storage = HiddenVolumeStorage.async(
        ({required password, required create}) async =>
            SyncWrappedAsyncKvLogStore(raw),
      );
      expect(
        await storage.open(password: password, createIfMissing: true),
        isTrue,
      );
      await storage.putSetting(yggdrasilSetting, '1');
      final wire = LoopbackTransport(localNodeId: NodeId(Uint8List(32)));
      final service = MessagingService(wire, storage);
      expect(await service.stageYggdrasilRequest(invite), isTrue);
      await service.submitContactRequest(peer, 'offline greeting');
      fail('Admission did not reach the crash boundary');
    }
    final storage = HiddenVolumeStorage.async(workerSpaceOpener(path));
    expect(
      await storage.open(password: password, createIfMissing: false),
      isTrue,
    );
    addTearDown(storage.close);
    final greeting = (await storage.loadMessages(peer.hex)).single;
    expect(greeting.body, 'offline greeting');
    final frames = await storage.pendingOutboxFrames();
    final route = await YggdrasilContacts(
      storage,
    ).pendingRequest(peer, DateTime.now());
    if (marker.readAsStringSync() == 'before') {
      expect(frames, isEmpty);
      expect(route, isNull);
      // The local draft predates admission. Reimporting and retrying after
      // a crash must keep its ID instead of appending another greeting.
      final wire = LoopbackTransport(localNodeId: NodeId(Uint8List(32)));
      addTearDown(wire.dispose);
      final service = MessagingService(wire, storage);
      addTearDown(service.dispose);
      expect(await service.stageYggdrasilRequest(invite), isTrue);
      await service.resendRequest(peer);
      final recovered = (await storage.pendingOutboxFrames()).single;
      expect(recovered.frameId, 'request:${greeting.id}');
      expect((await storage.loadMessages(peer.hex)).single.id, greeting.id);
      expect(
        (await YggdrasilContacts(
          storage,
        ).pendingRequest(peer, DateTime.now()))?.toUri(),
        invite.toUri(),
      );
    } else {
      expect(frames.single.frameId, 'request:${greeting.id}');
      expect(WireEnvelope.decode(frames.single.wire).body, greeting.body);
      expect(route?.toUri(), invite.toUri());
    }
  });
}

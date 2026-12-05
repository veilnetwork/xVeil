import 'dart:async';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/storage/fake_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/data/storage/storage.dart';
import 'package:xveil/state/contact_decision_sync.dart';
import 'package:xveil/state/contact_preferences_sync.dart';
import 'package:xveil/state/call_log_sync.dart';

class _HeldPublisherStorage extends HiddenVolumeStorage {
  _HeldPublisherStorage()
    : super(({required password, required create}) => FakeKvLogStore());
  String? hold;
  final entered = Completer<void>(), gate = Completer<void>();
  Future<void> _wait(String kind) async {
    if (hold != kind) return;
    if (!entered.isCompleted) entered.complete();
    await gate.future;
  }

  @override
  Future<List<PendingContactPreferences>> pendingContactPreferences({
    int limit = 64,
    String? afterPeerHex,
  }) async {
    await _wait('preferences');
    return super.pendingContactPreferences(
      limit: limit,
      afterPeerHex: afterPeerHex,
    );
  }

  @override
  Future<List<PendingContactDecision>> pendingContactDecisions({
    int limit = 64,
    String? afterPeerHex,
  }) async {
    await _wait('decisions');
    return super.pendingContactDecisions(
      limit: limit,
      afterPeerHex: afterPeerHex,
    );
  }

  @override
  Future<List<PendingCallLogSync>> pendingCallLogSync({
    int limit = 64,
    String? afterCallId,
  }) async {
    await _wait('call history');
    return super.pendingCallLogSync(limit: limit, afterCallId: afterCallId);
  }
}

void main() {
  for (final stage in ['linked', 'own device', 'pending']) {
    for (final kind in ['preferences', 'decisions', 'call history']) {
      if (stage == 'own device' && kind == 'call history') continue;
      test('round13: $kind publisher $stage read releases closure', () async {
        final storage = _HeldPublisherStorage();
        await storage.open(password: 'p', createIfMissing: true);
        addTearDown(storage.close);
        final entered = storage.entered, gate = storage.gate;
        Future<bool> held() async {
          if (!entered.isCompleted) entered.complete();
          await gate.future;
          return stage == 'linked';
        }

        final peer = NodeId(Uint8List(32)..fillRange(0, 32, 2));
        await storage.upsertContact(
          Contact(nodeId: peer, status: ContactStatus.pendingIncoming),
        );
        late Future<bool> Function() flush;
        late Future<void> Function() close;
        if (kind == 'preferences') {
          await storage.updateContactPrefs(
            peer,
            (c) => c.copyWith(name: 'Fixture'),
            queueForSync: true,
          );
          final p = ContactPreferencesPublisher(
            storage: storage,
            isLinked: stage == 'linked' ? held : () async => true,
            isOwnDevice: stage == 'own device'
                ? (_) => held()
                : (_) async => false,
            loadPublished: () async => [],
            post: (rows) async => List.filled(rows.length, true),
          );
          flush = p.flush;
          close = p.close;
        } else if (kind == 'decisions') {
          await storage.setContactStatus(peer, ContactStatus.accepted);
          final p = ContactDecisionPublisher(
            storage: storage,
            isLinked: stage == 'linked' ? held : () async => true,
            isOwnDevice: stage == 'own device'
                ? (_) => held()
                : (_) async => false,
            loadPublished: () async => [],
            post: (rows) async => List.filled(rows.length, true),
          );
          flush = p.flush;
          close = p.close;
        } else {
          final p = CallLogPublisher(
            storage: storage,
            isLinked: stage == 'linked' ? held : () async => true,
            loadPublished: () async => [],
            post: (_) async => true,
            reconcile: (_) async {},
          );
          // The publisher loads its committed history at first run, even prior
          // to the legacy migration which may enqueue rows.
          flush = p.flush;
          close = p.close;
        }
        if (stage == 'pending') storage.hold = kind;
        final publishing = flush();
        try {
          await entered.future.timeout(const Duration(seconds: 2));
          final closing = close();
          try {
            expect(await publishing.timeout(const Duration(seconds: 1)), false);
            await closing.timeout(const Duration(seconds: 1));
            expect(gate.isCompleted, false);
          } finally {
            gate.complete();
            await publishing;
            await closing;
          }
        } finally {
          if (!gate.isCompleted) gate.complete();
        }
      });
    }
  }
}

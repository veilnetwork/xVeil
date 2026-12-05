import 'dart:async';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/storage/fake_kv_log_store.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/state/contact_decision_sync.dart';
import 'package:xveil/state/contact_preferences_sync.dart';
import 'package:xveil/state/call_log_sync.dart';

void main() {
  for (final kind in ['preferences', 'decisions', 'call history']) {
    test('$kind publisher closes despite pending read', () async {
      final storage = HiddenVolumeStorage(
        ({required password, required create}) => FakeKvLogStore(),
      );
      await storage.open(password: 'p', createIfMissing: true);
      addTearDown(storage.close);
      final entered = Completer<void>(), gate = Completer<void>();
      Future<List<T>> held<T>() async {
        if (!entered.isCompleted) entered.complete();
        await gate.future;
        return [];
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
          isLinked: () async => true,
          isOwnDevice: (_) async => false,
          loadPublished: held,
          post: (rows) async => List.filled(rows.length, true),
        );
        flush = p.flush;
        close = p.close;
      } else if (kind == 'decisions') {
        await storage.setContactStatus(peer, ContactStatus.accepted);
        final p = ContactDecisionPublisher(
          storage: storage,
          isLinked: () async => true,
          isOwnDevice: (_) async => false,
          loadPublished: held,
          post: (rows) async => List.filled(rows.length, true),
        );
        flush = p.flush;
        close = p.close;
      } else {
        final p = CallLogPublisher(
          storage: storage,
          isLinked: () async => true,
          loadPublished: held,
          post: (_) async => true,
          reconcile: (_) async {},
        );
        // The publisher loads its committed history at first run, even prior
        // to the legacy migration which may enqueue rows.
        flush = p.flush;
        close = p.close;
      }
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

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/state/unified_inbox.dart';

void main() {
  for (final count in [2, 5, 10]) {
    test(
      'closing one of $count inboxes removes only its rows and unread',
      () async {
        final sources = {
          for (var i = 0; i < count; i++)
            'owner$i': StreamController<List<UnifiedInboxEntry>>(),
        };
        final snapshots = <List<UnifiedInboxEntry>>[];
        final sub = mergeInboxStreams({
          for (final e in sources.entries) e.key: e.value.stream,
        }).listen(snapshots.add);
        addTearDown(() async {
          await sub.cancel();
          for (final s in sources.values) {
            expect(s.hasListener, isFalse);
            await s.close();
          }
        });
        final peer = Contact(nodeId: NodeId(Uint8List(32)));
        for (final e in sources.entries) {
          e.value.add([
            UnifiedInboxEntry(
              identityLabel: e.key,
              conversation: Conversation(peer: peer, unread: 2),
            ),
          ]);
        }
        await Future<void>.delayed(Duration.zero);
        expect(snapshots.last.length, count);
        expect(unifiedInboxUnread(snapshots.last), count * 2);
        await sources['owner1']!.close();
        await Future<void>.delayed(Duration.zero);
        expect(
          snapshots.last.map((e) => e.identityLabel),
          isNot(contains('owner1')),
        );
        expect(unifiedInboxUnread(snapshots.last), (count - 1) * 2);
      },
    );
  }
}

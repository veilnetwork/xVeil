import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/storage/storage.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/state/app_controller.dart';
import 'package:xveil/state/messaging.dart';
import 'package:xveil/state/multi_identity_session.dart';
import 'package:xveil/state/providers.dart';
import 'package:xveil/state/unified_inbox.dart';

NodeId _id(int s) => NodeId(Uint8List.fromList(List.filled(32, s)));

Conversation _conv(
  int seed, {
  String? last,
  DateTime? at,
  int unread = 0,
  bool archived = false,
  int? ttl,
}) => Conversation(
  unread: unread,
  peer: Contact(
    nodeId: _id(seed),
    name: 'peer$seed',
    archived: archived,
    disappearingTtlSeconds: ttl,
  ),
  lastMessage: last == null
      ? null
      : Message(
          id: 'm$seed',
          conversationId: _id(seed).hex,
          direction: MessageDirection.incoming,
          body: last,
          timestamp: at ?? DateTime(2026, 1, 1),
        ),
);

UnifiedInboxEntry _entry(
  String label,
  int seed, {
  DateTime? at,
  int unread = 0,
  String? last = 'hi',
}) => UnifiedInboxEntry(
  identityLabel: label,
  conversation: _conv(seed, last: last, at: at, unread: unread),
);

class _Storage extends Fake implements Storage {
  _Storage(this.conversations);

  final List<Conversation> conversations;
  int reads = 0;

  @override
  Future<List<Conversation>> loadConversations() async {
    reads++;
    return conversations;
  }

  @override
  Future<Contact?> getContact(NodeId nodeId) async => null;
}

class _Messaging extends Fake implements MessagingService {
  _Messaging(this.selfHex, {this.cutoffs = const {}});

  final String selfHex;
  final Map<String, DateTime> cutoffs;
  final _changes = StreamController<void>.broadcast();
  int cutoffReads = 0;

  @override
  Stream<void> get changes => _changes.stream;

  @override
  Future<String> savedSelfHex() async => selfHex;

  @override
  Future<DateTime?> disappearingCutoffOf(NodeId peer) async {
    cutoffReads++;
    return cutoffs[peer.hex];
  }

  void notify() => _changes.add(null);
  Future<void> close() => _changes.close();
}

class _Session extends Fake implements MultiIdentitySession {
  _Session(this.stores, this.services);

  final Map<String, Storage> stores;
  final Map<String, MessagingService?> services;

  @override
  List<String> get labels => stores.keys.toList();

  @override
  Storage? storageFor(String label) => stores[label];

  @override
  MessagingService? messagingFor(String label) => services[label];
}

/// The merge emits progressively as each identity's first snapshot lands, so a
/// caller wanting every identity waits for them rather than taking the first
/// emission.
Future<List<UnifiedInboxEntry>> _rowsWith(
  ProviderContainer c,
  int expected,
) async {
  for (var i = 0; i < 500; i++) {
    final value = c.read(unifiedInboxProvider).value;
    if (value != null && value.length >= expected) return value;
    await Future<void>.delayed(Duration.zero);
  }
  throw StateError('inbox never reached $expected rows');
}

void main() {
  group('ordering and filtering', () {
    test('one list across identities, newest first', () {
      final merged = mergeUnifiedInbox({
        'work': [_entry('work', 1, at: DateTime(2026, 3, 1))],
        'home': [
          _entry('home', 2, at: DateTime(2026, 5, 1)),
          _entry('home', 3, at: DateTime(2026, 1, 1)),
        ],
      });
      expect(merged.map((e) => e.key).toList(), [
        'home/${_id(2).hex}',
        'work/${_id(1).hex}',
        'home/${_id(3).hex}',
      ]);
    });

    test('the same peer in two identities stays two distinct rows', () {
      final merged = mergeUnifiedInbox({
        'work': [_entry('work', 7, at: DateTime(2026, 3, 1))],
        'home': [_entry('home', 7, at: DateTime(2026, 2, 1))],
      });
      expect(merged, hasLength(2));
      expect(merged.map((e) => e.identityLabel).toList(), ['work', 'home']);
      expect(merged.map((e) => e.peerHex).toSet(), hasLength(1));
      expect(merged.map((e) => e.key).toSet(), hasLength(2));
    });

    test('equal timestamps order stably instead of reshuffling', () {
      final at = DateTime(2026, 4, 1);
      List<String> keys(Map<String, List<UnifiedInboxEntry>> src) =>
          mergeUnifiedInbox(src).map((e) => e.key).toList();
      final a = keys({
        'b': [_entry('b', 2, at: at)],
        'a': [_entry('a', 1, at: at)],
      });
      final b = keys({
        'a': [_entry('a', 1, at: at)],
        'b': [_entry('b', 2, at: at)],
      });
      expect(a, b);
      expect(a.first, startsWith('a/'));
    });

    test('a conversation with no messages sorts last, not first', () {
      final merged = mergeUnifiedInbox({
        'a': [
          _entry('a', 1, last: null),
          _entry('a', 2, at: DateTime(2026, 1, 1)),
        ],
      });
      expect(merged.last.conversation.lastMessage, isNull);
    });

    test('filter narrows to one identity; null keeps all', () {
      final all = mergeUnifiedInbox({
        'work': [_entry('work', 1)],
        'home': [_entry('home', 2)],
      });
      expect(filterUnifiedInbox(all, null), hasLength(2));
      expect(
        filterUnifiedInbox(all, 'work').map((e) => e.identityLabel),
        everyElement('work'),
      );
      // A label that left the session selects nothing rather than silently
      // widening back to every identity.
      expect(filterUnifiedInbox(all, 'gone'), isEmpty);
    });

    test('unread totals and per-identity counts', () {
      final all = mergeUnifiedInbox({
        'work': [_entry('work', 1, unread: 3), _entry('work', 2, unread: 2)],
        'home': [_entry('home', 3, unread: 5)],
      });
      expect(unifiedInboxUnread(all), 10);
      expect(unifiedInboxUnreadByLabel(all), {'work': 5, 'home': 5});
    });
  });

  group('stream merge', () {
    test('re-emits the whole sorted list when one identity updates', () async {
      final a = StreamController<List<UnifiedInboxEntry>>();
      final b = StreamController<List<UnifiedInboxEntry>>();
      addTearDown(a.close);
      addTearDown(b.close);
      final merged = mergeInboxStreams({'a': a.stream, 'b': b.stream});
      final seen = <List<String>>[];
      final sub = merged.listen(
        (rows) => seen.add(rows.map((e) => e.key).toList()),
      );
      addTearDown(sub.cancel);

      a.add([_entry('a', 1, at: DateTime(2026, 1, 1))]);
      await Future<void>.delayed(Duration.zero);
      b.add([_entry('b', 2, at: DateTime(2026, 6, 1))]);
      await Future<void>.delayed(Duration.zero);
      expect(seen.last, ['b/${_id(2).hex}', 'a/${_id(1).hex}']);

      a.add([_entry('a', 1, at: DateTime(2026, 9, 1))]);
      await Future<void>.delayed(Duration.zero);
      expect(seen.last.first, 'a/${_id(1).hex}');
    });

    test('a failing identity drops out without blanking the others', () async {
      final a = StreamController<List<UnifiedInboxEntry>>();
      final b = StreamController<List<UnifiedInboxEntry>>();
      addTearDown(a.close);
      addTearDown(b.close);
      final rows = <List<UnifiedInboxEntry>>[];
      final sub = mergeInboxStreams({
        'a': a.stream,
        'b': b.stream,
      }).listen(rows.add);
      addTearDown(sub.cancel);

      a.add([_entry('a', 1)]);
      b.add([_entry('b', 2)]);
      await Future<void>.delayed(Duration.zero);
      expect(rows.last, hasLength(2));

      // Stale rows must not survive the error: that is the locked-data leak.
      a.addError(StateError('store mid-teardown'));
      await Future<void>.delayed(Duration.zero);
      expect(rows.last.map((e) => e.identityLabel), ['b']);
    });

    test('no sources yields an empty list, not a hanging stream', () async {
      expect(await mergeInboxStreams(const {}).first, isEmpty);
    });
  });

  group('provider gating', () {
    ProviderContainer container({
      required MultiIdentitySession? session,
      String? active = 'home',
      bool locked = false,
    }) {
      final c = ProviderContainer(
        overrides: [
          sessionWorkIdentityProvider.overrideWithValue(locked ? null : _id(9)),
          sessionProvider.overrideWith((_) => session),
          activeIdentityProvider.overrideWith((_) => active),
        ],
      );
      addTearDown(c.dispose);
      return c;
    }

    test('a single identity keeps the existing single-user list', () {
      final stores = {
        'home': _Storage([_conv(1, last: 'x')]),
      };
      final c = container(
        session: _Session(stores, {'home': _Messaging(_id(9).hex)}),
      );
      expect(c.read(unifiedInboxEnabledProvider), isFalse);
      expect(c.read(unifiedInboxIdentitiesProvider), ['home']);
    });

    test('no session at all is not the unified inbox', () {
      final c = container(session: null, active: null);
      expect(c.read(unifiedInboxEnabledProvider), isFalse);
      expect(c.read(unifiedInboxIdentitiesProvider), isEmpty);
    });

    test('locked phase reads nothing, even with hosted stores', () async {
      final stores = {
        'home': _Storage([_conv(1, last: 'secret-home')]),
        'work': _Storage([_conv(2, last: 'secret-work')]),
      };
      final c = container(
        session: _Session(stores, {
          'home': _Messaging(_id(9).hex),
          'work': _Messaging(_id(8).hex),
        }),
        locked: true,
      );
      expect(c.read(unifiedInboxEnabledProvider), isFalse);
      expect(c.read(unifiedInboxIdentitiesProvider), isEmpty);
      // Riverpod 3 auto-disposes an unlistened provider mid-load.
      final sub = c.listen(unifiedInboxProvider, (_, _) {});
      addTearDown(sub.close);
      expect(await c.read(unifiedInboxProvider.future), isEmpty);
      expect(stores['home']!.reads, 0);
      expect(stores['work']!.reads, 0);
    });

    test('only identities the session actually opened are listed', () {
      // A hidden or locked identity never enters `session.labels`; the inbox
      // must not reach around the session to find it.
      final stores = {
        'home': _Storage([_conv(1)]),
        'work': _Storage([_conv(2)]),
      };
      final c = container(
        session: _Session(stores, {
          'home': _Messaging(_id(9).hex),
          'work': _Messaging(_id(8).hex),
        }),
      );
      expect(c.read(unifiedInboxIdentitiesProvider), ['home', 'work']);
      expect(c.read(unifiedInboxEnabledProvider), isTrue);
    });

    test('a boot-failed identity is skipped, not shown unscrubbed', () {
      final stores = {
        'home': _Storage([_conv(1, last: 'ok')]),
        'work': _Storage([_conv(2, last: 'no-service', ttl: 60)]),
      };
      final c = container(
        session: _Session(stores, {
          'home': _Messaging(_id(9).hex),
          'work': null,
        }),
      );
      expect(c.read(unifiedInboxIdentitiesProvider), ['home']);
      expect(c.read(unifiedInboxEnabledProvider), isFalse);
    });
  });

  group('per-identity visibility', () {
    test(
      'expired disappearing previews lose their body, keep unread',
      () async {
        final expiredAt = DateTime(2026, 2, 1);
        final homeStore = _Storage([
          _conv(
            1,
            last: 'vanish-home',
            at: DateTime(2026, 1, 1),
            ttl: 60,
            unread: 4,
          ),
        ]);
        final workStore = _Storage([
          _conv(2, last: 'still-here', at: DateTime(2026, 5, 1), ttl: 60),
        ]);
        final home = _Messaging(_id(9).hex, cutoffs: {_id(1).hex: expiredAt});
        final work = _Messaging(_id(8).hex);
        addTearDown(home.close);
        addTearDown(work.close);
        final c = ProviderContainer(
          overrides: [
            sessionWorkIdentityProvider.overrideWithValue(_id(9)),
            activeIdentityProvider.overrideWith((_) => 'home'),
            sessionProvider.overrideWith(
              (_) => _Session(
                {'home': homeStore, 'work': workStore},
                {'home': home, 'work': work},
              ),
            ),
          ],
        );
        addTearDown(c.dispose);
        final keepAlive = c.listen(unifiedInboxProvider, (_, _) {});
        addTearDown(keepAlive.close);

        final rows = await _rowsWith(c, 2);
        final byLabel = {for (final r in rows) r.identityLabel: r};
        expect(byLabel['home']!.conversation.lastMessage, isNull);
        expect(byLabel['home']!.unread, 4);
        expect(byLabel['work']!.conversation.lastMessage!.body, 'still-here');
        // Each cutoff came from its OWN identity's service.
        expect(home.cutoffReads, 1);
        expect(work.cutoffReads, 1);
      },
    );

    test('Saved Messages is resolved against the row owner', () async {
      final homeSelf = _id(9);
      final workSelf = _id(8);
      final homeStore = _Storage([_conv(9, last: 'my notes')]);
      final workStore = _Storage([
        _conv(8, last: 'work notes'),
        _conv(9, last: 'peer'),
      ]);
      final home = _Messaging(homeSelf.hex);
      final work = _Messaging(workSelf.hex);
      addTearDown(home.close);
      addTearDown(work.close);
      final c = ProviderContainer(
        overrides: [
          sessionWorkIdentityProvider.overrideWithValue(homeSelf),
          activeIdentityProvider.overrideWith((_) => 'home'),
          sessionProvider.overrideWith(
            (_) => _Session(
              {'home': homeStore, 'work': workStore},
              {'home': home, 'work': work},
            ),
          ),
        ],
      );
      addTearDown(c.dispose);
      final keepAlive = c.listen(unifiedInboxProvider, (_, _) {});
      addTearDown(keepAlive.close);

      final rows = await _rowsWith(c, 3);
      bool saved(String label, int seed) => rows
          .firstWhere(
            (r) => r.identityLabel == label && r.peerHex == _id(seed).hex,
          )
          .isSaved;
      expect(saved('home', 9), isTrue);
      expect(saved('work', 8), isTrue);
      // The same hex that is home's own notes is an ordinary peer for work.
      expect(saved('work', 9), isFalse);
    });

    test('a change in one identity refreshes the merged list', () async {
      final homeStore = _Storage([
        _conv(1, last: 'first', at: DateTime(2026, 1, 1)),
      ]);
      final workStore = _Storage([
        _conv(2, last: 'second', at: DateTime(2026, 2, 1)),
      ]);
      final home = _Messaging(_id(9).hex);
      final work = _Messaging(_id(8).hex);
      addTearDown(home.close);
      addTearDown(work.close);
      final c = ProviderContainer(
        overrides: [
          sessionWorkIdentityProvider.overrideWithValue(_id(9)),
          activeIdentityProvider.overrideWith((_) => 'home'),
          sessionProvider.overrideWith(
            (_) => _Session(
              {'home': homeStore, 'work': workStore},
              {'home': home, 'work': work},
            ),
          ),
        ],
      );
      addTearDown(c.dispose);
      final sub = c.listen(unifiedInboxProvider, (_, _) {});
      addTearDown(sub.close);

      await _rowsWith(c, 2);
      homeStore.conversations
        ..clear()
        ..add(_conv(1, last: 'newest', at: DateTime(2026, 9, 1)));
      home.notify();
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      final rows = await _rowsWith(c, 2);
      expect(rows.first.identityLabel, 'home');
      expect(rows.first.conversation.lastMessage!.body, 'newest');
    });
  });
}

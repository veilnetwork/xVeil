// Multi-device brick 1 (doc/MULTIDEVICE-DESIGN.md): the sync-event codec and
// its deterministic last-write-wins fold.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/domain/device_sync.dart';

/// Drain the microtask queue: the gate's per-key chain hands work to the event
/// loop, so a synchronous assertion right after [DeviceSyncApplyGate.offer]
/// would be reading the state before the applier has had a turn.
Future<void> _pump() async {
  for (var i = 0; i < 4; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  DeviceSyncEvent ev(DeviceSyncKind k, String key, int ts,
          [Map<String, dynamic> p = const {}]) =>
      DeviceSyncEvent(kind: k, key: key, tsMs: ts, payload: p);

  test('body codec round-trips every kind', () {
    for (final k in DeviceSyncKind.values) {
      final e = ev(k, 'id-1', 42, {'a': 1, 'b': 'x'});
      final rt = DeviceSyncEvent.fromBody(e.toBody())!;
      expect(rt.kind, k);
      expect(rt.key, 'id-1');
      expect(rt.tsMs, 42);
      expect(rt.payload, {'a': 1, 'b': 'x'});
    }
  });

  test('fromBody rejects malformed / unknown-vocabulary bodies', () {
    expect(DeviceSyncEvent.fromBody('not json'), isNull);
    expect(DeviceSyncEvent.fromBody('[]'), isNull);
    expect(DeviceSyncEvent.fromBody('{"k":"laterKind","id":"x","ts":1}'),
        isNull, reason: 'a newer vocabulary is skipped, not crashed on');
    expect(DeviceSyncEvent.fromBody('{"k":"readMark","id":"","ts":1}'), isNull);
    expect(
        DeviceSyncEvent.fromBody('{"k":"readMark","id":"p","ts":"soon"}'),
        isNull);
  });

  test('logical read positions merge by sequence, not calendar date', () async {
    final peer = 'ab' * 32;
    final key = '$peer|$peer';
    final early = ev(DeviceSyncKind.readPosition, key, 2000, {'sq': 1});
    final later = ev(DeviceSyncKind.readPosition, key, 1000, {'sq': 2});
    for (final events in [[early, later], [later, early]]) {
      final winner = foldDeviceSync(events)[(DeviceSyncKind.readPosition, key)]!;
      expect(deviceReadPosition(winner)?.seq, 2);
    }
    final gate = DeviceSyncApplyGate(nowMs: () => 2000);
    final applied = <int>[];
    bool offer(DeviceSyncEvent event) => gate.offer(event, () =>
        () async { applied.add(deviceReadPosition(event)!.seq); });
    expect(offer(early), isTrue);
    expect(offer(later), isTrue);
    expect(offer(early), isFalse);
    await gate.settle();
    expect(applied, [1, 2]);
    await gate.close();
  });

  test('group read positions merge independently per chain scope', () {
    final group = 'ab' * 32;
    final left = 'cd' * 32, right = 'ef' * 32;
    final events = [
      ev(DeviceSyncKind.groupReadPosition, '$group|$left', 2000, {'sq': 3}),
      ev(DeviceSyncKind.groupReadPosition, '$group|$left', 1000, {'sq': 4}),
      ev(DeviceSyncKind.groupReadPosition, '$group|$right', 2000, {'sq': 1}),
    ];
    final folded = foldDeviceSync(events);
    expect(deviceGroupReadPosition(folded[(DeviceSyncKind.groupReadPosition, '$group|$left')]!)?.seq, 4);
    expect(deviceGroupReadPosition(folded[(DeviceSyncKind.groupReadPosition, '$group|$right')]!)?.seq, 1);
  });

  test(
    'signed read positions take effect with a far-future display date',
    () async {
      final peer = 'ab' * 32;
      final scope = 'cd' * 32;
      final future = const Duration(days: 3650).inMilliseconds;
      final chat = ev(DeviceSyncKind.readPosition, '$peer|$peer', future, {
        'sq': 5,
      });
      final group = ev(
        DeviceSyncKind.groupReadPosition,
        '$peer|$scope',
        future,
        {'sq': 7},
      );
      final invalid = ev(DeviceSyncKind.readPosition, '$peer|$scope', future, {
        'sq': 5,
      });
      final gate = DeviceSyncApplyGate(nowMs: () => 0);
      final applied = <DeviceSyncEvent>[];
      for (final event in [chat, group]) {
        expect(
          gate.offer(
            event,
            () => () async {
              applied.add(event);
            },
          ),
          isTrue,
        );
      }
      expect(deviceSyncEffectiveAt(invalid, 0), isFalse);
      await gate.settle();
      expect(applied, unorderedEquals([chat, group]));
      await gate.close();
    },
  );

  test('scoped erasures and explicit edit revisions ignore the clock bound', () {
    final peer = 'ab' * 32;
    final future = const Duration(days: 3650).inMilliseconds;
    final edit = ev(DeviceSyncKind.msgEdit, 'post', future, {
      'peer': peer,
      'sq': 2,
      'body': 'revised',
    });
    final legacy = ev(DeviceSyncKind.msgEdit, 'post', future, {
      'peer': peer,
      'body': 'legacy',
    });
    final malformed = ev(DeviceSyncKind.msgEdit, 'post', future, {
      'peer': peer,
      'sq': '3',
      'body': 'invalid revision',
    });
    final erased = ev(DeviceSyncKind.msgGone, 'post', future, {'peer': peer});
    final invalid = ev(DeviceSyncKind.msgGone, 'post', future + 1, {
      'peer': 'invalid conversation',
    });
    expect(deviceSyncEffectiveAt(edit, 0), isTrue);
    expect(deviceSyncEffectiveAt(erased, 0), isTrue);
    expect(deviceSyncEffectiveAt(legacy, 0), isFalse);
    expect(deviceSyncEffectiveAt(malformed, 0), isFalse);
    expect(deviceSyncEffectiveAt(invalid, 0), isFalse);
    final state = foldDeviceSync([erased, invalid, edit, legacy, malformed]);
    expect(state[(edit.kind, edit.key)], same(edit));
    expect(state[(erased.kind, erased.key)], same(erased));
  });

  test('clear batches accumulate only exact, conversation-scoped ids', () {
    final peer = 'ca' * 32;
    final future = const Duration(days: 3650).inMilliseconds;
    final first = messageDeletionBatch(peer, ['z', 'a'], future);
    final second = messageDeletionBatch(peer, ['b'], -future);
    final bad = ev(DeviceSyncKind.msgGoneBatch, first.key, future + 1, {
      'peer': peer,
      'ids': ['a', 'other'],
    });
    expect(deviceSyncEffectiveAt(first, 0), isTrue);
    expect(deviceSyncEffectiveAt(second, 0), isTrue);
    expect(deviceSyncEffectiveAt(bad, 0), isFalse);
    expect(deviceMessageDeletionBatch(first)?.ids, {'a', 'z'});
    expect(messageDeletionBatch(peer, ['a', 'z'], -future).key, first.key);
    expect(
      foldDeviceSync([first, second, bad]).values,
      unorderedEquals([first, second]),
    );
  });

  test('fold keeps the newest event per (kind, key), order-independent', () {
    final a1 = ev(DeviceSyncKind.readMark, 'peer-a', 10, {'wm': 10});
    final a2 = ev(DeviceSyncKind.readMark, 'peer-a', 20, {'wm': 20});
    final b1 = ev(DeviceSyncKind.settingSet, 'theme', 15, {'v': 'dark'});
    final m1 = ev(DeviceSyncKind.msgMirror, 'peer-a', 5, {'body': 'hi'});

    final f1 = foldDeviceSync([a1, a2, b1, m1]);
    final f2 = foldDeviceSync([m1, b1, a2, a1]);
    for (final f in [f1, f2]) {
      expect(f.length, 3, reason: 'msgMirror and readMark share a key but '
          'not a kind — they never collide');
      expect(f[(DeviceSyncKind.readMark, 'peer-a')]!.payload['wm'], 20);
      expect(f[(DeviceSyncKind.settingSet, 'theme')]!.payload['v'], 'dark');
      expect(f[(DeviceSyncKind.msgMirror, 'peer-a')]!.payload['body'], 'hi');
    }
  });

  test('boot reuses an unchanged identity document announcement', () {
    expect(
      identityDocumentAnnouncementNeeded(
        null,
        documentB64: 'document-v1',
        ownsGroup: true,
      ),
      isTrue,
      reason: 'a first announcement is still needed',
    );
    final held = ev(DeviceSyncKind.identityDoc, 'my-device', 10, {
      'd': 'document-v1',
      'o': true,
    });
    expect(
      identityDocumentAnnouncementNeeded(
        held,
        documentB64: 'document-v1',
        ownsGroup: true,
      ),
      isFalse,
      reason: 'an offline sibling can fetch the retained group event',
    );
    expect(
      identityDocumentAnnouncementNeeded(
        held,
        documentB64: 'document-v2',
        ownsGroup: true,
      ),
      isTrue,
      reason: 'a newly linked device changes the document',
    );
    expect(
      identityDocumentAnnouncementNeeded(
        held,
        documentB64: 'document-v1',
        ownsGroup: false,
      ),
      isTrue,
      reason: 'the master-device marker must not remain stale',
    );
    expect(
      identityDocumentAnnouncementNeeded(
        ev(DeviceSyncKind.identityDoc, 'linked-device', 11, {
          'd': 'document-v1',
        }),
        documentB64: 'document-v1',
        ownsGroup: false,
      ),
      isFalse,
    );
  });

  test('an event may not take effect before its own timestamp, give or take '
      'the tolerated skew (XV-12)', () {
    const now = 1700000000000;
    const skew = kDeviceSyncClockSkew;
    bool effective(int ts) =>
        deviceSyncEffectiveAt(ev(DeviceSyncKind.settingSet, 'k', ts), now);

    expect(effective(now - 1), isTrue);
    expect(effective(now), isTrue);
    expect(effective(now + skew.inMilliseconds), isTrue,
        reason: 'a device exactly at the tolerated skew is still believed');
    expect(effective(now + skew.inMilliseconds + 1), isFalse);
    expect(effective(now + const Duration(days: 365).inMilliseconds), isFalse);

    // Deferral, not rejection: the SAME event becomes effective once the
    // receiving clock reaches it, so nothing an honest device wrote is lost.
    final ahead = ev(DeviceSyncKind.settingSet, 'k', now + 600000);
    expect(deviceSyncEffectiveAt(ahead, now), isFalse);
    expect(deviceSyncEffectiveAt(ahead, now + 600000), isTrue);
  });

  test('the apply gate moves a slot only for events it actually applied — a '
      'refused event must not eat the honest one behind it (XV-12)', () async {
    const now = 1700000000000;
    final gate = DeviceSyncApplyGate(nowMs: () => now);
    final applied = <String>[];
    final planned = <int>[];

    // The shape the bridge sees: a settingSet body is well-formed enough to
    // parse, but its value can still be unappliable, and the applier is the
    // only thing that can tell.
    DeviceSyncEvent setting(Object? value, int ts) => DeviceSyncEvent(
          kind: DeviceSyncKind.settingSet,
          key: 'theme',
          tsMs: ts,
          payload: {'v': value},
        );
    bool offer(DeviceSyncEvent e) => gate.offer(e, () {
          planned.add(e.tsMs);
          final v = e.payload['v'];
          if (v is! String) return null; // refused — cannot be applied
          return () async => applied.add(v);
        });

    // A compromised device posts a well-formed but unappliable event, stamped
    // as far ahead as the skew bound still believes.
    const poison = now + 200000;
    expect(offer(setting(42, poison)), isFalse);
    await _pump();
    expect(applied, isEmpty);

    // Every honest edit after it is ranked OLDER than that stamp. All of them
    // must still land: the refused event left nothing behind.
    expect(offer(setting('dark', now)), isTrue);
    expect(offer(setting('light', now + 1)), isTrue);
    await _pump();
    expect(applied, ['dark', 'light']);

    // The newest-wins rule still bites for events that DID apply.
    expect(offer(setting('stale', now)), isFalse,
        reason: 'older than what landed');
    await _pump();
    expect(applied, ['dark', 'light']);

    // And an event past the clock bound is refused before the applier is even
    // consulted — it cannot take a slot by being asked about.
    planned.clear();
    expect(offer(setting('year-ahead', now + 31536000000)), isFalse);
    await _pump();
    expect(planned, isEmpty, reason: 'not effective yet — never planned');
    expect(applied, ['dark', 'light']);
  });

  test('a corrected clock lets the live presentation slot follow the fold',
      () async {
    const base = 1700000000000;
    final fast = base + const Duration(hours: 1).inMilliseconds;
    var now = fast;
    final deferred = <DeviceSyncEvent>[];
    final gate = DeviceSyncApplyGate(
      nowMs: () => now,
      onClockDeferred: deferred.add,
    );
    final applied = <DeviceSyncEvent>[];
    bool offer(DeviceSyncEvent e) =>
        gate.offer(e, () => () async => applied.add(e));
    final newLocale = ev(DeviceSyncKind.settingSet, 'locale', base);
    final futureLocale = ev(DeviceSyncKind.settingSet, 'locale', fast);
    const policy = 'signature_policy';
    expect(offer(futureLocale), isTrue);
    expect(offer(ev(DeviceSyncKind.settingSet, policy, fast)), isTrue);
    await gate.settle();
    now = base;
    expect(offer(newLocale), isTrue);
    expect(deferred, [futureLocale]);
    expect(offer(futureLocale), isFalse);
    expect(offer(ev(DeviceSyncKind.settingSet, policy, base)), isFalse);
    await gate.settle();
    expect(applied.last, same(newLocale));
    now = fast;
    expect(offer(futureLocale), isTrue);
    await gate.settle();
    expect(applied.last, same(futureLocale));
    await gate.close();
  });

  test('a queued ordinary write is deferred after a wall-clock correction', () async {
    const base = 1700000000000;
    var now = base;
    final deferred = <DeviceSyncEvent>[];
    final gate = DeviceSyncApplyGate(
      nowMs: () => now,
      onClockDeferred: deferred.add,
    );
    final first = ev(DeviceSyncKind.settingSet, 'theme', base - 1000);
    final next = ev(DeviceSyncKind.settingSet, 'theme', base);
    final entered = Completer<void>();
    final release = Completer<void>();
    final applied = <DeviceSyncEvent>[];
    expect(gate.offer(first, () => () async {
      entered.complete();
      await release.future;
      applied.add(first);
    }), isTrue);
    await entered.future;
    expect(gate.offer(next, () => () async => applied.add(next)), isTrue);
    now -= const Duration(hours: 1).inMilliseconds;
    release.complete();
    await gate.settle();
    expect(applied, [first]);
    expect(deferred, [next]);
    expect(gate.failedApplies, 0);
    now = base;
    expect(gate.offer(next, () => () async => applied.add(next)), isTrue);
    await gate.settle();
    expect(applied, [first, next]);
    await gate.close();
  });

  test('a write that FAILED is not remembered as applied (report24 CH-M3)',
      () async {
    // The watermark is moved before the work runs — admission has to be one
    // decision — and the old code left it there when the work threw. A re-fold
    // or a re-import then offers the SAME event, which loses to the watermark
    // its own failure left behind: one transient error froze that slot for the
    // life of the gate while everything reported success.
    const now = 1700000000000;
    final gate = DeviceSyncApplyGate(nowMs: () => now);
    final event = DeviceSyncEvent(
      kind: DeviceSyncKind.settingSet,
      key: 'theme',
      tsMs: now - 1000,
      payload: const {'v': 'dark'},
    );

    var attempts = 0;
    expect(
      gate.offer(event, () => () async {
        attempts++;
        throw StateError('the write failed');
      }),
      isTrue,
    );
    await gate.settle();
    expect(attempts, 1);

    var applied = 0;
    final accepted = gate.offer(event, () => () async => applied++);
    await gate.settle();

    expect(accepted, isTrue, reason: 'a failed write must leave a retry open');
    expect(applied, 1, reason: 'the retry must actually run');
  });

  test('two failures in one slot leave neither as the watermark', () async {
    // The rollback restored whatever the admission had DISPLACED, and with two
    // events admitted before either wrote, that is an event which is also
    // still in flight. When both writes failed, the second one's rollback
    // reinstated the first as though it had landed — so a retry of the first
    // lost to a watermark set by its own failure, and the slot kept an
    // applied-mark for a write that never happened (report27 X07).
    const now = 1700000000000;
    final gate = DeviceSyncApplyGate(nowMs: () => now);
    DeviceSyncEvent at(int ts, String value) => DeviceSyncEvent(
          kind: DeviceSyncKind.settingSet,
          key: 'theme',
          tsMs: ts,
          payload: {'v': value},
        );

    final first = at(now - 2000, 'dark');
    final second = at(now - 1000, 'light');
    // Both admitted before either write runs — the chain is per slot, so the
    // second queues behind the first and the guard has already seen both.
    expect(
      gate.offer(first, () => () async => throw StateError('disk full')),
      isTrue,
    );
    expect(
      gate.offer(second, () => () async => throw StateError('disk full')),
      isTrue,
    );
    await gate.settle();

    expect(
      gate.failedApplies,
      2,
      reason: 'a swallowed write error is a merge that reports success',
    );

    // Neither landed, so BOTH must still be offerable.
    var appliedFirst = 0;
    expect(
      gate.offer(first, () => () async => appliedFirst++),
      isTrue,
      reason:
          'the slot remembers an event that never reached the disk, and the '
          'only way past it is something newer — this one is lost for good',
    );
    await gate.settle();
    expect(appliedFirst, 1, reason: 'the retry must actually run');
  });

  test('a newer event that succeeded is not undone by an older failure',
      () async {
    // The rollback must not hand the slot back to an event that already lost:
    // if something newer was admitted while the failing one was queued, the
    // watermark belongs to the newer one.
    const now = 1700000000000;
    final gate = DeviceSyncApplyGate(nowMs: () => now);
    DeviceSyncEvent at(int ts, String value) => DeviceSyncEvent(
          kind: DeviceSyncKind.settingSet,
          key: 'theme',
          tsMs: ts,
          payload: {'v': value},
        );

    gate.offer(at(now - 2000, 'old'), () => () async {
      throw StateError('the write failed');
    });
    gate.offer(at(now - 1000, 'new'), () => () async {});
    await gate.settle();

    expect(
      gate.offer(at(now - 2000, 'old'), () => () async {}),
      isFalse,
      reason: 'the older event lost to a newer one that did land',
    );
  });

  test('a missing attachment leaves its event retryable without a failed write',
      () async {
    const now = 1700000000000;
    final gate = DeviceSyncApplyGate(nowMs: () => now);
    final older = ev(DeviceSyncKind.stickerPack, 'pack', now - 2000);
    final newer = ev(DeviceSyncKind.stickerPack, 'pack', now - 1000);

    expect(
      gate.offer(older, () => () async {
        throw const DeviceSyncApplyDeferred();
      }),
      isTrue,
    );
    await gate.settle();
    expect(gate.failedApplies, 0);

    var applied = 0;
    expect(gate.offer(older, () => () async => applied++), isTrue);
    await gate.settle();
    expect(applied, 1, reason: 'the same event can apply when its blob arrives');

    expect(gate.offer(newer, () => () async => applied++), isTrue);
    await gate.settle();
    expect(gate.offer(older, () => () async => applied++), isFalse);
    expect(applied, 2, reason: 'a late retry cannot overwrite the newer pack');
  });

  test('one key applies serially, different keys apply in parallel — deciding '
      'an order and then starting the work concurrently decides nothing '
      '(XV-12)', () async {
    const now = 1700000000000;
    final gate = DeviceSyncApplyGate(nowMs: () => now);
    final started = <String>[];
    final finished = <String>[];
    // An explicit valve per apply. The window a same-key race needs must be
    // HELD open by the test, never hoped for from the scheduler.
    final release = {
      for (final tag in ['a1', 'a2', 'b1']) tag: Completer<void>(),
    };

    bool offer(String key, String tag, int ts) => gate.offer(
          DeviceSyncEvent(
            kind: DeviceSyncKind.settingSet,
            key: key,
            tsMs: ts,
            payload: {'v': tag},
          ),
          () => () async {
            started.add(tag);
            await release[tag]!.future;
            finished.add(tag);
          },
        );

    // Two events on the SAME slot back to back — how a catch-up burst or a
    // re-drive arrives on the incoming stream. Both beat the newest-wins
    // guard, so both are admitted; only one may be in flight.
    expect(offer('theme', 'a1', now), isTrue);
    expect(offer('theme', 'a2', now + 1), isTrue);
    await _pump();
    expect(started, ['a1'],
        reason: 'the second apply of a key waits for the first to finish');

    // A DIFFERENT key must not wait behind it: the queue is keyed, not a
    // global serializer that would stall a whole catch-up on one slow write.
    expect(offer('locale', 'b1', now), isTrue);
    await _pump();
    expect(started, ['a1', 'b1']);
    expect(finished, isEmpty);

    // Releasing the first lets the second in — in the order they were admitted,
    // which is the order the newest-wins guard ranked them.
    release['a1']!.complete();
    await _pump();
    expect(started, ['a1', 'b1', 'a2']);
    expect(finished, ['a1']);

    release['a2']!.complete();
    release['b1']!.complete();
    await _pump();
    expect(finished, containsAll(<String>['a1', 'a2', 'b1']));
    expect(gate.pendingSlots, 0,
        reason: 'a drained slot must not stay in the chain map');
  });

  test('equal timestamps break ties deterministically on payload', () {
    final x = ev(DeviceSyncKind.settingSet, 'k', 7, {'v': 'aaa'});
    final y = ev(DeviceSyncKind.settingSet, 'k', 7, {'v': 'zzz'});
    final w1 = foldDeviceSync([x, y])[(DeviceSyncKind.settingSet, 'k')]!;
    final w2 = foldDeviceSync([y, x])[(DeviceSyncKind.settingSet, 'k')]!;
    expect(w1.payload, w2.payload, reason: 'devices must agree on the winner');
    expect(w1.payload['v'], 'zzz');
  });
  test('a pin set here is not overwritten by an older one arriving from a '
      'sibling afterwards', () async {
    // The stand, under a mixed load: A pinned one message at :23, B another
    // at :27. The gate only heard of events from the device group, so B's own
    // pin never took its slot, and A's older pin, arriving at B after it,
    // was written over it. The fold named B's the winner; B showed A's.
    const now = 1000000;
    final gate = DeviceSyncApplyGate(nowMs: () => now);
    var shown = '';
    void handle(DeviceSyncEvent e) => gate.offer(
      e,
      () => () async => shown = e.payload['v'] as String,
    );
    // What the bridge does with this device's own post.
    void posted(DeviceSyncEvent e) {
      if (deviceSyncOwnEventRidesGate(e.kind)) handle(e);
    }

    // B pins locally (state written, then posted)...
    shown = 'mine';
    posted(ev(DeviceSyncKind.msgPin, 'peer', now - 3000, {'v': 'mine'}));
    await _pump();
    // ...and A's older pin arrives afterwards.
    handle(ev(DeviceSyncKind.msgPin, 'peer', now - 7000, {'v': 'theirs'}));
    await _pump();
    expect(shown, 'mine', reason: 'an older sibling pin overwrote a newer one');

    // A sibling's pin that slipped in between the local write and its post
    // loses to the post, which writes the local value back.
    handle(ev(DeviceSyncKind.msgPin, 'peer2', now - 9000, {'v': 'theirs'}));
    await _pump();
    posted(ev(DeviceSyncKind.msgPin, 'peer2', now - 2000, {'v': 'mine2'}));
    await _pump();
    expect(shown, 'mine2');
  });

  test('every one-value-per-key kind rides the gate on this device too', () {
    for (final k in [
      DeviceSyncKind.contactUp,
      DeviceSyncKind.settingSet,
      DeviceSyncKind.groupPref,
      DeviceSyncKind.groupNotify,
      DeviceSyncKind.msgPin,
    ]) {
      expect(deviceSyncOwnEventRidesGate(k), isTrue, reason: k.name);
    }
    // A command run on the device that issued it would serve its own ask.
    expect(deviceSyncOwnEventRidesGate(DeviceSyncKind.historyAsk), isFalse);
    expect(deviceSyncOwnEventRidesGate(DeviceSyncKind.msgMirror), isFalse);
  });
}

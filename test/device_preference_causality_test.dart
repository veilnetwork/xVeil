import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/domain/device_preference_causality.dart';
import 'package:xveil/domain/device_sync.dart';
import 'package:xveil/domain/group_message.dart';

import 'support/clock_stand_cases.dart';

void main() {
  final group = 'ab' * 32;
  final base = DateTime.utc(2026, 12, 9).millisecondsSinceEpoch;

  // Pure fold fixture: the surrounding journal admission is assumed to have
  // accepted these ordinary signed rows. This is not a signature verifier.
  AdmittedDevicePreferenceRevision row({
    String key = 'show_reactions',
    String value = '1',
    String author = 'a',
    int seq = 1,
    int? date,
    String? groupId,
    List<String> parents = const [],
  }) {
    final change = DevicePreferenceChange(
      key: key,
      value: value,
      parents: parents,
      displayDateMs: date ?? base,
    );
    final message = GroupMessage(
      groupId: NodeId.fromHex(groupId ?? group),
      author: NodeId.fromHex(author * 64),
      seq: seq,
      prevHash: '',
      body: change.toBody(),
      policyVersion: 1,
      createdAtMs: date ?? base,
      signature: Uint8List(64),
    );
    return AdmittedDevicePreferenceRevision.fromAdmittedRow(message)!;
  }

  DevicePreferenceCausalState fold(
    Iterable<AdmittedDevicePreferenceRevision> rows,
  ) => DevicePreferenceCausalFold.fold('show_reactions', rows, groupId: group);

  for (final offset in clockStandOffsets) {
    test(
      'an observed preference change wins across $offset seconds of skew',
      () {
        final before = row(author: 'b');
        final after = row(
          author: 'a',
          value: '0',
          date: base + offset * 1000,
          parents: [before.id],
        );
        for (final records in [
          [before, after],
          [after, before],
        ]) {
          final state = fold(records);
          expect(state.isComplete, isTrue);
          expect(state.winner?.id, after.id);
          expect(state.winner?.change.displayDateMs, base + offset * 1000);
          expect(state.nextParents, [after.id]);
        }
      },
    );
  }

  test('concurrent edits converge; an observed conflict can be resolved', () {
    final initial = row();
    final first = row(author: 'b', seq: 2, value: '0', parents: [initial.id]);
    final second = row(author: 'c', seq: 9, value: '1', parents: [initial.id]);
    final left = fold([initial, second, first]);
    final right = fold([first, second, initial, initial]);
    expect(left.winner?.id, second.id);
    expect(right.winner?.id, left.winner?.id);
    expect(left.nextParents, unorderedEquals([first.id, second.id]));
    expect(left.migrationOrder?.map((r) => r.id), [
      initial.id,
      first.id,
      second.id,
    ]);
    expect(right.nextParents, left.nextParents);
    final resolution = row(
      author: 'a',
      seq: 3,
      value: '0',
      parents: left.nextParents!,
    );
    expect(
      fold([resolution, initial, second, first]).winner?.id,
      resolution.id,
    );
  });

  test(
    'a missing parent is deferred rather than treated as an observed change',
    () {
      final initial = row();
      final next = row(author: 'b', value: '0', parents: [initial.id]);
      final incomplete = fold([next]);
      expect(incomplete.winner, isNull);
      expect(incomplete.pendingCount, 1);
      expect(incomplete.nextParents, isNull);
      expect(incomplete.migrationOrder, isNull);
      final complete = fold([next, initial]);
      expect(complete.winner?.id, next.id);
      expect(complete.pendingCount, 0);
    },
  );

  test(
    'parents from a different identity or preference do not establish causality',
    () {
      final other = row(groupId: 'cd' * 32);
      final locale = row(key: 'locale', value: 'en');
      final next = row(author: 'b', value: '0', parents: [other.id, locale.id]);
      final result = fold([other, locale, next]);
      expect(result.winner, isNull);
      expect(result.pendingCount, 1);
      expect(result.isComplete, isFalse);
    },
  );

  test(
    'known state remains available while another branch awaits evidence',
    () {
      final initial = row();
      final parent = row(author: 'b', value: '0', parents: [initial.id]);
      final next = row(author: 'c', parents: [parent.id]);
      final partial = fold([initial, next]);
      expect(partial.winner?.id, initial.id);
      expect(partial.nextParents, isNull);
      expect(fold([initial, next, parent]).winner?.id, next.id);
    },
  );

  test('oversized history is not truncated to an arrival-dependent winner', () {
    final records = [
      for (var i = 0; i <= DevicePreferenceCausalFold.maxRecordsPerSetting; i++)
        row(seq: i),
    ];
    for (final order in [records, records.reversed]) {
      final state = fold(order);
      expect(state.overLimit, isTrue);
      expect(state.winner, isNull);
      expect(state.nextParents, isNull);
    }
  });

  test('checkpoint proposal preserves concurrent tips and requires ancestry', () {
    final root = row();
    final left = row(author: 'b', value: '0', parents: [root.id]);
    final right = row(author: 'c', parents: [root.id]);
    DevicePreferenceCheckpointProposal? propose(
      List<AdmittedDevicePreferenceRevision> rows,
    ) => DevicePreferenceCheckpointProposal.fromState(
      fold(rows),
      groupId: group,
      controlContext: 'd' * 64,
    );
    final complete = propose([left, root, right])!;
    expect(complete.winnerId, right.id);
    expect(complete.frontier.toSet(), {left.id, right.id});
    expect(
      propose([right, left, root])!.canonicalBytes(),
      complete.canonicalBytes(),
    );
    expect(propose([left, right]), isNull);
    expect(propose([]), isNull);
  });

  test('checkpoint receipts use admitted authors and exact logical state', () {
    final initial = row();
    final state = fold([initial]);
    final proof = DevicePreferenceCheckpointProposal.fromState(
      state,
      groupId: group,
      controlContext: 'd' * 64,
    )!.withSignature(Uint8List.fromList(List.filled(64, 1)));
    final same = proof.withSignature(Uint8List.fromList(List.filled(64, 2)));
    expect(same.receiptId, proof.receiptId);
    final ack = DevicePreferenceCheckpointAck.forProposal(proof);
    expect(
      DevicePreferenceCheckpointAck.fromBody(ack.toBody())?.matches(same),
      isTrue,
    );
    expect(DeviceSyncEvent.fromBody(ack.toBody()), isNull);
    final encoded = jsonDecode(ack.toBody()) as Map;
    expect(
      DevicePreferenceCheckpointAck.fromBody(
        jsonEncode({...encoded, 'author': 'b' * 64}),
      ),
      isNull,
    );
    final later = row(author: 'b', value: '0', parents: [initial.id]);
    final different = DevicePreferenceCheckpointProposal.fromState(
      fold([initial, later]),
      groupId: group,
      controlContext: 'd' * 64,
    )!;
    expect(ack.matches(different), isFalse);

    GroupMessage receipt(
      String author, {
      String? groupId,
      String? body,
      int seq = 1,
    }) => GroupMessage(
      groupId: NodeId.fromHex(groupId ?? group),
      author: NodeId.fromHex(author * 64),
      seq: seq,
      prevHash: '',
      body: body ?? ack.toBody(),
      policyVersion: 1,
      createdAtMs: base,
      signature: Uint8List(64),
    );
    final required = ['a' * 64, 'b' * 64];
    DevicePreferenceCheckpointReceipts receipts(List<GroupMessage> rows) =>
        DevicePreferenceCheckpointReceipts.fromAdmittedRows(
          proposal: proof,
          requiredMembers: required,
          admitted: rows,
        );
    final one = receipts([
      receipt('a'),
      receipt('a'),
      receipt('c'),
      receipt('b', groupId: 'ee' * 32),
      receipt(
        'b',
        body: DevicePreferenceCheckpointAck.forProposal(different).toBody(),
      ),
    ]);
    expect(one.acknowledgedMembers, {required.first});
    expect(one.missingMembers, {required.last});
    expect(one.isComplete, isFalse);
    expect(receipts([receipt('a'), receipt('b')]).isComplete, isTrue);

    final seal = DevicePreferenceCheckpointAck.forProposal(
      proof,
      sealsWrites: true,
    );
    String queued(String value, {String? checkpoint}) => DevicePreferenceChange(
      key: proof.key,
      value: value,
      parents: const [],
      displayDateMs: base,
      afterCheckpoint: checkpoint ?? proof.receiptId,
    ).toBody();
    expect(
      DevicePreferenceCheckpointAck.fromBody(seal.toBody())?.sealsWrites,
      isTrue,
    );
    final change = receipt('a', seq: 3, body: queued('0'));
    expect(AdmittedDevicePreferenceRevision.fromAdmittedRow(change), isNull);
    final prepared = receipts([
      receipt('a', seq: 2, body: seal.toBody()),
      receipt('b'),
      receipt('b', seq: 4, body: queued('0')),
      receipt('a', seq: 1, body: queued('1')),
      receipt('a', seq: 4, body: queued('1', checkpoint: different.receiptId)),
      receipt('a', seq: 5, body: queued('1'), groupId: 'ee' * 32),
      change,
    ]);
    expect(prepared.isComplete, isTrue);
    expect(prepared.allWritersSealed, isFalse);
    expect(prepared.sealedMembers, {required.first});
    expect(prepared.queuedEdits.keys, [required.first]);
    expect(prepared.queuedEdits[required.first]?.change.value, '0');
    expect(prepared.queuedEdits[required.first]?.seq, 3);
  });

  test('stored checkpoint codec preserves its canonical owner evidence', () {
    final root = row();
    final left = row(author: 'b', value: '0', parents: [root.id]);
    final right = row(author: 'c', parents: [root.id]);
    final proof = DevicePreferenceCheckpointProposal.fromState(
      fold([root, left, right]),
      groupId: group,
      controlContext: 'd' * 64,
    )!.withSignature(Uint8List.fromList(List.filled(64, 1)));
    final encoded = proof.toBody();
    final decoded = DevicePreferenceCheckpointProposal.fromBody(encoded)!;
    expect(decoded.canonicalBytes(), proof.canonicalBytes());
    expect(decoded.signature, proof.signature);
    expect(decoded.toBody(), encoded);
    expect(DeviceSyncEvent.fromBody(encoded), isNull);
    expect(DevicePreferenceChange.fromBody(encoded), isNull);
    final data = jsonDecode(encoded) as Map;
    final payload = data['p'] as Map;
    for (final changed in [
      {
        ...payload,
        'frontier': [proof.winnerId, proof.winnerId],
      },
      {...payload, 'frontier': []},
      {...payload, 'winner': 'e' * 64},
      {...payload, 'signature': ''},
    ]) {
      expect(
        DevicePreferenceCheckpointProposal.fromBody(
          jsonEncode({...data, 'p': changed}),
        ),
        isNull,
      );
    }
    expect(
      DevicePreferenceCheckpointProposal.fromBody(
        jsonEncode({...data, 'id': 'signature_policy'}),
      ),
      isNull,
    );
  });

  test(
    'the codec allows presentation preferences only and no free version number',
    () {
      final change = DevicePreferenceChange(
        key: 'locale',
        value: 'ru',
        displayDateMs: base,
        parents: ['a' * 64],
      );
      final encoded = change.toBody();
      expect(DevicePreferenceChange.fromBody(encoded)?.value, 'ru');
      expect(
        DeviceSyncEvent.fromBody(encoded),
        isNull,
        reason: 'existing legacy vocabulary does not apply a new kind',
      );
      final data = jsonDecode(encoded) as Map;
      expect(
        DevicePreferenceChange.fromBody(jsonEncode({...data, 'revision': 100})),
        isNull,
      );
      for (final key in [
        'signature_policy',
        'nickname:claimed',
        'permissions',
      ]) {
        expect(
          DevicePreferenceChange.fromBody(jsonEncode({...data, 'id': key})),
          isNull,
        );
      }
      expect(
        () => DevicePreferenceChange(
          key: 'locale',
          value: 'en',
          displayDateMs: base,
          parents: List.filled(2, 'a' * 64),
        ),
        throwsFormatException,
      );
    },
  );
}

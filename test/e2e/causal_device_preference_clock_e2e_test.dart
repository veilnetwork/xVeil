@Timeout(Duration(minutes: 8))
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/crypto/blake3.dart';
import 'package:xveil/domain/device_preference_causality.dart';
import 'package:xveil/domain/device_sync.dart';
import 'package:xveil/domain/group_message.dart';
import 'package:xveil/state/group_service.dart';
import 'package:xveil/state/reactions_visibility_controller.dart';

import '../support/clock_stand_cases.dart';
import 'device_fixture.dart';
import 'e2e_env.dart';

void main() {
  final gate = E2eGate.read();

  test(
    'signed preferences converge over Veil after a device journal handoff',
    () async {
      var offset = Duration.zero;
      final fleet = await E2eFleet.start(
        gate: gate,
        labels: const ['A', 'B'],
        causalDeviceGroups: true,
        wallClocks: {'B': () => DateTime.now().add(offset)},
      );
      addTearDown(fleet.dispose);
      await fleet.linkDevice(master: fleet.a, target: fleet.b);
      final a = fleet.a.groups!;
      final b = fleet.b.groups!;
      final legacy = NodeId.fromHex((await a.deviceGroupIdHex())!);
      expect(a.selfId, b.selfId);
      for (final (service, locale) in [(a, 'en'), (b, 'es')]) {
        expect(
          await service.postDeviceEvent(
            DeviceSyncEvent(
              kind: DeviceSyncKind.settingSet,
              key: 'locale',
              tsMs: DateTime.now().millisecondsSinceEpoch,
              payload: {'v': locale},
            ),
          ),
          isTrue,
        );
      }
      Future<Set<String>> publishedLocales() async => {
        for (final row in await a.messagesOf(legacy))
          if (DeviceSyncEvent.fromBody(row.body) case final event?)
            if (event.kind == DeviceSyncKind.settingSet &&
                event.key == 'locale')
              if (event.payload['v'] case final String locale) locale,
      };
      await waitUntil(
        () async => (await publishedLocales()).containsAll(['en', 'es']),
        what: 'the master receives both legacy locale choices',
      );

      Future<void> sealHandoff(
        NodeId source,
        SovereignGroupSigner sovereign,
      ) async {
        for (final key in DevicePreferenceChange.presentationKeys) {
          final proof = (await a.appendDraftDevicePreferenceCheckpoint(
            key,
            sovereign,
          ))!;
          expect(await a.broadcast(source), greaterThan(0));
          await waitUntil(
            () async =>
                (await b.readDraftDevicePreferenceCheckpoint(key))?.receiptId ==
                proof.receiptId,
            what: 'B receives A’s signed checkpoint for $key',
          );
          final receipts = (await a.readDraftDevicePreferenceCheckpointReceipts(
            key,
          ))!;
          final bundle = (await a.load(source))!;
          expect(
            receipts.requiredMembers,
            contains(a.selfId.hex),
            reason:
                'Master writer must be able to seal the checkpoint '
                '(same authority ID: ${a.selfId == bundle.manifest.owner})',
          );
          expect(
            await a.appendDraftDevicePreferenceCheckpointAck(
              key,
              sealCausalDeviceGroup: true,
            ),
            isTrue,
          );
          expect(
            await b.appendDraftDevicePreferenceCheckpointAck(
              key,
              sealCausalDeviceGroup: true,
            ),
            isTrue,
          );
        }
        expect(await b.broadcast(source), greaterThan(0));
        for (final key in DevicePreferenceChange.presentationKeys) {
          await waitUntil(
            () async =>
                (await a.readDraftDevicePreferenceCheckpointReceipts(
                  key,
                ))?.allWritersSupportCausalDeviceGroup ==
                true,
            what: 'A durably receives B’s compatibility seal for $key',
            describe: () async {
              final one = await a.readDraftDevicePreferenceCheckpointReceipts(
                key,
              );
              final two = await b.readDraftDevicePreferenceCheckpointReceipts(
                key,
              );
              final raw = (await a.load(source))!.messages;
              final visible = await a.messagesOf(source);
              int seals(Iterable<GroupMessage> rows) => rows.where((row) {
                final ack = DevicePreferenceCheckpointAck.fromAdmittedRow(row);
                return ack?.key == key && ack?.sealsCausalDeviceGroup == true;
              }).length;
              return 'A count=${one?.causalSealSequences.length}/${one?.requiredMembers.length} '
                  'B count=${two?.causalSealSequences.length}/${two?.requiredMembers.length} '
                  'same proof=${one?.proposal.receiptId == two?.proposal.receiptId} '
                  'A seals raw=${seals(raw)} admitted=${seals(visible)}';
            },
            timeout: const Duration(seconds: 30),
          );
        }
      }

      final sovereign = await a.openLocalSovereign(fleet.a.identity.phrase);
      final NodeId candidate;
      try {
        expect(
          await a.seedDraftCausalPresentation(
            sovereign,
            localDefaults: {'locale': '', 'show_reactions': '1'},
          ),
          isTrue,
        );
        expect(await a.compactStateLogs(legacy), isNotNull);
        expect(await publishedLocales(), containsAll(['en', 'es']));
        await sealHandoff(legacy, sovereign);
        candidate = (await a.prepareDraftCausalDeviceGroup(sovereign))!;
        expect(
          (await a.load(candidate))!.manifest.ownerPreferenceDevice,
          fleet.a.deviceNodeId,
        );
      } finally {
        sovereign.close();
      }

      offset = const Duration(days: -3650);
      expect(
        await b.appendDraftDevicePreferenceRevision('locale', 'fr'),
        isTrue,
      );
      final queued = (await b.readDraftDevicePreferenceCheckpointReceipts(
        'locale',
      ))!.queuedEdits[fleet.b.deviceNodeId.hex]!.change;
      expect(await a.adoptDeviceGroup(candidate), isTrue);
      expect(await b.deviceGroupIdHex(), legacy.hex);
      final late = DeviceSyncEvent(
        kind: DeviceSyncKind.msgPin,
        key: a.selfId.hex,
        tsMs: DateTime.now().add(offset).millisecondsSinceEpoch,
        payload: {'v': '1'},
      );
      final arrived = a.deviceIncoming.firstWhere(
        (row) => row.body == late.toBody(),
      );
      expect(await b.postDeviceEvent(late), isTrue);
      final inherited = await arrived.timeout(const Duration(seconds: 20));
      expect(inherited.groupId, legacy);
      expect(NodeId(blake3Hash(inherited.authorPubKey)), fleet.b.deviceNodeId);
      expect(
        (await a.deviceSyncState())[(late.kind, late.key)]?.toBody(),
        late.toBody(),
      );
      final unsent = DeviceSyncEvent(
        kind: DeviceSyncKind.msgPin,
        key: fleet.b.deviceNodeId.hex,
        tsMs: late.tsMs,
        payload: {'v': '2'},
      );
      expect(
        await b.postMessage(legacy, unsent.toBody(), broadcast: false),
        isTrue,
      );
      expect((await a.deviceSyncState())[(unsent.kind, unsent.key)], isNull);
      offset = Duration.zero;

      expect(await a.broadcast(candidate, reseed: true), greaterThan(0));
      await waitUntil(
        () async => await b.deviceGroupIdHex() == candidate.hex,
        what:
            'B adopts the signed successor that matches its own durable seals',
      );
      expect(
        (await b.deviceSyncState())[(late.kind, late.key)]?.toBody(),
        late.toBody(),
      );
      expect(
        (await a.deviceSyncRecords()).any(
          (record) =>
              record.event.toBody() == late.toBody() &&
              record.author == inherited.author,
        ),
        isTrue,
      );
      expect(await a.pullFromMyDevices(), greaterThan(0));
      await waitUntil(
        () async =>
            (await a.deviceSyncState())[(unsent.kind, unsent.key)]?.toBody() ==
            unsent.toBody(),
        what: 'the new journal pulls an unsent change from its predecessor',
      );
      await waitUntil(() async {
        final winner = (await a.devicePreferenceCausalState('locale')).winner;
        return winner?.change.value == 'fr' &&
            winner?.change.displayDateMs == queued.displayDateMs;
      }, what: 'A receives the replayed choice B made before adoption');

      var value =
          (await a.causalPresentationSettings())!.values['show_reactions'] ==
          '1';
      for (final seconds in clockStandOffsets) {
        offset = Duration(seconds: seconds);
        for (final (writer, reader) in [
          (fleet.a, fleet.b),
          (fleet.b, fleet.a),
        ]) {
          value = !value;
          final writerId = identical(writer, fleet.a)
              ? a.selfId
              : fleet.b.deviceNodeId;
          final previous = (await writer.groups!.devicePreferenceCausalState(
            'show_reactions',
          )).winner!.id;
          await writer.container
              .read(showReactionsProvider.notifier)
              .set(value);
          final authored = await waitFor<AdmittedDevicePreferenceRevision>(
            () async {
              final row = (await writer.groups!.devicePreferenceCausalState(
                'show_reactions',
              )).winner;
              return row?.id != previous &&
                      row?.author == writerId.hex &&
                      row?.change.value == (value ? '1' : '0')
                  ? row
                  : null;
            },
            what:
                '${writer.label} durably signs its setting at offset $seconds',
          );
          await waitUntil(
            () async {
              final observed =
                  (await reader.groups!.devicePreferenceCausalState(
                    'show_reactions',
                  )).winner;
              return observed?.id == authored.id &&
                  reader.container.read(showReactionsProvider) == value;
            },
            what:
                '${reader.label} receives and applies ${writer.label}’s signed setting at offset $seconds',
          );
        }
        E2eLog.line('CAUSAL_PREFERENCE_OFFSET_PASS seconds=$seconds');
      }
      offset = Duration.zero;
      final compactor = await a.openLocalSovereign(fleet.a.identity.phrase);
      final NodeId next;
      try {
        await sealHandoff(candidate, compactor);
        next = (await a.prepareDraftCausalDeviceGroup(compactor))!;
      } finally {
        compactor.close();
      }
      expect(await a.adoptDeviceGroup(next), isTrue);
      expect(await a.broadcast(next, reseed: true), greaterThan(0));
      await waitUntil(
        () async => await b.deviceGroupIdHex() == next.hex,
        what: 'B adopts the second signed successor',
      );
      final ancient = DeviceSyncEvent(
        kind: DeviceSyncKind.msgPin,
        key: fleet.a.deviceNodeId.hex,
        tsMs: late.tsMs,
        payload: {'v': '3'},
      );
      // Simulate an offline copy resuming with a signed edit to the oldest
      // journal. The two newer snapshots cannot supply this row.
      expect(
        await b.postMessage(legacy, ancient.toBody(), broadcast: false),
        isTrue,
      );
      expect((await a.deviceSyncState())[(ancient.kind, ancient.key)], isNull);
      final recovered = a.deviceIncoming.firstWhere(
        (row) => row.body == ancient.toBody(),
      );
      expect(await a.pullFromMyDevices(), greaterThan(0));
      final original = await recovered.timeout(const Duration(seconds: 25));
      expect(original.groupId, legacy);
      expect(NodeId(blake3Hash(original.authorPubKey)), fleet.b.deviceNodeId);

      await fleet.a.restart();
      expect(await fleet.a.groups!.deviceGroupIdHex(), next.hex);
      expect(
        (await fleet.a.groups!.deviceSyncState())[(late.kind, late.key)]
            ?.toBody(),
        late.toBody(),
      );
      final restarted = fleet.a.groups!;
      expect(
        (await restarted.deviceSyncState())[(ancient.kind, ancient.key)]
            ?.toBody(),
        ancient.toBody(),
      );
      final recipients = <NodeId>[];
      Future<void> recordBroadcast(
        NodeId recipient,
        NodeId group,
        String body,
      ) async {
        recipients.add(recipient);
      }

      expect(
        await restarted.broadcast(legacy, sendOverride: recordBroadcast),
        1,
      );
      expect(recipients, [fleet.b.deviceNodeId]);
      recipients.clear();
      final owner = await restarted.openLocalSovereign(fleet.a.identity.phrase);
      try {
        expect(
          await restarted.revokeDevice(fleet.b.deviceNodeId, sovereign: owner),
          isTrue,
        );
        expect(
          await restarted.linkDevice(fleet.b.deviceNodeId, sovereign: owner),
          isTrue,
        );
      } finally {
        owner.close();
      }
      for (final retired in [candidate, legacy]) {
        expect(
          await restarted.handleGroupSyncRequest(fleet.b.deviceNodeId, {
            'sreq': 1,
            'gid': retired.hex,
            'dv': fleet.b.deviceNodeId.hex,
          }),
          isFalse,
          reason:
              'Linking the device again does not restore its previous access',
        );
        expect(
          await restarted.broadcast(retired, sendOverride: recordBroadcast),
          0,
        );
        expect(
          await restarted.broadcastDelta(
            retired,
            messages: (await restarted.load(
              retired,
            ))!.messages.take(1).toList(),
          ),
          0,
        );
      }
      expect(recipients, isEmpty);
      expect(
        (await restarted.deviceSyncState())[(ancient.kind, ancient.key)],
        isNull,
      );
      E2eLog.line('CAUSAL_PREDECESSOR_LATE_ROW_PASS');
    },
    skip: gate.skip,
  );
}

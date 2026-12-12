@Timeout(Duration(minutes: 8))
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/domain/device_preference_causality.dart';
import 'package:xveil/domain/device_sync.dart';
import 'package:xveil/domain/group_message.dart';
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
        for (final key in DevicePreferenceChange.presentationKeys) {
          final proof = (await a.appendDraftDevicePreferenceCheckpoint(
            key,
            sovereign,
          ))!;
          expect(await a.broadcast(legacy), greaterThan(0));
          await waitUntil(
            () async =>
                (await b.readDraftDevicePreferenceCheckpoint(key))?.receiptId ==
                proof.receiptId,
            what: 'B receives A’s signed checkpoint for $key',
          );
          final receipts = (await a.readDraftDevicePreferenceCheckpointReceipts(
            key,
          ))!;
          final bundle = (await a.load(legacy))!;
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
        expect(await b.broadcast(legacy), greaterThan(0));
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
              final raw = (await a.load(legacy))!.messages;
              final visible = await a.messagesOf(legacy);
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
      offset = Duration.zero;

      expect(await a.adoptDeviceGroup(candidate), isTrue);
      final token = (await a.createDeviceLinkToken(
        fleet.a.stack.myInvite,
        sourceDevice: (await fleet.a.deviceLinkInvite()).nodeId,
      ))!;
      expect(
        await b.prepareDeviceAdoption(
          token,
          myDevice: (await fleet.b.deviceLinkInvite()).nodeId,
        ),
        isTrue,
      );
      expect(await a.broadcast(candidate, reseed: true), greaterThan(0));
      await waitUntil(
        () async => await b.deviceGroupIdHex() == candidate.hex,
        what:
            'B adopts the authenticated v4 snapshot over the native transport',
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
    },
    skip: gate.skip,
  );
}

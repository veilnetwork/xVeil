export '../domain/contact_preferences.dart' show contactPrefsPayload;
import '../domain/contact_preferences.dart';
import 'contact_preferences_sync.dart';
import '../domain/profile_avatar.dart';
// Multi-device bridge, brick 4 (doc/MULTIDEVICE-DESIGN.md): contacts, app
// settings and the call journal ride the device group the same way brick 3
// mirrors 1:1 messages. EMIT taps fire only on LOCAL changes (each apply path
// writes below its tap), so nothing a device applies ever echoes back; APPLY
// consumes the same [GroupService.deviceIncoming] stream as the msgMirror
// bridge (which lives with the service itself in group_service_providers.dart).
//
// Events can arrive in any order (catch-up snapshots, re-drives), so applies
// are gated by a newest-wins timestamp per (kind, key) — the in-RAM twin of
// foldDeviceSync's LWW rule; storage-level idempotence backstops a restart.

import 'dart:async';
import 'dart:ui' show Locale;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../core/log.dart';
import '../core/async_tasks.dart';
import '../core/ids.dart';
import '../data/node/publication_time.dart';
import '../data/veil_stack.dart';
import '../domain/call_log.dart';
import '../domain/chat.dart'
    show ContactStatus, NotificationMuteMode, SignaturePolicy;
import '../domain/device_history_ask.dart';
import '../domain/device_preference_causality.dart';
import '../domain/device_sync.dart';
import '../domain/clear_policy.dart';
import '../domain/disappearing_messages.dart' show DisappearingSetting;
import 'call_log.dart';
import 'application_clock_provider.dart';
import 'call_log_sync.dart';
import 'contact_decision_sync.dart';
import 'device_history_backfill.dart'
    show
        historyAskToServe,
        kHistoryReplayBacklogRoom,
        prepareDeviceMirror,
        replayHistoryForAsk;
import 'device_settings_sync.dart';
import 'device_delegation_health.dart';
import 'device_sync_appliers.dart';
import 'device_sync_deferred_replay.dart';
import 'providers.dart'
    show
        deniableBootProvider,
        prefsProvider,
        realStackProvider,
        storageProvider;
import 'group_service_providers.dart';
import 'locale_controller.dart';
import 'messaging.dart';
import 'nickname_controller.dart';
import 'reactions_visibility_controller.dart';
import 'signature_policy_controller.dart';
import 'sticker_device_sync.dart';
import 'sticker_store.dart';

/// Bound history production by the durable backlog of its current recipients.
/// Re-resolve after each wait: a master announcement or revoke can change which
/// queue this replay fills. A disconnected sibling must not stall it forever.
Future<void> awaitDeviceHistoryRoom({
  required GroupService service,
  required int Function(NodeId peer) pendingFramesFor,
  required bool Function() cancelled,
  Duration Function()? elapsed,
}) async {
  final stopwatch = Stopwatch()..start();
  final now = elapsed ?? (() => stopwatch.elapsed);
  final deadline = now() + const Duration(minutes: 2);
  while (!cancelled() && now() < deadline) {
    // Registry identity slots are not Outbox keys after a master announces
    // its device address. Use the same current targets as the delta sender.
    final devices = await service.addressableOwnDevices();
    if (cancelled() || now() >= deadline) return;
    var worst = 0;
    for (final device in devices) {
      final pending = pendingFramesFor(device);
      if (pending > worst) worst = pending;
    }
    if (worst < kHistoryReplayBacklogRoom) return;
    final remaining = deadline - now();
    if (remaining <= Duration.zero) return;
    const interval = Duration(milliseconds: 500);
    await Future<void>.delayed(remaining < interval ? remaining : interval);
  }
}

/// Wires the brick-4 sync kinds. Eagerly watched from the app scope (next to
/// [groupServiceProvider]); rebuilds with the service on identity switch.
/// The preference fields a contact record puts on the device-sync wire.
///
/// Named rather than inline so both halves of the round trip can be checked in
/// one place: a field added to `Contact` and forgotten here does not sync, and
/// nothing about the running app says so. That is how the retention policy came
/// to be missing from it — four fields the interface makes a promise about,
/// travelling nowhere.
///
/// Relationship status and the per-device P2P override are deliberately absent:
/// they ride their own key namespace, or are local by design.

/// The retention policy carried by [contactPrefsPayload], or null when the
/// event came from a build that did not carry one — or carried one this
/// device will not believe.
///
/// Absent, not null: treating silence as "the window is off" would let an old
/// build's alias edit switch off a window a new one had set. The presence of
/// the stamp is what makes it an answer.
///
/// The believing is [DisappearingSetting.fromMirrorJson]'s, and it is the
/// same set of rules the direct wire applies. This used to take the payload's
/// numbers verbatim (report14 X14-M5).
DisappearingSetting? disappearingFromPayload(Map<String, Object?> payload) =>
    DisappearingSetting.fromMirrorJson(payload);

/// Enough of a device id to correlate two log lines without printing the whole
/// thing into a file a person may share.
String _short(String hex) => hex.length <= 8 ? hex : hex.substring(0, 8);

final deviceSyncBridgeProvider = Provider<void>((ref) {
  final svc = ref.watch(groupServiceProvider);
  if (svc == null) return;
  final messaging = ref.read(messagingServiceProvider);
  final wallClock = ref.watch(applicationWallClockProvider) ?? DateTime.now;
  int nowMs() => wallClock().millisecondsSinceEpoch;
  final tasks = AsyncTasks();
  final hub = ref.read(deviceSettingsSyncHubProvider);
  final callLog = ref.read(callLogStoreProvider);

  final pendingCalls = <String, CallLogEntry>{};
  Future<void>? callJournalWork;
  Future<void> reconcileCallJournal(CallLogEntry received) {
    final old = pendingCalls[received.id];
    if (old == null || compareCallLogEntries(received, old) > 0) {
      pendingCalls[received.id] = received;
    }
    final active = callJournalWork;
    if (active != null) return active;
    // A catch-up snapshot may deliver hundreds of calls. Share one fold/read
    // across that burst, and drain entries that arrived during its awaits.
    final work = Future<void>(() async {
      try {
        while (pendingCalls.isNotEmpty) {
          final batch = pendingCalls.values.toList();
          pendingCalls.clear();
          final folded = await svc.deviceSyncState();
          await callLog.reconcileMirrored([
            for (final event in folded.values) ?deviceCallLogEntry(event),
            // Retain the already-admitted feed when a state read lags it.
            ...batch,
          ]);
        }
      } finally {
        callJournalWork = null;
      }
    });
    callJournalWork = work;
    return work;
  }

  // Boot catch-up is owned by groupServiceProvider's nudgeGroupSyncAll(). It
  // includes the device group and asks peers for missing rows. A full snapshot
  // here resent the whole device log on every restart and provider rebuild.

  // The settings allowlist: registering an applier is what admits a key.
  hub.register(
    kSyncShowReactions,
    (v) => ref.read(showReactionsProvider.notifier).set(v == '1'),
  );
  hub.register(
    kSyncLocale,
    (v) => ref
        .read(localeProvider.notifier)
        .setLocale(v.isEmpty ? null : Locale(v)),
  );
  hub.register(kSyncSignaturePolicy, (v) async {
    SignaturePolicy? policy;
    for (final p in SignaturePolicy.values) {
      if (p.name == v) policy = p;
    }
    if (policy == null) return; // newer vocabulary — skip, don't guess
    await ref.read(signaturePolicyProvider.notifier).set(policy);
  });
  hub.register(
    kSyncNicknameClaim,
    (v) => ref.read(nicknameControllerProvider.notifier).applyMirroredClaim(v),
  );

  hub.register(kSyncProfileAvatar, (v) => messaging.applySelfAvatar(v));

  var presentationBridgeClosed = false;
  final pendingPresentation = <String, int>{};
  final appliedPresentation = <String, String>{};
  String? appliedPresentationGroup;
  var presentationReady = false;
  var presentationDirty = false;
  var refreshingPresentation = false;
  void refreshCausalPresentation() {
    if (presentationBridgeClosed || tasks.isClosed) return;
    presentationDirty = true;
    if (!presentationReady || refreshingPresentation) return;
    refreshingPresentation = true;
    tasks.start(() async {
      try {
        while (presentationDirty &&
            !presentationBridgeClosed &&
            !tasks.isClosed) {
          presentationDirty = false;
          final projection = await svc.causalPresentationSettings();
          if (projection == null) continue;
          if (projection.groupId != appliedPresentationGroup) {
            appliedPresentationGroup = projection.groupId;
            appliedPresentation.clear();
          }
          for (final entry in projection.values.entries) {
            if (presentationBridgeClosed ||
                tasks.isClosed ||
                !projection.isCurrent()) {
              break;
            }
            if (pendingPresentation.containsKey(entry.key) ||
                appliedPresentation[entry.key] == entry.value) {
              continue;
            }
            if (await hub.applyIncoming(entry.key, entry.value) &&
                !pendingPresentation.containsKey(entry.key)) {
              appliedPresentation[entry.key] = entry.value;
            }
          }
        }
      } catch (error) {
        devLog(
          () =>
              'xVeil[settings]: causal projection failed (${error.runtimeType})',
        );
      } finally {
        refreshingPresentation = false;
        if (presentationDirty) refreshCausalPresentation();
      }
    });
  }

  if (svc.debugCausalDeviceGroups) {
    svc.changes.addListener(refreshCausalPresentation);
    ref.onDispose(() {
      presentationBridgeClosed = true;
      svc.changes.removeListener(refreshCausalPresentation);
    });
    tasks.start(() async {
      try {
        await svc.resumeCausalPresentationHandoff();
      } catch (error) {
        devLog(
          () => 'xVeil[settings]: handoff resume failed (${error.runtimeType})',
        );
      }
      presentationReady = true;
      refreshCausalPresentation();
    });
  }

  // ── EMIT: local change → device-group event ───────────────────────────────
  // Monotonic emit stamps: two edits inside the same wall-clock millisecond
  // (e.g. a hook or a settings screen flipping two fields back-to-back) must
  // still be ordered, or the LWW fold ranks them by payload instead of by
  // which came last. Caught live in the brick-4 device verify.
  var lastEmitMs = 0;
  int nextTs() {
    final now = nowMs();
    lastEmitMs = now > lastEmitMs ? now : lastEmitMs + 1;
    return lastEmitMs;
  }

  bool ownsLiveStack(RealVeilStack stack) =>
      !tasks.isClosed &&
      identical(ref.read(groupServiceProvider), svc) &&
      identical(ref.read(realStackProvider), stack);

  Future<void> announceIdentityDocument() async {
    if (tasks.isClosed || !identical(ref.read(groupServiceProvider), svc)) {
      return;
    }
    final stack = ref.read(realStackProvider);
    if (stack == null) return;
    try {
      await svc.announceCurrentIdentityDocument(
        stack,
        isCurrent: () => ownsLiveStack(stack),
      );
    } catch (error) {
      devLog(
        () =>
            'xVeil[devices]: identity announcement failed (${error.runtimeType})',
      );
    }
  }

  tasks.start(announceIdentityDocument);
  ref.listen(realStackProvider, (previous, next) {
    if (next != null && !identical(previous, next)) {
      tasks.start(announceIdentityDocument);
    }
  });

  // Claims made before the first sibling was linked, or on an older build,
  // could only be persisted locally. Announce one after the device group
  // exists if the group has no valid claim yet. This applies to either device:
  // a sibling may have been the one that claimed the name on the old build.
  // A folded claim takes precedence over a stale local copy.
  Future<void> announceStoredAvatar() async {
    if (await svc.deviceGroupIdHex() == null) return;
    final raw = await messaging.loadAvatar();
    if (raw == null || ProfileAvatar.decode(raw) == null) return;
    final folded = await svc.deviceSyncState();
    if (folded.containsKey((DeviceSyncKind.settingSet, kSyncProfileAvatar))) {
      return;
    }
    await svc.postDeviceEvent(
      DeviceSyncEvent(
        kind: DeviceSyncKind.settingSet,
        key: kSyncProfileAvatar,
        tsMs: nextTs(),
        payload: {'v': raw},
      ),
    );
  }

  Future<void> announceStoredNickname() async {
    try {
      final raw = await svc.storage.getSetting(kSyncNicknameClaim);
      if (raw == null || parseClaimedNickname(raw) == null) return;
      final current = (await svc
          .deviceSyncState())[(DeviceSyncKind.settingSet, kSyncNicknameClaim)];
      final currentRaw = current?.payload['v'];
      if (currentRaw is String && parseClaimedNickname(currentRaw) != null) {
        return;
      }
      await svc.postDeviceEvent(
        DeviceSyncEvent(
          kind: DeviceSyncKind.settingSet,
          key: kSyncNicknameClaim,
          tsMs: nextTs(),
          payload: {'v': raw},
        ),
      );
    } catch (error) {
      devLog(() => 'xVeil[nickname]: device claim backfill failed: $error');
    }
  }

  Future<void> announceStoredDevicePreferences() async {
    try {
      if (await svc.deviceGroupIdHex() == null) return;
      final prefs = await ref.read(prefsProvider.future);
      final stored = storedDeviceSyncPreferences(prefs);
      if (stored.isEmpty) return;
      final missing = devicePreferencesNeedingBackfill(
        stored,
        await svc.deviceSyncState(),
      );
      for (final entry in missing.entries) {
        if (DevicePreferenceChange.presentationKeys.contains(entry.key)) {
          await svc.postPresentationSetting(
            entry.key,
            entry.value,
            onlyIfMissing: true,
          );
          continue;
        }
        await svc.postDeviceEvent(
          DeviceSyncEvent(
            kind: DeviceSyncKind.settingSet,
            key: entry.key,
            tsMs: nextTs(),
            payload: {'v': entry.value},
          ),
        );
      }
    } catch (error) {
      devLog(
        () => 'xVeil[settings]: device preference backfill failed: $error',
      );
    }
  }

  // Contact records of my OWN devices never sync: each side keys the pair
  // relationship by the OTHER device's id, so the record is not portable (on
  // the sibling it would describe itself). Same rule as the msgMirror
  // exclusion (brick 4c).
  final ownPrefsTokens = Expando<String>();
  final prefsPublisher = ContactPreferencesPublisher(
    storage: ref.read(storageProvider),
    isLinked: () async => await svc.deviceGroupIdHex() != null,
    isOwnDevice: (peer) async =>
        peer == svc.selfId || await svc.isMyDevice(peer),
    loadPublished: svc.committedContactPreferences,
    post: (records) async {
      final grouped = [
        for (final record in records) contactPreferencesEvents(record),
      ];
      final events = [for (final group in grouped) ...group];
      for (var i = 0; i < grouped.length; i++) {
        ownPrefsTokens[grouped[i].first] = records[i].token;
      }
      final results = await svc.postDeviceEvents([
        for (final event in events) (event: event, attachment: null),
      ]);
      if (results.length != events.length) {
        throw StateError('Contact preference publication count mismatch');
      }
      var offset = 0;
      final accepted = <bool>[];
      for (final group in grouped) {
        accepted.add(results.skip(offset).take(group.length).every((ok) => ok));
        offset += group.length;
      }
      return accepted;
    },
  );
  ref.onDispose(() => unawaited(prefsPublisher.close()));
  messaging.onContactPrefsChanged = (_) => prefsPublisher.nudge();
  final contactPublisher = ContactDecisionPublisher(
    storage: ref.read(storageProvider),
    isLinked: () async => await svc.deviceGroupIdHex() != null,
    isOwnDevice: (peer) async =>
        peer == svc.selfId || await svc.isMyDevice(peer),
    loadPublished: svc.committedContactDecisions,
    post: (events) => svc.postDeviceEvents([
      for (final event in events) (event: event, attachment: null),
    ]),
  );
  ref.onDispose(() => unawaited(contactPublisher.close()));

  // Relationship transitions ride a SEPARATE key namespace ('s:<peer>'), so
  // a preference edit and a status change LWW independently — an alias edit
  // carrying a stale embedded status could otherwise un-block a peer that my
  // other device just blocked.
  // A DEVICE THAT JUST JOINED WAS NOT HERE WHEN THE DECISIONS WERE MADE.
  //
  // Contact decisions are emitted below at the MOMENT they are taken, into a
  // group the new device was not yet a member of, and nothing replays them. So
  // it starts out believing every contact is undecided — and that is not a
  // display problem. Measured on a four-device stand: a message addressed to
  // the IDENTITY was drained first by the freshly linked device, whose row for
  // the sender was still `pendingIncoming`; it would not store it as a
  // conversation message, ACKED it anyway, and the ack deletes
  // `(identity, content_id)` at the relay — so the sibling where the contact IS
  // accepted never saw it, while the sender reported `stash OK` and then
  // `already stashed` forever. One message, lost, every layer reporting
  // success.
  //
  // DECISIONS ONLY, exactly like the live emitter below and for the same
  // reason: a pending status is the doorbell, every device hears it for itself,
  // and replaying one would give it a fresher stamp than a real accept.
  // Bound below, once the serve queue exists; a link is only ever reported
  // after this setup has finished.
  late final void Function(DeviceSyncEvent) queueLinkHistory;
  svc.onMemberLinked = (device) async {
    contactPublisher.nudge();
    prefsPublisher.nudge();
    try {
      // The first link may CREATE the device group after this bridge's boot
      // announcement ran. In that case the boot attempt had no group to post
      // into, and the new sibling sees only the shared identity address for
      // its master. Announce again now that membership exists, before the
      // snapshot and history replay are sent.
      await announceIdentityDocument();
      await announceStoredNickname();
      await announceStoredAvatar();
      await announceStoredDevicePreferences();
      final conversations = await ref.read(storageProvider).loadConversations();
      var replayed = 0;
      for (final c in conversations) {
        final status = c.peer.status;
        if (status != ContactStatus.accepted &&
            status != ContactStatus.blocked) {
          continue;
        }
        if (c.peer.nodeId == svc.selfId ||
            await svc.isMyDevice(c.peer.nodeId)) {
          continue;
        }
        final floor = await ref
            .read(storageProvider)
            .contactDecisionFloor(c.peer.nodeId);
        await svc.postDeviceEvent(
          floor != null
              ? contactDecisionEvent(floor)
              : DeviceSyncEvent(
                  kind: DeviceSyncKind.contactUp,
                  key: 's:${c.peer.nodeId.hex}',
                  tsMs: nextTs(),
                  payload: {'status': status.name},
                ),
        );
        replayed++;
      }
      devLog(
        () =>
            'xVeil[devices]: replayed $replayed contact decision(s) to the '
            'device ${device.hex.substring(0, 8)} that just linked',
      );
      // AND ITS HISTORY. A device set up as a replacement is expected to open
      // on the person's conversations; forward sync starts at the link, so it
      // opened empty, with nothing on screen to say why (scenario 5, measured).
      // The owner's decision (2026-09-26): a new device gets EVERYTHING, file
      // messages as references — the bytes follow on demand or by the
      // auto-download policy, so heavy media is never pushed unasked.
      //
      // The same serve the manual "pull history" runs, answering an ask the
      // new device would have raised itself: the per-device watermark inside
      // keeps a link from being served twice.
      final me = await svc.resolveMyDevice() ?? svc.selfId;
      queueLinkHistory(
        DeviceHistoryAsk(
          fromDeviceHex: me.hex,
        ).toEvent(byDeviceHex: device.hex, tsMs: nextTs()),
      );
    } catch (e) {
      // Best-effort catch-up: a link that completed must not be undone by it.
      devLog(() => 'xVeil[devices]: contact replay after link failed: $e');
    }
  };
  // The group is ready here, but publishing several preferences may take a
  // while. Let the link ceremony finish; the catch-up continues in the app.
  svc.onDeviceGroupAdopted = () async {
    contactPublisher.nudge();
    tasks.start(() => announceStoredDevicePreferences());
    tasks.start(() => announceStoredAvatar());
  };

  messaging.onContactStatusChanged = (peer, status) {
    svc.notifyContactAccessChanged(peer);
    // The local transaction owns accepted/blocked publication. A failed or
    // missing callback is repaired by the boot/periodic durable scan. Pending
    // intros remain doorbells and never acquire publication obligations.
    if (status == ContactStatus.accepted || status == ContactStatus.blocked) {
      contactPublisher.nudge();
    }
  };
  contactPublisher.start();
  prefsPublisher.start();
  hub.onLocalSet = (key, value) {
    if (DevicePreferenceChange.presentationKeys.contains(key)) {
      if (svc.debugCausalDeviceGroups) {
        pendingPresentation[key] = (pendingPresentation[key] ?? 0) + 1;
        appliedPresentation.remove(key);
        tasks.start(() async {
          try {
            await svc.postPresentationSetting(key, value);
          } finally {
            final count = pendingPresentation[key]!;
            if (count == 1) {
              pendingPresentation.remove(key);
            } else {
              pendingPresentation[key] = count - 1;
            }
            refreshCausalPresentation();
          }
        });
        return;
      }
      tasks.start(() => svc.postPresentationSetting(key, value));
      return;
    }
    tasks.start(
      () => svc.postDeviceEvent(
        DeviceSyncEvent(
          kind: DeviceSyncKind.settingSet,
          key: key,
          tsMs: nextTs(),
          payload: {'v': value},
        ),
      ),
    );
  };
  tasks.start(() => announceStoredNickname());
  tasks.start(() => announceStoredAvatar());
  tasks.start(() => announceStoredDevicePreferences());
  final callPublisher = CallLogPublisher(
    storage: ref.read(storageProvider),
    isLinked: () async => await svc.deviceGroupIdHex() != null,
    loadPublished: svc.committedDeviceCallLog,
    post: (e) => svc.postDeviceEvent(
      DeviceSyncEvent(
        kind: DeviceSyncKind.callLog,
        key: e.id,
        tsMs: e.atMs,
        payload: e.toJson(),
      ),
    ),
    reconcile: reconcileCallJournal,
  );
  callLog.onAdded = (_) => callPublisher.nudge();
  ref.onDispose(() => unawaited(callPublisher.close()));
  callPublisher.start();
  // Read marks (brick 4c): reading here clears the badge on my other devices.
  // The event's tsMs IS the watermark (not a monotonic emit stamp) — two
  // devices reading independently converge on the newest read time, which is
  // exactly the LWW the fold gives per key. Keys: '<peerHex>' for a 1:1
  // conversation, 'g:<gidHex>' for a group. The device-pair conversation is
  // excluded — each side names it by the other device's id, so the key would
  // not be portable.
  messaging.onPinnedChanged = (peer, encoded) {
    tasks.start(() async {
      if (peer == svc.selfId || await svc.isMyDevice(peer)) return;
      await svc.postDeviceEvent(
        DeviceSyncEvent(
          kind: DeviceSyncKind.msgPin,
          key: peer.hex,
          tsMs: nextTs(),
          payload: {'v': encoded},
        ),
      );
    });
  };
  messaging.onReactionSent = (peer, msgId, emoji, atMs) {
    tasks.start(() async {
      if (peer == svc.selfId || await svc.isMyDevice(peer)) return;
      await svc.postDeviceEvent(
        DeviceSyncEvent(
          kind: DeviceSyncKind.reaction,
          key: '${peer.hex}|$msgId',
          tsMs: atMs,
          payload: {'e': emoji},
        ),
      );
    });
  };
  messaging.onPeerReactionReceived = (peer, msgId, emoji, atMs) {
    tasks.start(() async {
      if (peer == svc.selfId || await svc.isMyDevice(peer)) return;
      await svc.postDeviceEvent(
        DeviceSyncEvent(
          kind: DeviceSyncKind.peerReaction,
          key: '${peer.hex}|$msgId',
          tsMs: atMs,
          payload: {'e': emoji},
        ),
      );
    });
  };
  // ── STICKER PACKS → my other devices, with their images ─────────────────
  final stickers = ref.read(stickerControllerProvider.notifier);
  final stickerSync = StickerDeviceSync(
    storage: svc.storage,
    stickers: stickers,
    registerContent: (blob) =>
        messaging.registerGroupContent(blob, name: stickerPackSyncFileName),
    postEvent: svc.postDeviceEvent,
    nextTimestamp: nextTs,
    canPost: () async => await svc.deviceGroupIdHex() != null,
  );
  ref.onDispose(stickerSync.dispose);

  stickers.onLocalPackChange = (packId, {bool deleted = false}) =>
      tasks.start(() => stickerSync.emit(packId, deleted: deleted));
  ref.onDispose(() => stickers.onLocalPackChange = null);
  tasks.start(() async {
    try {
      await ref.read(stickerControllerProvider.future);
      await stickers.giveDefaultPackItsOwnId();
      await stickerSync.reconcile();
    } catch (e) {
      devLog(() => 'xVeil[devices]: sticker packs not announced: $e');
    }
  });

  final lastReadEmitted = <String, int>{};
  messaging.onConversationRead = (convId, ts) {
    if ((lastReadEmitted[convId] ?? 0) >= ts) return;
    lastReadEmitted[convId] = ts;
    tasks.start(() async {
      try {
        if (await svc.isMyDevice(NodeId.fromHex(convId))) return;
      } catch (_) {
        return; // not a node-id-shaped conversation — never sync it
      }
      await svc.postDeviceEvent(
        DeviceSyncEvent(
          kind: DeviceSyncKind.readMark,
          key: convId,
          tsMs: ts,
          payload: const {},
        ),
      );
    });
  };
  final lastPositionEmitted = <String, int>{};
  final inFlightPositions = <String, int>{};
  messaging.onConversationReadPositions = (convId, positions) {
    tasks.start(() async {
      try {
        if (await svc.isMyDevice(NodeId.fromHex(convId))) return;
      } catch (_) {
        return;
      }
      for (final event in deviceReadPositionEvents(convId, positions, nextTs)) {
        final seq = deviceReadPosition(event)!.seq;
        if ((lastPositionEmitted[event.key] ?? 0) >= seq ||
            (inFlightPositions[event.key] ?? 0) >= seq) {
          continue;
        }
        inFlightPositions[event.key] = seq;
        try {
          // Only mark emitted after durable journal acceptance; failures
          // remain retryable when the conversation is next shown.
          if (await svc.postDeviceEvent(event) &&
              seq > (lastPositionEmitted[event.key] ?? 0)) {
            lastPositionEmitted[event.key] = seq;
          }
        } finally {
          if (inFlightPositions[event.key] == seq) {
            inFlightPositions.remove(event.key);
          }
        }
      }
    });
  };
  svc.onGroupPrefChanged = (pref, gidHex, value) {
    tasks.start(
      () => svc.postDeviceEvent(
        DeviceSyncEvent(
          kind: DeviceSyncKind.groupPref,
          key: '$pref|$gidHex',
          tsMs: nextTs(),
          payload: {'v': value},
        ),
      ),
    );
  };
  svc.onGroupNotificationPolicyChanged = (gidHex, stored) {
    tasks.start(
      () => svc.postDeviceEvent(
        DeviceSyncEvent(
          kind: DeviceSyncKind.groupNotify,
          key: gidHex,
          tsMs: nextTs(),
          payload: {'v': stored},
        ),
      ),
    );
  };
  // A group's chain-scoped positions are independent of the calendar mark.
  // Publish only advancement, and do not remember a failed journal post.
  final lastGroupPositionEmitted = <String, int>{};
  final inFlightGroupPositions = <String, int>{};
  svc.onGroupReadPositions = (gidHex, positions) {
    tasks.start(() async {
      if (gidHex == await svc.deviceGroupIdHex()) return;
      for (final entry in positions.entries) {
        final key = '$gidHex|${entry.key}';
        final seq = entry.value;
        if ((lastGroupPositionEmitted[key] ?? -1) >= seq ||
            (inFlightGroupPositions[key] ?? -1) >= seq) {
          continue;
        }
        final event = DeviceSyncEvent(
          kind: DeviceSyncKind.groupReadPosition,
          key: key,
          tsMs: nextTs(),
          payload: {'sq': seq},
        );
        if (deviceGroupReadPosition(event) == null) continue;
        inFlightGroupPositions[key] = seq;
        try {
          if (await svc.postDeviceEvent(event) &&
              seq > (lastGroupPositionEmitted[key] ?? -1)) {
            lastGroupPositionEmitted[key] = seq;
          }
        } finally {
          if (inFlightGroupPositions[key] == seq) {
            inFlightGroupPositions.remove(key);
          }
        }
      }
    });
  };
  svc.onGroupSeen = (gidHex, ts) {
    final key = 'g:$gidHex';
    if ((lastReadEmitted[key] ?? 0) >= ts) return;
    lastReadEmitted[key] = ts;
    tasks.start(() async {
      // Never for the device group itself (it is hidden from every list, but
      // hooks could still reach it) — its seen mark is meaningless to sync.
      if (gidHex == await svc.deviceGroupIdHex()) return;
      await svc.postDeviceEvent(
        DeviceSyncEvent(
          kind: DeviceSyncKind.readMark,
          key: key,
          tsMs: ts,
          payload: const {},
        ),
      );
    });
  };

  // Lazy attachments (brick 4b): when the user downloads a cid that is a
  // mirrored attachment of my device group, also request it from my other
  // devices over the membership-authorized content path. The in-flight set
  // breaks the recursion (fetchGroupContent's pull re-enters downloadContent,
  // which fires this hook again) and de-bounces retry taps.
  final pulling = <String>{};
  messaging.deviceContentPull = (cid) async {
    if (!pulling.add(cid)) return;
    try {
      final gidHex = await svc.deviceGroupIdHex();
      if (gidHex == null) {
        devLog(() => 'xVeil[devices]: content pull — no device group');
        return;
      }
      final gid = NodeId.fromHex(gidHex);
      final referenced = await svc.referencedContentIds(gid);
      if (!referenced.contains(cid)) {
        // The guard doing its job must say so: a pull that ends here looks
        // identical to one that never started, and "why doesn't the sibling
        // fetch the bytes" spent a session on exactly that silence.
        devLog(
          () =>
              'xVeil[devices]: content pull refused — '
              '${cid.substring(0, 12)} is not an attachment of the device '
              'group (${referenced.length} referenced)',
        );
        return;
      }
      final st = await svc.stateOf(gid);
      if (st == null) {
        devLog(
          () => 'xVeil[devices]: content pull — device group has no state',
        );
        return;
      }
      // Who NOT to ask, and both exclusions name a device, not the identity.
      //
      // The sovereign OWNER is a signing key, not a node — pulling from it
      // spent the whole retry budget on an address nobody answers (measured:
      // six attempts against d3b1d6f2 while the master sat online untouched).
      // And "myself" must be MY TRANSPORT ID: selfId is the identity, which
      // on a sibling equals the MASTER's device id — the one member that
      // actually holds the bytes was the one member skipped.
      final bundle = await svc.load(gid);
      final owner = bundle?.manifest.isSovereignDevice == true
          ? bundle!.manifest.owner
          : null;
      await svc.resolveMyDevice();
      final me = svc.myDevice;
      var asked = 0;
      // This list replaces the identity with the master's device when named,
      // and excludes this device. A union with raw members asks the identity
      // again and can route a second request back to ourselves.
      final holders = await svc.addressableOwnDevices();
      for (final holder in holders) {
        if (owner != null && holder == owner) continue;
        if (me != null && holder == me) continue;
        if (me == null && holder == svc.selfId) continue;
        await svc.fetchGroupContent(gid, cid, holder);
        asked++;
      }
      devLog(
        () =>
            'xVeil[devices]: content pull '
            '${cid.length > 12 ? cid.substring(0, 12) : cid} asked '
            '$asked device(s) of mine',
      );
    } finally {
      // Free the slot on the next tick — enough to cover the synchronous
      // re-entry from our own pull, while a later user retry still works.
      Timer(const Duration(seconds: 15), () => pulling.remove(cid));
    }
  };

  // ── ANSWERING A HISTORY ASK ───────────────────────────────────────────────
  //
  // Linking starts FORWARD sync and nothing else, so a device linked today has
  // none of yesterday. Another device can fill that in, and the person decides
  // how much — up to a full copy. What comes back is ordinary sync events, so
  // nothing on the receiving side had to learn a new shape.
  //
  // ONE AT A TIME, and CANCELLED WITH THE BRIDGE. A replay can be a year of
  // conversations; two running at once would double the load on a log every
  // device shares, and one still running after an identity switch would post
  // this identity's history into whatever group came next.
  //
  // A CHAIN, not a flag. The folded state is replayed into these appliers in a
  // loop that does not wait, so several asks can arrive before the first one
  // has reached its first await — a flag then admits them all (the race) or,
  // taken synchronously, admits ONE and drops the rest for the whole session
  // (which is worse: a device with three siblings could have its own ask
  // thrown away because another device's ask was first in the fold). Queued,
  // each is served in turn and none is lost.
  var serveChain = Future<void>.value();
  var bridgeGone = false;
  ref.onDispose(() => bridgeGone = true);

  /// Durable, because the folded state is replayed into these appliers on
  /// EVERY bridge build. An ask that left no record would be answered again on
  /// every app start, for as long as its row lived in the log — a full history
  /// re-posted into the shared log on every launch.
  String servedKey(String askingDeviceHex) =>
      'device.history.served.v1:$askingDeviceHex';

  Future<void> serveHistoryAsk(DeviceSyncEvent e) async {
    if (bridgeGone) return;
    final ask = historyAskToServe(
      event: e,
      myAddresses: await svc.myDeviceAddresses(),
      alreadyServedMs: int.tryParse(
        await svc.storage.getSetting(servedKey(e.key)) ?? '',
      ),
    );
    if (ask == null) return;
    // WRITTEN BEFORE THE WALK, not after. A replay that dies in the middle —
    // the app is closed, the identity is switched — must not come back on
    // the next launch and start again from the top, forever. The person can
    // ask again; a loop cannot be asked to stop.
    await svc.storage.putSetting(servedKey(e.key), '${e.tsMs}');
    devLog(
      () =>
          'xVeil[devices]: ${_short(e.key)} asked for history '
          '(${ask.peers?.length ?? "all"} conversation(s), '
          '${ask.perConversation ?? "all"} message(s) each, '
          'calls=${ask.callLog} reads=${ask.readMarks} files=${ask.files}) '
          '— replaying',
    );
    final report = await replayHistoryForAsk(
      ask: ask,
      storage: svc.storage,
      mirrorMessage: (peer, message, withFileBytes) => prepareDeviceMirror(
        peer,
        message,
        storage: svc.storage,
        registerContent: messaging.registerGroupContent,
        withFileBytes: withFileBytes,
      ),
      post: (event, {attachment}) =>
          svc.postDeviceEvent(event, attachment: attachment),
      postBatch: svc.postDeviceEvents,
      // Match the durable drainer's bounded turn; awaitRoom still gates each
      // completed batch before the next one can enter replication.
      batch: GroupService.kDevicePostBatch,
      batchBytes: GroupService.chunkedDeviceSyncBatchBytes,
      isOwnDevice: svc.isMyDeviceOrMaster,
      cancelled: () =>
          bridgeGone || !identical(ref.read(groupServiceProvider), svc),
      // Hold while any sibling's queue is past half the replication cap; a
      // bounded wait, so a sibling that has gone away does not stall the
      // replay for good (the pull picks up what it then misses).
      awaitRoom: () => awaitDeviceHistoryRoom(
        service: svc,
        pendingFramesFor: messaging.pendingFramesFor,
        cancelled: () =>
            bridgeGone || !identical(ref.read(groupServiceProvider), svc),
      ),
    );
    devLog(
      () =>
          'xVeil[devices]: replayed ${report.messages} message(s), '
          '${report.contacts} contact(s), ${report.calls} call(s), '
          '${report.readMarks} read mark(s) across '
          '${report.conversations} conversation(s) to ${_short(e.key)}'
          '${report.stoppedEarly ? " — STOPPED EARLY" : ""}',
    );
  }

  /// Queue an ask behind whatever is already being served.
  void queueHistoryAsk(DeviceSyncEvent e) {
    serveChain = serveChain.then((_) => serveHistoryAsk(e)).catchError((
      Object error,
    ) {
      // One failed replay must not poison the queue behind it.
      devLog(() => 'xVeil[devices]: history replay failed: $error');
    });
  }

  queueLinkHistory = queueHistoryAsk;

  // ── APPLY: device-group event → local state. Ordering lives in the gate:
  // newest-wins per (kind, key) ranked exactly like foldDeviceSync, nothing
  // effective before its own timestamp, and — because [DeviceSyncApplyGate.offer]
  // is handed a PLAN rather than a decision — a slot that moves only for events
  // this bridge actually applied. Every `return null` below is an event we
  // refuse: it must leave no watermark, or the honest event ranked under it is
  // dropped without ever being looked at.
  late final Future<void> Function() reloadDeferred;
  final deferred = DeviceSyncDeferredReplay(
    reload: () => reloadDeferred(),
    nowMs: nowMs,
    onError: (error) => devLog(
      () => 'xVeil[devices]: deferred state reload failed (${error.runtimeType})',
    ),
  );
  final gate = DeviceSyncApplyGate(
    nowMs: nowMs,
    onClockDeferred: deferred.noteDeferred,
  );
  final closeBridge = messaging.registerShutdownTask(() async {
    bridgeGone = true;
    deferred.close();
    final queued = gate.close();
    await Future.wait([
      tasks.close(),
      queued,
      serveChain,
      callPublisher.close(),
      contactPublisher.close(),
      prefsPublisher.close(),
    ]);
  });
  ref.onDispose(() {
    deferred.close();
    unawaited(closeBridge());
  });

  final stickerRetryTimers = <String, Timer>{};
  final stickerRetryCounts = <String, int>{};
  void clearStickerRetry(String packId) {
    stickerRetryTimers.remove(packId)?.cancel();
    stickerRetryCounts.remove(packId);
  }

  ref.onDispose(() {
    for (final timer in stickerRetryTimers.values) {
      timer.cancel();
    }
    stickerRetryTimers.clear();
    stickerRetryCounts.clear();
  });

  // Shared by the live pref apply and the post-materialization replay below.
  Future<bool> applyPrefs(
    NodeId peer,
    DeviceSyncEvent e, {
    String? onlyIfLocalPrefsToken,
  }) {
    final name = e.payload['name'], muted = e.payload['mutedMs'];
    final muteMode = NotificationMuteMode.values.firstWhere(
      (mode) => mode.name == e.payload['muteMode'],
      orElse: () => NotificationMuteMode.none,
    );
    final ret = e.payload['ret'];
    return messaging.applyMirroredContact(
      peer: peer,
      name: name is String && name.isNotEmpty ? name : null,
      mutedUntilMs: muted is int ? muted : null,
      notificationMuteMode: muteMode,
      pinned: e.payload['pin'] == true,
      archived: e.payload['arc'] == true,
      retentionDays: ret is int ? ret : null,
      allowPeerDelete: e.payload['apd'] != false,
      // Absent means a sibling on an older build: fall back to what its one
      // legacy bit can still say rather than to the default, or a device that
      // had been told "never" would forget it on the next mirrored edit.
      clearPolicy:
          ClearRequestPolicy.fromName(e.payload['clp'] as String?) ??
          clearRequestPolicyFromLegacy(
            allowPeerDelete: e.payload['apd'] != false,
          ),
      disappearing: disappearingFromPayload(e.payload),
      onlyIfLocalPrefsToken: onlyIfLocalPrefsToken,
    );
  }

  // One handler for both arrivals of an event: the live stream, and the
  // folded state replayed at start. They are the same events; only the
  // MOMENT differs, and the moment was load-bearing when it should not have
  // been.
  void handleEvent(DeviceSyncEvent e, {String? ownPrefsToken}) {
    if (bridgeGone) return;
    switch (e.kind) {
      case DeviceSyncKind.contactUp:
        gate.offer(e, () {
          final statusEvent = e.key.startsWith('s:');
          final policyEvent = e.key.startsWith('d:');
          final NodeId peer;
          try {
            peer = NodeId.fromHex(
              statusEvent || policyEvent ? e.key.substring(2) : e.key,
            );
          } catch (_) {
            return null; // malformed key from a newer/buggy device
          }
          if (peer.hex == svc.selfId.hex) return null; // never my own record
          if (policyEvent) {
            final policy = contactPolicyFromEvent(e);
            if (policy == null) return null;
            return () async {
              if (!await messaging.applyMirroredContactPolicy(peer, policy)) {
                throw const DeviceSyncApplyDeferred();
              }
            };
          }
          if (!statusEvent) {
            return () async {
              final applied = await applyPrefs(
                peer,
                e,
                onlyIfLocalPrefsToken: ownPrefsToken,
              );
              if (!applied && ownPrefsToken == null) {
                // Unknown/closing contacts have not applied this projection.
                // Let a later status materialization re-offer the same row.
                throw const DeviceSyncApplyDeferred();
              }
            };
          }
          final raw = e.payload['status'];
          ContactStatus? status;
          for (final s in ContactStatus.values) {
            if (s.name == raw) status = s;
          }
          if (status == null) return null; // newer vocabulary — don't guess
          final resolved = status;
          return () async {
            final changed = await messaging.applyMirroredContactStatus(
              peer,
              resolved,
              atMs: e.tsMs,
            );
            if (changed) svc.notifyContactAccessChanged(peer);
            // A pref event that arrived while this peer was still unknown was
            // skipped (prefs never CREATE a record — they carry no status).
            // Now that the record exists, replay the newest folded pref for
            // it so the alias/flags chosen on the other device land too.
            final folded = await svc.deviceSyncState();
            for (final key in [peer.hex, 'd:${peer.hex}']) {
              final pref = folded[(DeviceSyncKind.contactUp, key)];
              if (pref != null) {
                await gate.settleSlot(pref);
                handleEvent(pref);
              }
            }
          };
        });
      case DeviceSyncKind.settingSet:
        gate.offer(e, () {
          final v = e.payload['v'];
          if (v is! String) return null;
          return () async {
            if (DevicePreferenceChange.presentationKeys.contains(e.key) &&
                await svc.usesCausalPresentationSettings()) {
              return;
            }
            if (!bridgeGone) await hub.applyIncoming(e.key, v);
          };
        });
      case DeviceSyncKind.callLog:
        gate.offer(e, () {
          final entry = deviceCallLogEntry(e);
          if (entry == null) return null;
          return () => reconcileCallJournal(entry);
        });
      case DeviceSyncKind.readMark:
        gate.offer(e, () {
          final group = e.key.startsWith('g:');
          if (!group && e.key == svc.selfId.hex) return null;
          // Remember the applied mark as "already emitted" so a later local
          // open of the same conversation does not re-post an identical event.
          // Inside the plan, so a mark we end up refusing cannot silence the
          // emit tap for a conversation nothing ever applied.
          if ((lastReadEmitted[e.key] ?? 0) < e.tsMs) {
            lastReadEmitted[e.key] = e.tsMs;
          }
          return () => group
              ? svc.applyMirroredGroupSeen(e.key.substring(2), e.tsMs)
              : messaging.applyMirroredReadMark(e.key, e.tsMs);
        });
      case DeviceSyncKind.readPosition:
        gate.offer(e, () {
          final position = deviceReadPosition(e);
          if (position == null || position.conversationId == svc.selfId.hex) {
            return null;
          }
          return () async {
            await messaging.applyMirroredReadPosition(
              position.conversationId, position.author, position.seq,
            );
            if (position.seq > (lastPositionEmitted[e.key] ?? 0)) {
              lastPositionEmitted[e.key] = position.seq;
            }
          };
        });
      case DeviceSyncKind.groupReadPosition:
        gate.offer(e, () {
          final position = deviceGroupReadPosition(e);
          if (position == null) return null;
          return () async {
            if (position.groupId == await svc.deviceGroupIdHex()) return;
            await svc.applyMirroredGroupReadPosition(
              position.groupId, position.scope, position.seq,
            );
            if (position.seq > (lastGroupPositionEmitted[e.key] ?? -1)) {
              lastGroupPositionEmitted[e.key] = position.seq;
            }
          };
        });
      // Not through the gate either: one row per message would park in its
      // map forever. The applier orders by the stamp itself (a reaction older
      // than the one applied is ignored), so a replay is harmless.
      case DeviceSyncKind.groupPref:
        gate.offer(e, () {
          final v = e.payload['v'];
          final cut = e.key.indexOf('|');
          if (v is! String || cut <= 0) return null;
          return () => svc.applyMirroredGroupPref(
            e.key.substring(0, cut),
            e.key.substring(cut + 1),
            v,
          );
        });
      case DeviceSyncKind.groupNotify:
        gate.offer(e, () {
          final v = e.payload['v'];
          if (v is! String) return null;
          return () => svc.applyMirroredGroupNotificationPolicy(e.key, v);
        });
      case DeviceSyncKind.msgPin:
        gate.offer(e, () {
          final v = e.payload['v'];
          if (v is! String) return null;
          final NodeId peer;
          try {
            peer = NodeId.fromHex(e.key);
          } catch (_) {
            return null;
          }
          if (peer == svc.selfId) return null;
          return () => messaging.applyMirroredPin(peer, v);
        });
      case DeviceSyncKind.reaction:
        final cut = e.key.indexOf('|');
        final emoji = e.payload['e'];
        if (cut <= 0 || emoji is! String) return;
        final NodeId peer;
        try {
          peer = NodeId.fromHex(e.key.substring(0, cut));
        } catch (_) {
          return;
        }
        if (peer == svc.selfId) return;
        tasks.start(
          () => messaging.applyMirroredReaction(
            peer,
            e.key.substring(cut + 1),
            emoji,
            e.tsMs,
          ),
        );
      case DeviceSyncKind.stickerPack:
        gate.offer(e, () {
          final deleted = e.payload['del'] == true;
          final name = e.payload['name'];
          final cid = e.payload['cid'];
          if (!deleted && name is! String) return null;
          return () async {
            await ref.read(stickerControllerProvider.future);
            // This device's own pack, back through the gate: nothing to do.
            if (!deleted &&
                await stickerSync.isOwnEcho(
                  e.key,
                  name as String,
                  cid is String ? cid : null,
                )) {
              clearStickerRetry(e.key);
              return;
            }
            if (deleted) {
              await stickers.applyMirroredPack(e.key, name: '', deleted: true);
              await stickerSync.noteApplied(
                e.key,
                name: '',
                cid: null,
                deleted: true,
              );
              clearStickerRetry(e.key);
              return;
            }
            Uint8List? blob;
            if (cid is String) {
              blob = await svc.storage.loadFile(cid);
              if (blob == null) {
                tasks.start(() async {
                  try {
                    await messaging.deviceContentPull?.call(cid);
                  } catch (error) {
                    devLog(
                      () =>
                          'xVeil[devices]: sticker pack ${e.key} content '
                          'pull failed: $error',
                    );
                  }
                });
                for (var i = 0; i < 60 && blob == null; i++) {
                  await Future<void>.delayed(const Duration(seconds: 2));
                  if (bridgeGone) throw const DeviceSyncApplyDeferred();
                  blob = await svc.storage.loadFile(cid);
                }
              }
              if (blob == null) {
                stickerRetryTimers.remove(e.key)?.cancel();
                if (!bridgeGone) {
                  final failures = stickerRetryCounts[e.key] ?? 0;
                  stickerRetryCounts[e.key] = failures + 1;
                  final seconds = 30 << (failures < 7 ? failures : 7);
                  stickerRetryTimers[e.key] = Timer(
                    Duration(seconds: seconds > 3600 ? 3600 : seconds),
                    () {
                      stickerRetryTimers.remove(e.key);
                      if (!bridgeGone) handleEvent(e);
                    },
                  );
                }
                devLog(
                  () =>
                      'xVeil[devices]: sticker pack ${e.key} — its images '
                      'did not arrive; will retry',
                );
                throw const DeviceSyncApplyDeferred();
              }
            }
            await stickers.applyMirroredPack(
              e.key,
              name: name as String,
              blob: blob,
            );
            await stickerSync.noteApplied(
              e.key,
              name: name,
              cid: cid is String ? cid : null,
            );
            clearStickerRetry(e.key);
            devLog(
              () =>
                  'xVeil[devices]: sticker pack "$name" from my other device '
                  'applied',
            );
          };
        });
      case DeviceSyncKind.peerReaction:
        final cut = e.key.indexOf('|');
        final emoji = e.payload['e'];
        if (cut <= 0 || emoji is! String) return;
        final NodeId peer;
        try {
          peer = NodeId.fromHex(e.key.substring(0, cut));
        } catch (_) {
          return;
        }
        if (peer == svc.selfId) return;
        tasks.start(
          () => messaging.applyMirroredPeerReaction(
            peer,
            e.key.substring(cut + 1),
            emoji,
            e.tsMs,
          ),
        );
      // Deliberately not offered: this bridge applies none of these, so giving
      // them a slot would only park a row per mirrored message and per cloud
      // item in a map that is never read.
      case DeviceSyncKind.msgMirror:
      case DeviceSyncKind.msgStatus:
      case DeviceSyncKind.msgGone:
      case DeviceSyncKind.msgGoneBatch:
      case DeviceSyncKind.msgEdit:
      case DeviceSyncKind.convClear:
        break; // applied by the group_service bridge (brick 3)
      case DeviceSyncKind.cloudEntry:
      case DeviceSyncKind.cloudReplica:
      case DeviceSyncKind.cloudFolder:
        break; // applied by CloudService
      case DeviceSyncKind.identityDoc:
        gate.offer(e, () {
          // Group announcements use the physical device id, which differs
          // from the identity id shared with siblings.
          if (svc.myDevice?.hex == e.key) return null;
          final raw = e.payload['d'];
          if (raw is! String || raw.isEmpty) return null;
          final Uint8List doc;
          try {
            doc = base64.decode(raw);
          } on FormatException {
            return null; // malformed from a newer or broken device
          }
          return () async {
            // The merge is native and handles both directions: append this
            // device when the incoming document does not name it, adopt when
            // it does. It refuses a document of another identity outright.
            final group = e.identityDocumentGroup;
            final currentGroup =
                group == null || await svc.deviceGroupIdHex() == group;
            if (!currentGroup ||
                tasks.isClosed ||
                !identical(ref.read(groupServiceProvider), svc)) {
              throw const DeviceSyncApplyDeferred();
            }
            final SovereignDocumentAdoption adoption;
            try {
              adoption = await RealVeilStack.adoptSovereignDocument(
                svc.storage,
                document: doc,
                // Use the same verified base as boot. On Windows the
                // system temp directory may have been rejected at startup.
                stagingBase:
                    ref.read(deniableBootProvider)?.runtimeDir ??
                    Directory.systemTemp.path,
                publicationTimeConfig: ref.read(
                  delegationPublicationTimeProvider,
                ),
              );
            } on PublicationTimeUnavailable {
              deferred.requestReplay();
              throw const DeviceSyncApplyDeferred();
            }
            if (adoption != SovereignDocumentAdoption.adopted &&
                adoption != SovereignDocumentAdoption.alreadyHeld) {
              throw const DeviceSyncApplyDeferred();
            }
            if (tasks.isClosed ||
                !identical(ref.read(groupServiceProvider), svc)) {
              throw const DeviceSyncApplyDeferred();
            }
            await svc.refreshOwnIdentityDocument?.call();
            if (tasks.isClosed ||
                !identical(ref.read(groupServiceProvider), svc)) {
              throw const DeviceSyncApplyDeferred();
            }
            // A previous attempt can have saved this document but lost its
            // runtime or journal acknowledgement. Retry both stages. The node
            // and the journal each recognize their last applied version.
            final stack = ref.read(realStackProvider);
            if (stack == null) throw const DeviceSyncApplyDeferred();
            Future<void> completeAdoption() async {
              if (!ownsLiveStack(stack)) throw const DeviceSyncApplyDeferred();
              final posted = await svc.announceCurrentIdentityDocument(
                stack,
                isCurrent: () => ownsLiveStack(stack),
              );
              if (!ownsLiveStack(stack)) throw const DeviceSyncApplyDeferred();
              if (!posted) {
                throw StateError('could not announce the identity document');
              }
            }

            try {
              await completeAdoption();
            } on DeviceSyncApplyDeferred {
              rethrow;
            } on TimeoutException {
              // The original native request can still be active.
              rethrow;
            } on Object {
              // Exact duplicates usually stay in the group journal without
              // triggering its live stream a second time.
              await Future<void>.delayed(const Duration(milliseconds: 250));
              await completeAdoption();
            }
          };
        });
      case DeviceSyncKind.historyAsk:
        // DELIBERATELY NOT THROUGH THE GATE. The gate ranks STATE — newest
        // event per (kind, key) wins and the loser is dropped. This is a
        // command, its idempotence is the durable watermark inside, and a
        // gate slot would only give it a second, weaker one.
        queueHistoryAsk(e);
      case DeviceSyncKind.cloudCapability:
        break; // applied by CloudCapabilityService (contains secret registry)
    }
  }

  // The same applier, reachable by an offline import: an archive carries the
  // very events this stream carries, and they must land the same way.
  ref.onDispose(
    ref
        .read(deviceSyncAppliersProvider)
        .register(
          (event) async {
            handleEvent(event);
            // An import's next contact projection may require this record to
            // exist. Live streams remain nonblocking; only the offline
            // registry waits for the particular slot it just offered.
            await gate.settleSlot(event);
          },
          settle: gate.settle,
          failures: () => gate.failedApplies,
        ),
  );

  var documentReadPending = false;
  var readingDocuments = false;
  void handleDocumentArrivals() {
    documentReadPending = true;
    if (readingDocuments) return;
    readingDocuments = true;
    tasks.start(() async {
      try {
        while (documentReadPending && !bridgeGone) {
          documentReadPending = false;
          final documents = await svc.deviceDocumentAnnouncements();
          if (bridgeGone) return;
          for (final document in documents) {
            handleEvent(document);
          }
        }
      } catch (error) {
        if (!bridgeGone) {
          devLog(
            () => 'xVeil[devices]: document replay failed (${error.runtimeType})',
          );
          deferred.requestReplay();
        }
      } finally {
        readingDocuments = false;
      }
    });
  }

  final sub = svc.deviceIncoming.listen((gm) {
    final e = DeviceSyncEvent.fromBody(gm.body);
    if (e == null) return;
    if (e.kind == DeviceSyncKind.identityDoc) {
      handleDocumentArrivals();
      return;
    }
    handleEvent(e);
  });
  // What this device posts takes its slot too — see
  // [deviceSyncOwnEventRidesGate] for why the gate must hear of it.
  final ownSub = svc.deviceOutgoing.listen((e) {
    // Consent has a durable storage floor already. This stream is emitted
    // before the group commit for contact updates, so it must not persist
    // an uncommitted floor.
    // Boot replay and verified incoming events still apply committed rows.
    if (e.kind == DeviceSyncKind.contactUp && e.key.startsWith('s:')) return;
    if (deviceSyncOwnEventRidesGate(e.kind)) {
      handleEvent(e, ownPrefsToken: ownPrefsTokens[e]);
    }
  });
  ref.onDispose(ownSub.cancel);
  // REPLAY THE FOLD, once, at start. The live stream only carries what
  // arrives while this bridge is listening, and an event can land any other
  // way — in a snapshot chunk while the app was busy, in a mailbox drain
  // before the providers were built, on a device that was simply off. The
  // event then sits in the folded device-sync state, visible to any probe,
  // and is never APPLIED: measured live as a sibling whose fold held the
  // contactUp for a freshly accepted contact while its contact list stayed
  // empty for good. The gate's watermarks make this idempotent — an event
  // the live stream already applied moves nothing.
  // Re-read the validated fold, rather than retrying a previously captured
  // event: the current membership, signatures and winner are rechecked.
  reloadDeferred = () => tasks.run(() async {
    if (bridgeGone) return;
    final folded = await svc.deviceSyncState(onDeferred: deferred.noteTimestamp);
    if (bridgeGone) return;
    for (final e in folded.values) {
      if (e.kind == DeviceSyncKind.identityDoc ||
          replaysClockDeferredDeviceState(e.kind)) {
        handleEvent(e);
      }
    }
  });
  tasks.start(() async {
    final folded = await svc.deviceSyncState(onDeferred: deferred.noteTimestamp);
    for (final e in folded.values) {
      handleEvent(e);
    }
  });
  ref.onDispose(sub.cancel);
});

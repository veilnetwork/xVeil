// Where a device-sync event goes to be applied, whoever brought it.
//
// Three parts of the app turn these events into local state: the device-sync
// bridge (contacts, settings, the call journal, read marks, identity
// documents), the group-service bridge (message mirrors) and the cloud service
// (cloud items). Each subscribes to the SAME stream of events arriving from
// the device group, and each carries its own idempotence — a
// [DeviceSyncApplyGate] with newest-wins per (kind, key), or a service-level
// upsert keyed by id.
//
// An offline archive is the same events by another road. Rather than teach the
// importer to write contacts and messages itself — a second answer to "which
// of these two devices is right", and the one thing this design set out not to
// have — it hands each event to the appliers that already exist. What arrives
// from a file is indistinguishable from what arrives from a sibling device,
// which is what makes "merge two devices offline" mean the same thing as
// "let two devices see each other".
//
// The registry is deliberately dumb: registration order is not significant,
// every applier sees every event, and each decides for itself what it handles.
// That is already true of the live path — the same event reaches all three
// listeners — so this adds a door, not a rule.

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/device_sync.dart';

/// A function that applies (or ignores) one event.
///
/// May return a future. The live stream ignores it — nobody is waiting there —
/// while an import awaits it, because a person is being told the merge is
/// done.
typedef DeviceSyncApply = FutureOr<void> Function(DeviceSyncEvent event);

/// An applier's promise that the work it QUEUED has finished.
///
/// Separate from the apply itself because the appliers that matter here queue:
/// [DeviceSyncApplyGate.offer] decides immediately and writes behind a
/// per-slot chain. Waiting for `apply` to return would wait for the decision,
/// which is not the thing the word "merged" claims.
typedef DeviceSyncSettle = Future<void> Function();

/// How many of an applier's queued writes THREW.
///
/// Settling says the queue is empty; it does not say the queue succeeded. A
/// gate that swallowed a disk error reported a finished merge with part of it
/// missing, and the only counter beside it — [DeviceSyncAppliers.unconfirmed] —
/// counts appliers that cannot report at all, which is a different fact
/// (report27 X06).
typedef DeviceSyncFailures = int Function();

class DeviceSyncAppliers {
  final List<DeviceSyncApply> _handlers = [];
  final Map<DeviceSyncApply, DeviceSyncSettle> _settles = {};
  final Map<DeviceSyncApply, DeviceSyncFailures> _failures = {};

  /// Register [apply]; the returned callback removes it again.
  ///
  /// [settle], when given, is awaited by [settleAll] — that is how an applier
  /// says "and my queued writes are done too". An applier without one is
  /// counted in [unconfirmed], so a caller can say so rather than imply a
  /// completeness nobody promised.
  ///
  /// Returning the remover rather than exposing an `unregister(fn)` keeps a
  /// provider's teardown honest: `ref.onDispose(appliers.register(...))` cannot
  /// be written in a way that removes somebody else's handler.
  void Function() register(
    DeviceSyncApply apply, {
    DeviceSyncSettle? settle,
    DeviceSyncFailures? failures,
  }) {
    _handlers.add(apply);
    if (settle != null) _settles[apply] = settle;
    if (failures != null) _failures[apply] = failures;
    return () {
      _handlers.remove(apply);
      _settles.remove(apply);
      _failures.remove(apply);
    };
  }

  /// Queued writes that threw, across every applier that counts them.
  ///
  /// Read AFTER [settleAll]: before it, the queues are still running.
  int get failedApplies {
    var total = 0;
    for (final count in List<DeviceSyncFailures>.of(_failures.values)) {
      total += count();
    }
    return total;
  }

  /// Appliers that cannot report when their queued work is finished.
  int get unconfirmed => _handlers.length - _settles.length;

  /// Wait for each applier, even if an earlier one could not settle.
  Future<void> settleAll() async {
    (Object, StackTrace)? firstFailure;
    for (final settle in List<DeviceSyncSettle>.of(_settles.values)) {
      try {
        await settle();
      } catch (error, stack) {
        firstFailure ??= (error, stack);
      }
    }
    if (firstFailure case (final error, final stack)) {
      Error.throwWithStackTrace(error, stack);
    }
  }

  /// How many appliers are listening.
  ///
  /// The importer reads this to say something true when nothing is: an import
  /// run before the bridges are wired would apply none of the merge and report
  /// success, which is the failure mode this exists to make visible.
  int get count => _handlers.length;

  /// Keep an import's original handlers and settlement callbacks together.
  /// Providers can deregister them when the active identity changes.
  DeviceSyncAppliers snapshot() => DeviceSyncAppliers()
    .._handlers.addAll(_handlers)
    .._settles.addAll(_settles)
    .._failures.addAll(_failures);

  /// Hand [event] to everyone, and wait for whatever they return.
  ///
  /// Iterates a copy: an applier that registers or removes one while handling
  /// an event would otherwise mutate the list being walked. Awaiting the
  /// returned futures is what keeps an import from racing ahead of the writes
  /// it is asking for — [settleAll] then covers the work that was queued
  /// rather than returned.
  Future<bool> deliver(
    DeviceSyncEvent event, {
    bool Function()? stillOurs,
  }) async {
    var delivered = false;
    for (final apply in List<DeviceSyncApply>.of(_handlers)) {
      if (stillOurs?.call() == false) break;
      await apply(event);
      delivered = true;
    }
    return delivered;
  }
}

/// One registry per app, so an importer can reach the appliers a bridge wired.
final deviceSyncAppliersProvider = Provider<DeviceSyncAppliers>(
  (ref) => DeviceSyncAppliers(),
);

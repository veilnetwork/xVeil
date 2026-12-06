import 'dart:async';

import 'convergence_oracle.dart';
import 'e2e_env.dart';

typedef ConvergenceSample = ({DeviceStateSnapshot a, DeviceStateSnapshot b});

/// Wait for two consecutive, unchanged agreeing snapshots. The observations
/// themselves are the evidence: never re-read a live device after the wait
/// and treat a different pair as if it were the one that met the condition.
/// A delivery receipt or another mirrored entry can be committed between
/// those reads, temporarily moving the devices out of agreement.
Future<ConvergenceSample> waitForConvergence(
  FutureOr<ConvergenceSample> Function() sample, {
  required String what,
  bool requireConversationAgreement = false,
  List<String>? expectedConversationMessageIds,
  Duration timeout = const Duration(minutes: 3),
  Duration interval = const Duration(milliseconds: 400),
}) async {
  ConvergenceSample? previous;
  String last = '(no observation recorded)';
  bool sameList(List<String> left, List<String> right) =>
      left.length == right.length &&
      Iterable<int>.generate(left.length).every((i) => left[i] == right[i]);

  bool unchanged(DeviceStateSnapshot left, DeviceStateSnapshot right) =>
      left.deviceGroupIdHex == right.deviceGroupIdHex &&
      left.bundleDigest == right.bundleDigest &&
      left.memberCount == right.memberCount &&
      left.epoch == right.epoch &&
      sameList(left.conversationMessageIds, right.conversationMessageIds);

  try {
    return await waitFor<ConvergenceSample>(
      () async {
        final ConvergenceSample current;
        try {
          current = await sample();
        } catch (_) {
          previous = null;
          rethrow;
        }
        final verdict = convergenceOf(
          current.a,
          current.b,
          requireConversationAgreement: requireConversationAgreement,
          expectedConversationMessageIds: expectedConversationMessageIds,
        );
        last = '${verdict.describe()}\n  ${current.a}\n  ${current.b}';
        if (!verdict.agree) {
          previous = null;
          return null;
        }
        final before = previous;
        previous = current;
        if (before == null ||
            !unchanged(before.a, current.a) ||
            !unchanged(before.b, current.b)) {
          last = 'Agreement observed; waiting for a stable repeat.\n$last';
          return null;
        }
        return current;
      },
      what: what,
      describe: () => last,
      timeout: timeout,
      interval: interval,
    );
  } on E2eTimeout catch (error) {
    // The generic wait samples a potentially expensive diagnostic only
    // periodically. Here the last observation is already available even
    // when the deadline is shorter than that reporting interval.
    throw E2eTimeout(what, error.elapsed, last, error.lastError);
  }
}

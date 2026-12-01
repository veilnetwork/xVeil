import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/veil_stack.dart';
import 'package:xveil/state/group_service_providers.dart';
import 'package:xveil/state/messaging.dart';
import 'package:xveil/state/multi_identity_session.dart';
import 'package:xveil/state/providers.dart';
import 'package:xveil/state/resume_reconnect.dart';

class _Stack extends Fake implements RealVeilStack {
  final attempts = <Completer<int>>[];

  @override
  Future<int> redialSeeds() {
    final attempt = Completer<int>();
    attempts.add(attempt);
    return attempt.future;
  }

  void release() {
    for (final attempt in attempts) {
      if (!attempt.isCompleted) attempt.complete(1);
    }
  }
}

class _Messaging extends Fake implements MessagingService {
  int drains = 0;

  @override
  void nudgeMailboxDrain() => drains++;
}

class _Session extends Fake implements MultiIdentitySession {
  _Session(this.stacks, this.services);

  final Map<String, _Stack> stacks;
  final Map<String, _Messaging> services;

  @override
  List<String> get labels => stacks.keys.toList();

  @override
  RealVeilStack? stackFor(String label) => stacks[label];

  @override
  MessagingService? messagingFor(String label) => services[label];
}

Future<void> _resumeAfterAbsence(WidgetTester tester) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
  await tester.pump(kResumeRedialAfter + const Duration(seconds: 1));
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  await tester.pump();
}

void main() {
  testWidgets(
    'online identities recover independently and retain a later resume',
    (tester) async {
      final a = _Stack(), b = _Stack();
      final messagesA = _Messaging(), messagesB = _Messaging();
      final container = ProviderContainer(
        overrides: [
          realStackProvider.overrideWith((_) => a),
          activeIdentityProvider.overrideWith((_) => 'a'),
          sessionProvider.overrideWith(
            (_) => _Session({'a': a, 'b': b}, {'a': messagesA, 'b': messagesB}),
          ),
          messagingServiceProvider.overrideWithValue(messagesA),
          groupServiceProvider.overrideWithValue(null),
        ],
      );
      try {
        container.read(resumeReconnectProvider);
        await _resumeAfterAbsence(tester);
        expect(a.attempts, hasLength(1));
        expect(b.attempts, hasLength(1));
        b.attempts.single.complete(1);
        await tester.pump();
        expect(messagesB.drains, 1);

        await _resumeAfterAbsence(tester);
        expect(a.attempts, hasLength(1));
        expect(b.attempts, hasLength(2));
        a.attempts.single.complete(1);
        await tester.pump();
        expect(a.attempts, hasLength(2));
        a.attempts.last.complete(1);
        b.attempts.last.complete(1);
        await tester.pump();
        expect(messagesA.drains, 1);
        expect(messagesB.drains, 2);
      } finally {
        container.dispose();
        a.release();
        b.release();
        await tester.pump();
      }
    },
  );

  testWidgets(
    'finishing a retired redial does not wake the replacement identity',
    (tester) async {
      final old = _Stack(), replacement = _Stack();
      final oldMessages = _Messaging(), newMessages = _Messaging();
      final container = ProviderContainer(
        overrides: [
          realStackProvider.overrideWith((_) => old),
          messagingServiceProvider.overrideWith(
            (ref) =>
                ref.watch(realStackProvider) == old ? oldMessages : newMessages,
          ),
          groupServiceProvider.overrideWithValue(null),
        ],
      );
      try {
        container.read(resumeReconnectProvider);
        await _resumeAfterAbsence(tester);
        container.read(realStackProvider.notifier).state = replacement;
        await _resumeAfterAbsence(tester);
        expect(replacement.attempts, hasLength(1));
        old.attempts.single.complete(1);
        await tester.pump();
        expect(newMessages.drains, 0);

        replacement.attempts.single.complete(1);
        await tester.pump();
        expect(newMessages.drains, 1);
      } finally {
        container.dispose();
        old.release();
        replacement.release();
        await tester.pump();
      }
    },
  );
}

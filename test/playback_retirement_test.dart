import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:veil_media/veil_media.dart';
import 'package:xveil/state/owned_playback.dart';
import 'package:xveil/state/providers.dart';
import 'package:xveil/state/screen_lock_controller.dart';
import 'package:xveil/state/voice_play_controller.dart';
import 'package:xveil/state/vnote_play_controller.dart';

import 'support/fake_hv_container.dart';

class _Player implements VoicePlayer {
  Completer<bool>? startGate;
  Completer<void>? speedGate, pauseGate, disposeGate;
  Completer<int>? positionGate;
  bool failPosition = false;
  int started = 0, disposed = 0, position = 0;
  @override
  Future<bool> start() async {
    started++;
    return await startGate?.future ?? true;
  }

  @override
  Future<void> pause() async => await pauseGate?.future;
  @override
  Future<void> resume() async {}
  @override
  Future<void> seekMs(int ms) async => position = ms;
  @override
  Future<void> setSpeed(double speed) async => await speedGate?.future;
  @override
  Future<int> positionMs() async {
    if (failPosition) throw StateError('position');
    return await positionGate?.future ?? position;
  }

  @override
  int get durationMs => 2000;
  @override
  bool get isPlaying => true;
  @override
  Future<void> dispose() async {
    disposed++;
    await disposeGate?.future;
  }
}

class _Frames implements VnoteFramePlayer {
  bool disposed = false;
  @override
  int get durationMs => 2000;
  @override
  Uint8List? audio() => Uint8List(1);
  @override
  VeilVideoFrame? frameAt(int ms) => null;
  @override
  void dispose() => disposed = true;
}

class _Harness {
  _Harness(this.video, this.players);
  final bool video;
  final List<_Player> players;
  final frames = <_Frames>[];
  Completer<VoicePlayer?>? factoryGate;
  int factories = 0;
  late final ProviderContainer c;
  Future<void> init() async {
    final storage = FakeHvContainer().storage();
    await storage.open(password: 'fixture', createIfMissing: true);
    await storage.storeFile('clip', Uint8List(1), name: 'clip');
    c = ProviderContainer(
      overrides: [
        singleSpaceStorageProvider.overrideWithValue(storage),
        vnoteFramePlayerFactoryProvider.overrideWithValue((_) {
          final f = _Frames();
          frames.add(f);
          return f;
        }),
        voicePlayerFactoryProvider.overrideWithValue((_) async {
          final n = factories++;
          return factoryGate != null && n == 0
              ? await factoryGate!.future
              : players[n];
        }),
      ],
    );
  }

  Future<void> toggle(String id) => video
      ? c.read(vnotePlayControllerProvider.notifier).toggle(id, 'clip')
      : c
            .read(voicePlayControllerProvider.notifier)
            .toggleBytes(id, Uint8List(1));
  void lock() {
    if (video) {
      c.read(vnotePlayControllerProvider.notifier).stopForPrivacy();
    } else {
      c.read(voicePlayControllerProvider.notifier).stopForPrivacy();
    }
  }

  String? get id => video
      ? c.read(vnotePlayControllerProvider).playingId
      : c.read(voicePlayControllerProvider).playingId;
  bool get paused => video
      ? c.read(vnotePlayControllerProvider).paused
      : c.read(voicePlayControllerProvider).paused;
  int get position => video
      ? c.read(vnotePlayControllerProvider).positionMs
      : c.read(voicePlayControllerProvider).positionMs;
}

void main() {
  test('cover rejects new and stale deferred claims', () async {
    final c = PlaybackCoordinator();
    final epoch = c.privacyEpoch;
    PlaybackClaim claim({Object? epoch}) =>
        c.acquire(revoke: () {}, drain: () async => true, privacyEpoch: epoch);
    final old = claim();
    expect(await c.waitForAdmission(old), isTrue);
    c.cover();
    expect(old.active, isFalse);
    expect(await c.waitForAdmission(claim()), isFalse);
    c.uncover();
    expect(await c.waitForAdmission(claim(epoch: epoch)), isFalse);
    expect(await c.waitForAdmission(claim()), isTrue);
  });

  for (final video in [false, true]) {
    testWidgets('alternating media joins previous native release ($video)', (
      tester,
    ) async {
      final old = _Player()..disposeGate = Completer<void>();
      final next = _Player();
      final h = _Harness(video, [old, next]);
      await h.init();
      try {
        await h.toggle('old');
        final pending = video
            ? h.c
                  .read(voicePlayControllerProvider.notifier)
                  .toggleBytes('next', Uint8List(1))
            : h.c
                  .read(vnotePlayControllerProvider.notifier)
                  .toggle('next', 'clip');
        await tester.pump();
        expect(h.id, isNull);
        expect(old.disposed, 1);
        expect(h.factories, 1);
        expect(next.started, 0);
        old.disposeGate!.complete();
        await pending;
        expect(next.started, 1);
        expect(h.id, isNull);
      } finally {
        h.c.dispose();
        await tester.pump();
      }
    });

    testWidgets(
      'screen cover retires and denies playback until unlock ($video)',
      (tester) async {
        final old = _Player(), next = _Player();
        final h = _Harness(video, [old, next]);
        await h.init();
        try {
          final lock = h.c.read(screenLockProvider.notifier);
          lock.rememberPassword('fixture');
          await h.toggle('old');
          expect(lock.guardBackgroundWindow(), isTrue);
          expect(h.c.read(screenLockProvider).locked, isTrue);
          expect(old.disposed, 1);
          expect(h.id, isNull);
          await h.toggle('blocked');
          expect(h.factories, 1);
          expect(h.id, isNull);
          expect(lock.tryUnlock('fixture'), isTrue);
          await h.toggle('next');
          expect(h.id, 'next');
          expect(next.started, 1);
        } finally {
          h.c.dispose();
          await tester.pump();
        }
      },
    );
  }
  for (final video in [false, true]) {
    testWidgets('lock retires player while native start is pending ($video)', (
      tester,
    ) async {
      final p = _Player()..startGate = Completer<bool>();
      final h = _Harness(video, [p]);
      await h.init();
      try {
        final opening = h.toggle('old');
        await tester.pump();
        expect(p.started, 1);
        h.lock();
        await opening;
        expect(p.disposed, 1);
        expect(h.id, isNull);
        if (video) expect(h.frames.single.disposed, isTrue);
        p.startGate!.complete(true);
        await tester.pump();
        expect(h.id, isNull);
      } finally {
        h.c.dispose();
        await tester.pump();
      }
    });

    testWidgets(
      'a lost factory reply is bounded and late player closed ($video)',
      (tester) async {
        final p = _Player();
        final h = _Harness(video, [p])..factoryGate = Completer<VoicePlayer?>();
        await h.init();
        try {
          final opening = h.toggle('old');
          await tester.pump();
          expect(h.factories, 1);
          await tester.pump(PlaybackAttempt.deadline);
          await opening;
          expect(h.id, isNull);
          if (video) expect(h.frames.single.disposed, isTrue);
          h.factoryGate!.complete(p);
          await tester.pump();
          expect(p.started, 0);
          expect(p.disposed, 1);
        } finally {
          h.c.dispose();
          await tester.pump();
        }
      },
    );

    testWidgets('late pause and poll cannot change replacement ($video)', (
      tester,
    ) async {
      final old = _Player(), next = _Player()..position = 700;
      final h = _Harness(video, [old, next]);
      await h.init();
      try {
        await h.toggle('old');
        old.positionGate = Completer<int>();
        await tester.pump(const Duration(milliseconds: 120));
        old.pauseGate = Completer<void>();
        final pause = h.toggle('old');
        await tester.pump();
        await h.toggle('new');
        await pause;
        expect(old.disposed, 1);
        expect(h.id, 'new');
        expect(h.paused, isFalse);
        await tester.pump(const Duration(milliseconds: 120));
        expect(h.position, 700);
        old.positionGate!.complete(100);
        old.pauseGate!.complete();
        await tester.pump();
        expect(h.position, 700);
        expect(h.paused, isFalse);
      } finally {
        h.c.dispose();
        await tester.pump();
      }
    });

    testWidgets(
      'failed position poll retires player rather than firing forever ($video)',
      (tester) async {
        final p = _Player();
        final h = _Harness(video, [p]);
        await h.init();
        try {
          await h.toggle('old');
          p.failPosition = true;
          await tester.pump(const Duration(milliseconds: 120));
          expect(h.id, isNull);
          expect(p.disposed, 1);
          if (video) expect(h.frames.single.disposed, isTrue);
        } finally {
          h.c.dispose();
          await tester.pump();
        }
      },
    );

    testWidgets(
      'new playback waits for actual old release, not timeout ($video)',
      (tester) async {
        final old = _Player()..disposeGate = Completer<void>(),
            next = _Player();
        final h = _Harness(video, [old, next]);
        await h.init();
        try {
          await h.toggle('old');
          final opening = h.toggle('new');
          await tester.pump(PlaybackAttempt.deadline);
          await opening;
          expect(h.id, isNull);
          expect(h.factories, 1);
          expect(next.started, 0);
          old.disposeGate!.complete();
          await tester.pump();
          await h.toggle('new');
          expect(h.id, 'new');
          expect(next.started, 1);
        } finally {
          h.c.dispose();
          await tester.pump();
        }
      },
    );
  }
}

import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:veil_media/veil_media.dart';
import 'package:xveil/state/mac_media_permissions.dart';
import 'package:xveil/state/voice_record_controller.dart';
import 'package:xveil/state/vnote_record_controller.dart';

class _Voice implements VoiceRecorder {
  bool failStart = false, failPoll = false, failStop = false;
  int starts = 0, disposals = 0, stops = 0;
  @override
  bool start() {
    starts++;
    if (failStart) throw StateError('start');
    return true;
  }

  @override
  double get level => 0;
  @override
  int get elapsedMs {
    if (failPoll) throw StateError('poll');
    return 0; // model a backend whose elapsed counter never advances
  }

  @override
  VoiceClip? stop({int waveformBars = 48}) {
    stops++;
    if (failStop) throw StateError('stop');
    return VoiceClip(bytes: Uint8List(1), durationMs: 1, waveform: [0]);
  }

  @override
  void dispose() => disposals++;
}

class _Video implements VnoteRecorder {
  bool failStart = false, failPoll = false, failStop = false;
  int starts = 0, disposals = 0, stops = 0;
  Completer<bool>? opening;
  @override
  Future<bool> start() async {
    starts++;
    if (failStart) throw StateError('start');
    return await opening?.future ?? true;
  }

  @override
  double get level => 0;
  @override
  int get elapsedMs => 0;
  @override
  VeilVideoFrame? frame() {
    if (failPoll) throw StateError('preview');
    return null;
  }

  @override
  VnoteClip? stop() {
    stops++;
    if (failStop) throw StateError('stop');
    return VnoteClip(bytes: Uint8List(1), durationMs: 1);
  }

  @override
  void dispose() => disposals++;
}

ProviderContainer _container({
  required _Voice voice,
  required _Video video,
  Completer<MediaPermissionStatus>? permission,
}) => ProviderContainer(
  overrides: [
    voiceRecorderFactoryProvider.overrideWithValue(() => voice),
    vnoteRecorderFactoryProvider.overrideWithValue(() => video),
    micPermissionProvider.overrideWithValue(
      () => permission?.future ?? Future.value(MediaPermissionStatus.allowed),
    ),
    cameraPermissionProvider.overrideWithValue(
      () async => MediaPermissionStatus.allowed,
    ),
  ],
);

void main() {
  for (final videoNote in [false, true]) {
    for (final action in ['cancel', 'stop', 'dispose']) {
      test('permission reply cannot revive $videoNote after $action', () async {
        final voice = _Voice(), video = _Video();
        final permission = Completer<MediaPermissionStatus>();
        final c = _container(
          voice: voice,
          video: video,
          permission: permission,
        );
        final ctrl = c.read(voiceRecordControllerProvider.notifier);
        final vctrl = c.read(vnoteRecordControllerProvider.notifier);
        final pending = videoNote ? vctrl.start() : ctrl.start();
        if (action == 'dispose') {
          c.dispose();
        } else {
          addTearDown(c.dispose);
          if (videoNote) {
            action == 'cancel' ? vctrl.cancel() : vctrl.stop();
          } else {
            action == 'cancel' ? ctrl.cancel() : ctrl.stop();
          }
        }
        // The UI is no longer waiting even if the OS has not answered yet.
        await pending;
        permission.complete(MediaPermissionStatus.allowed);
        await pumpEventQueue();
        expect(voice.starts, 0);
        expect(video.starts, 0);
      });
    }
    for (final failure in ['start', 'poll', 'stop']) {
      test('recorder $videoNote failure $failure disposes and reports', () {
        fakeAsync((time) {
          final voice = _Voice()
            ..failStart = failure == 'start'
            ..failPoll = failure == 'poll'
            ..failStop = failure == 'stop';
          final video = _Video()
            ..failStart = failure == 'start'
            ..failPoll = failure == 'poll'
            ..failStop = failure == 'stop';
          final c = _container(voice: voice, video: video);
          try {
            final ctrl = c.read(voiceRecordControllerProvider.notifier);
            final vctrl = c.read(vnoteRecordControllerProvider.notifier);
            unawaited(videoNote ? vctrl.start() : ctrl.start());
            time.flushMicrotasks();
            if (failure == 'poll') {
              time.elapse(const Duration(milliseconds: 100));
            }
            if (failure == 'stop') {
              expect(videoNote ? vctrl.stop() : ctrl.stop(), isNull);
            }
            if (videoNote) {
              expect(
                c.read(vnoteRecordControllerProvider).phase,
                VnoteRecordPhase.error,
              );
              expect(video.disposals, 1);
              expect(vctrl.preview.value, isNull);
            } else {
              expect(
                c.read(voiceRecordControllerProvider).phase,
                VoiceRecordPhase.error,
              );
              expect(voice.disposals, 1);
            }
            expect(time.periodicTimerCount, 0);
          } finally {
            c.dispose();
          }
        });
      });
    }

    test('real time cap ends stalled elapsed counter (video=$videoNote)', () {
      fakeAsync((time) {
        final voice = _Voice(), video = _Video();
        final c = _container(voice: voice, video: video);
        try {
          final ctrl = c.read(voiceRecordControllerProvider.notifier);
          final vctrl = c.read(vnoteRecordControllerProvider.notifier);
          unawaited(videoNote ? vctrl.start() : ctrl.start());
          time.flushMicrotasks();
          time.elapse(
            videoNote
                ? VnoteRecordController.maxDuration
                : VoiceRecordController.maxDuration,
          );
          expect(
            videoNote ? vctrl.takeAutoStopped() : ctrl.takeAutoStopped(),
            isNotNull,
          );
          expect(
            videoNote ? vctrl.takeAutoStopped() : ctrl.takeAutoStopped(),
            isNull,
          );
          expect(videoNote ? video.disposals : voice.disposals, 1);
          expect(time.periodicTimerCount, 0);
        } finally {
          c.dispose();
        }
      });
    });
  }

  test(
    'video camera start never answers: timeout discards and cannot revive',
    () {
      fakeAsync((time) {
        final video = _Video()..opening = Completer<bool>();
        final c = _container(voice: _Voice(), video: video);
        try {
          final ctrl = c.read(vnoteRecordControllerProvider.notifier);
          var done = false;
          unawaited(ctrl.start().then((_) => done = true));
          time.flushMicrotasks();
          expect(
            c.read(vnoteRecordControllerProvider).phase,
            VnoteRecordPhase.preparing,
          );
          time.elapse(VnoteRecordController.startDeadline);
          expect(done, isTrue);
          expect(video.disposals, 1);
          expect(
            c.read(vnoteRecordControllerProvider).phase,
            VnoteRecordPhase.error,
          );
          video.opening!.complete(true);
          time.flushMicrotasks();
          expect(
            c.read(vnoteRecordControllerProvider).phase,
            VnoteRecordPhase.error,
          );
          expect(time.periodicTimerCount, 0);
        } finally {
          c.dispose();
        }
      });
    },
  );
}

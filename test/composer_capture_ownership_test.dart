import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:veil_media/veil_media.dart' show VeilVideoFrame;
import 'package:xveil/features/chat/chat_screen.dart' show MessageComposer;
import 'package:xveil/features/chat/custom_emoji_controller.dart';
import 'package:xveil/l10n/app_localizations.dart';
import 'package:xveil/state/mac_media_permissions.dart';
import 'package:xveil/state/voice_record_controller.dart';
import 'package:xveil/state/vnote_record_controller.dart';

class _Voice implements VoiceRecorder {
  bool disposed = false;
  int elapsed = 0;
  @override
  bool start() => true;
  @override
  int get elapsedMs => elapsed;
  @override
  double get level => 0;
  @override
  VoiceClip? stop({int waveformBars = 48}) =>
      VoiceClip(bytes: Uint8List(1), durationMs: 1, waveform: [0]);
  @override
  void dispose() => disposed = true;
}

class _Video implements VnoteRecorder {
  bool disposed = false;
  int elapsed = 0;
  @override
  Future<bool> start() async => true;
  @override
  int get elapsedMs => elapsed;
  @override
  double get level => 0;
  @override
  VeilVideoFrame? frame() => null;
  @override
  VnoteClip? stop() => VnoteClip(bytes: Uint8List(1), durationMs: 1);
  @override
  void dispose() => disposed = true;
}

class _Harness {
  _Harness({this.prompt});
  final Completer<MediaPermissionStatus>? prompt;
  final voices = <_Voice>[];
  final videos = <_Video>[];
  final sent = <String>[];
  final navigator = GlobalKey<NavigatorState>();
  final aInput = CustomEmojiEditingController(),
      bInput = CustomEmojiEditingController();
  final aFocus = FocusNode(), bFocus = FocusNode();
  late final ProviderContainer container = ProviderContainer(
    overrides: [
      voiceRecorderFactoryProvider.overrideWithValue(() {
        final rec = _Voice();
        voices.add(rec);
        return rec;
      }),
      vnoteRecorderFactoryProvider.overrideWithValue(() {
        final rec = _Video();
        videos.add(rec);
        return rec;
      }),
      micPermissionProvider.overrideWithValue(
        () => prompt?.future ?? Future.value(MediaPermissionStatus.allowed),
      ),
      cameraPermissionProvider.overrideWithValue(
        () async => MediaPermissionStatus.allowed,
      ),
    ],
  );

  Widget composer(String name, {Key? key, bool reuseInput = false}) =>
      MessageComposer(
        key: key ?? ValueKey(name),
        controller: name == 'b' && !reuseInput ? bInput : aInput,
        focusNode: name == 'b' && !reuseInput ? bFocus : aFocus,
        hint: name,
        recordingScope: name,
        onSend: () {},
        onVoice: (_) => sent.add('$name-voice'),
        onVideoNote: (_) => sent.add('$name-video'),
      );

  Widget app(Widget home) => UncontrolledProviderScope(
    container: container,
    child: MaterialApp(
      navigatorKey: navigator,
      localizationsDelegates: AppL10n.localizationsDelegates,
      supportedLocales: AppL10n.supportedLocales,
      home: Scaffold(body: home),
    ),
  );

  Future<void> dispose(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    container.dispose();
    aInput.dispose();
    bInput.dispose();
    aFocus.dispose();
    bFocus.dispose();
  }
}

void main() {
  testWidgets('attachment menu can start voice after its popup closes', (
    tester,
  ) async {
    final h = _Harness();
    try {
      await tester.pumpWidget(h.app(h.composer('a')));
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey('composer-attachment-button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(
          ListTile,
          AppL10n.of(
            tester.element(find.byType(ListTile).first),
          ).chatVoiceTooltip,
        ),
      );
      await tester.pumpAndSettle();
      expect(h.voices, hasLength(1));
      expect(
        h.container.read(voiceRecordControllerProvider).isRecording,
        isTrue,
      );
    } finally {
      await h.dispose(tester);
    }
  });
  for (final video in [false, true]) {
    final key = ValueKey(video ? 'composer-video-note' : 'composer-voice-note');
    testWidgets(
      'two composers cannot consume each other recording (video=$video)',
      (tester) async {
        final h = _Harness();
        try {
          await tester.pumpWidget(
            h.app(Column(children: [h.composer('a'), h.composer('b')])),
          );
          await tester.pump();
          Finder button(String name) => find.descendant(
            of: find.byKey(ValueKey(name)),
            matching: find.byKey(key),
          );
          await tester.tap(button('a'));
          await tester.pump();
          expect(button('a'), findsNothing);
          expect(button('b'), findsOneWidget);
          final foreign = Object();
          if (video) {
            final ctrl = h.container.read(
              vnoteRecordControllerProvider.notifier,
            );
            expect(ctrl.stop(), isNull);
            expect(ctrl.stop(owner: foreign), isNull);
            ctrl.cancel(owner: foreign);
            expect(h.videos.first.disposed, isFalse);
          } else {
            final ctrl = h.container.read(
              voiceRecordControllerProvider.notifier,
            );
            expect(ctrl.stop(), isNull);
            expect(ctrl.stop(owner: foreign), isNull);
            ctrl.cancel(owner: foreign);
            expect(h.voices.first.disposed, isFalse);
          }
          await tester.tap(button('b'));
          await tester.pump();
          expect(
            video ? h.videos.first.disposed : h.voices.first.disposed,
            isTrue,
          );
          expect(button('a'), findsOneWidget);
          expect(button('b'), findsNothing);
          if (video) {
            h.videos.last.elapsed =
                VnoteRecordController.maxDuration.inMilliseconds;
          } else {
            h.voices.last.elapsed =
                VoiceRecordController.maxDuration.inMilliseconds;
          }
          await tester.pump(const Duration(milliseconds: 100));
          expect(h.sent, [video ? 'b-video' : 'b-voice']);
          await tester.pump(const Duration(milliseconds: 100));
          expect(h.sent, hasLength(1));
        } finally {
          await h.dispose(tester);
        }
      },
    );

    testWidgets('covering chat retires its active recording (video=$video)', (
      tester,
    ) async {
      final h = _Harness();
      try {
        await tester.pumpWidget(h.app(h.composer('a')));
        await tester.pump();
        await tester.tap(find.byKey(key));
        await tester.pump();
        unawaited(
          h.navigator.currentState!.push(
            MaterialPageRoute<void>(
              builder: (_) => Scaffold(body: h.composer('b')),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          video ? h.videos.single.disposed : h.voices.single.disposed,
          isTrue,
        );
        expect(find.byKey(key), findsOneWidget);
        expect(h.sent, isEmpty);
      } finally {
        await h.dispose(tester);
      }
    });

    testWidgets(
      'replacing destination retires pending permission (video=$video)',
      (tester) async {
        final h = _Harness(prompt: Completer<MediaPermissionStatus>());
        final scope = ValueNotifier('a');
        try {
          await tester.pumpWidget(
            h.app(
              ValueListenableBuilder<String>(
                valueListenable: scope,
                builder: (_, name, _) => h.composer(
                  name,
                  key: const ValueKey('slot'),
                  reuseInput: true,
                ),
              ),
            ),
          );
          await tester.pump();
          await tester.tap(find.byKey(key));
          await tester.pump();
          scope.value = 'b';
          await tester.pump();
          h.prompt!.complete(MediaPermissionStatus.allowed);
          await tester.pump();
          expect(h.voices, isEmpty);
          expect(h.videos, isEmpty);
          expect(h.sent, isEmpty);
          expect(find.byKey(key), findsOneWidget);
        } finally {
          await h.dispose(tester);
          scope.dispose();
        }
      },
    );
  }
}

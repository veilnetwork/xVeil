import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/bounded_file.dart';
import 'package:xveil/domain/media_object.dart';
import 'package:xveil/features/common/attachment_image.dart';

// 200×100 RGB PNG.
const _photo =
    'iVBORw0KGgoAAAANSUhEUgAAAMgAAABkCAIAAABM5OhcAAABG0lEQVR4nO3SQQkAIADAQDOZyUzmtYRD'
    'kIMLsMfGnguuG88L+JKxSBiLhLFIGIuEsUgYi4SxSBiLhLFIGIuEsUgYi4SxSBiLhLFIGIuEsUgYi4Sx'
    'SBiLhLFIGIuEsUgYi4SxSBiLhLFIGIuEsUgYi4SxSBiLhLFIGIuEsUgYi4SxSBiLhLFIGIuEsUgYi4Sx'
    'SBiLhLFIGIuEsUgYi4SxSBiLhLFIGIuEsUgYi4SxSBiLhLFIGIuEsUgYi4SxSBiLhLFIGIuEsUgYi4Sx'
    'SBiLhLFIGIuEsUgYi4SxSBiLhLFIGIuEsUgYi4SxSBiLhLFIGIuEsUgYi4SxSBiLhLFIGIuEsUgYi4Sx'
    'SBiLhLFIGIuEsUgYi4SxSBiLxAGul5LWXDHatgAAAABJRU5ErkJggg==';

// A 8000×5001 PNG header with only its first scanline. The dimensions are
// readable, but the rest of the bitmap must never be requested from the codec.
const _oversize =
    'iVBORw0KGgoAAAANSUhEUgAAH0AAABOJCAAAAADS3dcgAAAAHElEQVR4nO3BAQEA'
    'AACAkP6v7ggKAAAAAAAAAGgfQQABwNe7owAAAABJRU5ErkJggg==';

Future<ImageInfo> _firstFrame(WidgetTester tester, {bool fresh = false}) async {
  final finder = find.byType(Image);
  final provider = tester.widget<Image>(finder).image;
  final configuration = createLocalImageConfiguration(tester.element(finder));
  if (fresh) await provider.evict(configuration: configuration);
  final stream = provider.resolve(configuration);
  final first = Completer<ImageInfo>();
  final listener = ImageStreamListener(
    (frame, _) {
      if (first.isCompleted) {
        frame.dispose();
      } else {
        first.complete(frame);
      }
    },
    onError: (error, stack) {
      if (!first.isCompleted) first.completeError(error, stack);
    },
  );
  stream.addListener(listener);
  try {
    return await first.future.timeout(const Duration(seconds: 5));
  } finally {
    stream.removeListener(listener);
  }
}

Future<void> _show(WidgetTester tester, Widget image) => tester.pumpWidget(
  MaterialApp(
    home: Scaffold(body: Center(child: image)),
  ),
);

void main() {
  testWidgets('a preview fits its decode budget and keeps its aspect ratio', (
    tester,
  ) async {
    await _show(
      tester,
      AttachmentImage.memory(base64Decode(_photo), width: 90, height: 80),
    );
    final size = await tester.runAsync(() async {
      final frame = await _firstFrame(tester);
      try {
        return (frame.image.width, frame.image.height);
      } finally {
        frame.dispose();
      }
    });
    expect(size, (90, 45));
  });

  testWidgets('oversized source dimensions are refused before pixel decode', (
    tester,
  ) async {
    await _show(
      tester,
      AttachmentImage.inline(_oversize, width: 90, height: 80),
    );
    await tester.runAsync(
      () => expectLater(
        _firstFrame(tester),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            'Image dimensions out of bounds',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.broken_image_outlined), findsOneWidget);
  });

  testWidgets('invalid inline data produces the same preview fallback', (
    tester,
  ) async {
    await _show(
      tester,
      AttachmentImage.inline('%here%', width: 90, height: 80),
    );
    await tester.runAsync(
      () => expectLater(_firstFrame(tester), throwsFormatException),
    );
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.broken_image_outlined), findsOneWidget);
  });

  testWidgets('local file previews respect the encoded-size limit', (
    tester,
  ) async {
    final dir = Directory.systemTemp.createTempSync('attachment-preview-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/large.png');
    final handle = file.openSync(mode: FileMode.writeOnly);
    handle.truncateSync(kInlineImageMaxBytes + 1);
    handle.closeSync();

    await _show(tester, AttachmentImage.file(file));
    await tester.runAsync(
      () => expectLater(
        _firstFrame(tester, fresh: true),
        throwsA(isA<FileReadLimitExceeded>()),
      ),
    );
    await tester.pumpAndSettle();
  });
}

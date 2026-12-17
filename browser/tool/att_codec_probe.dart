// Does an INLINE attachment survive the shipped channel codec?
//
// A stand stage that attached bytes to a channel row broke the whole channel read, and
// the cause was never established. An earlier explanation - that the encoder emits v=2
// with the legacy 'att' while the decoder refuses it - was wrong and withdrawn.
//
// The real cause, found by asking the codec: the legacy inline shape requires
// POSITIVE width and height (media_object.dart:77-83), so it is IMAGE-shaped. A file
// with no dimensions encodes as v=1 + att with w=0,h=0 and the decoder refuses it,
// which fails the whole channel read rather than just that row.
//
// ignore_for_file: avoid_relative_lib_imports
import 'dart:convert';

import '../../lib/domain/group_message.dart';
import '../../lib/domain/media_object.dart';

void show(String label, MediaObject att) {
  final clear = GroupMessageCleartext(body: 'Второе', attachment: att).encode();
  final back = GroupMessageCleartext.decode(clear);
  print('$label -> ${utf8.decode(clear)}');
  print(
    '  decoded=${back != null}'
    '${back == null ? '' : ' name=${back.attachment?.name} inline=${back.attachment?.inlinePreviewB64}'}',
  );
}

void main() {
  show(
    'file, no dimensions',
    MediaObject(
      kind: 'file',
      name: 'kanal.bin',
      mimeType: 'application/octet-stream',
      size: 4,
      inlinePreviewB64: base64Encode([1, 2, 3, 4]),
    ),
  );
  show(
    'image, with dimensions',
    MediaObject(
      kind: 'image',
      name: 'pic.png',
      mimeType: 'image/png',
      width: 2,
      height: 2,
      inlinePreviewB64: base64Encode([1, 2, 3, 4]),
    ),
  );
}
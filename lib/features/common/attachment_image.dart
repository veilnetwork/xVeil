import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../core/bounded_file.dart';
import '../../domain/media_object.dart';

/// Same source-pixel ceiling as photo imports and cloud previews. Compressed
/// size alone gives no bound on a decoder's working memory.
const kAttachmentPreviewMaxPixels = 40000000;

/// Display a bounded preview of an attachment. The original bytes remain
/// available to save or open separately.
class AttachmentImage extends StatelessWidget {
  AttachmentImage.memory(
    Uint8List bytes, {
    super.key,
    this.fit,
    this.filterQuality = FilterQuality.medium,
    this.errorBuilder,
    int width = 4096,
    int height = 4096,
  }) : _image = _AttachmentImageProvider(bytes, width, height);

  AttachmentImage.inline(
    String base64, {
    super.key,
    this.fit,
    this.errorBuilder,
    required int width,
    required int height,
  }) : filterQuality = FilterQuality.medium,
       _image = _AttachmentImageProvider(base64, width, height);

  AttachmentImage.file(File file, {super.key, this.fit, this.errorBuilder})
    : filterQuality = FilterQuality.medium,
      _image = _AttachmentImageProvider(file, 4096, 4096);

  final _AttachmentImageProvider _image;
  final BoxFit? fit;
  final FilterQuality filterQuality;
  final ImageErrorWidgetBuilder? errorBuilder;

  @override
  Widget build(BuildContext context) => Image(
    image: _image,
    fit: fit,
    filterQuality: filterQuality,
    gaplessPlayback: true,
    errorBuilder:
        errorBuilder ??
        (_, _, _) => const Center(child: Icon(Icons.broken_image_outlined)),
  );
}

class _AttachmentImageProvider extends ImageProvider<_AttachmentImageProvider> {
  const _AttachmentImageProvider(this.source, this.width, this.height);

  final Object source;
  final int width, height;

  @override
  Future<_AttachmentImageProvider> obtainKey(
    ImageConfiguration configuration,
  ) => SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
    _AttachmentImageProvider key,
    ImageDecoderCallback decode,
  ) => MultiFrameImageStreamCompleter(codec: key._codec(decode), scale: 1);

  Future<ui.Codec> _codec(ImageDecoderCallback decode) async {
    final bytes = switch (source) {
      Uint8List bytes => bytes,
      File file => await readFileBytesBounded(
        file,
        maxBytes: kInlineImageMaxBytes,
      ),
      String text when text.length <= ((kInlineImageMaxBytes + 2) ~/ 3) * 4 =>
        base64Decode(text),
      _ => throw const FileReadLimitExceeded(kInlineImageMaxBytes),
    };
    if (bytes.length > kInlineImageMaxBytes) {
      throw const FileReadLimitExceeded(kInlineImageMaxBytes);
    }
    return decode(
      await ui.ImmutableBuffer.fromUint8List(bytes),
      getTargetSize: (w, h) {
        if (w <= 0 || h <= 0 || w > kAttachmentPreviewMaxPixels ~/ h) {
          throw const FormatException('Image dimensions out of bounds');
        }
        final scale = math.min(1.0, math.min(width / w, height / h));
        return ui.TargetImageSize(
          width: math.max(1, (w * scale).floor()),
          height: math.max(1, (h * scale).floor()),
        );
      },
    );
  }

  @override
  bool operator ==(Object other) =>
      other is _AttachmentImageProvider &&
      (source is String
          ? other.source == source
          : identical(other.source, source)) &&
      other.width == width &&
      other.height == height;

  @override
  int get hashCode => Object.hash(
    source is String ? source : identityHashCode(source),
    width,
    height,
  );
}

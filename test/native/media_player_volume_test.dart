import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:veil_media/veil_media.dart';

void main() {
  // Only run against an explicitly selected, qualified native library; do not
  // pass by accidentally loading an older release from the host.
  final selected = Platform.environment['VEIL_MEDIA_DYLIB'];
  test(
    'real native player accepts per-player gain and rejects invalid values',
    () {
      // One 20 ms Opus silence packet. No microphone or speaker is started.
      final bytes = Uint8List(23);
      bytes.setAll(0, 'VOP1'.codeUnits);
      bytes[4] = 1;
      bytes[5] = 1;
      final data = ByteData.sublistView(bytes);
      data.setUint32(6, 48000, Endian.little);
      data.setUint32(10, 20, Endian.little);
      data.setUint32(14, 1, Endian.little);
      data.setUint16(18, 3, Endian.little);
      bytes.setAll(20, [0xf8, 0xff, 0xfe]);
      final player = VeilAudioPlayer.create(bytes);
      expect(player, isNotNull);
      try {
        expect(player!.supportsVolume, isTrue);
        expect(player.setVolume(0), isTrue);
        expect(player.setVolume(0.25), isTrue);
        expect(player.setVolume(1), isTrue);
        expect(player.setVolume(-1), isFalse);
        expect(player.setVolume(double.nan), isFalse);
        expect(player.setVolume(2), isFalse);
        expect(player.setSpeed(1.5), isTrue);
        expect(player.setSpeed(double.nan), isFalse);
      } finally {
        player?.dispose();
      }
    },
    skip: selected == null
        ? 'set VEIL_MEDIA_DYLIB to a current native engine'
        : null,
  );
}

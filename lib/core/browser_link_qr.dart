import 'dart:convert';

import 'package:crypto/crypto.dart';

/// Split the original ASCII URI without decoding its percent escapes.
/// The digest separates concurrent transfers. The full signed grant must still
/// be verified by the receiving device after reassembly.
List<String> browserLinkFrames(String uri) {
  const size = 480;
  if (!uri.startsWith('veil:xveil-device?v=1&') ||
      uri.length > 30038 ||
      uri.contains(RegExp(r'[^!-~]'))) {
    return const [];
  }
  final digest = sha256.convert(ascii.encode(uri)).toString();
  final count = (uri.length + size - 1) ~/ size;
  return List.generate(count, (i) {
    final end = i == count - 1 ? uri.length : (i + 1) * size;
    return 'veil:link-qr1:$digest:$i:$count:${uri.substring(i * size, end)}';
  }, growable: false);
}

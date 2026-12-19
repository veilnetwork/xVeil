import 'dart:convert';

import 'package:characters/characters.dart';

bool validReactionEmoji(String value) =>
    value.isNotEmpty &&
    utf8.encode(value).length <= 64 &&
    value.characters.length == 1 &&
    !RegExp(r'[\p{Cc}\p{Bidi_Control}]', unicode: true).hasMatch(value) &&
    RegExp(
      // Flutter 3.44's Linux analyzer rejects Extended_Pictographic even
      // though Dart and Chrome support it. See reaction_value_test.dart.
      // ignore: valid_regexps
      r'[\p{Extended_Pictographic}\p{Regional_Indicator}\u20e3]',
      unicode: true,
    ).hasMatch(value);

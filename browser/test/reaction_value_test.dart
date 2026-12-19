import 'package:flutter_test/flutter_test.dart';
import 'package:xveil_browser/reaction_value.dart';

void main() {
  test('one emoji can include modifiers, flags or joined characters', () {
    for (final emoji in ['🧑🏽‍💻', '🇦🇲', '❤️', '1️⃣']) {
      expect(validReactionEmoji(emoji), isTrue);
    }
    for (final text in ['', 'hi', '👍👍', '👍\u202e', '🔥\n']) {
      expect(validReactionEmoji(text), isFalse);
    }
  });
}

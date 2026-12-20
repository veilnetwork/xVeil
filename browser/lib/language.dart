import 'dart:js_interop';

import 'package:flutter/foundation.dart';

@JS('xveilLanguage')
external JSString _browserLanguage([JSString language]);

final language = ValueNotifier<String>('ru');

void loadLanguage() {
  language.value = _browserLanguage().toDart;
}

void selectLanguage(String code) {
  language.value = _browserLanguage(code.toJS).toDart;
}

String ui(String ru, String en) => language.value == 'en' ? en : ru;

// Retain both variants for asynchronous status messages. Switching languages
// must not require reopening the session or repeating a network operation.
class UiMessage {
  const UiMessage(this.ru, this.en);
  final String ru;
  final String en;
  String get text => ui(ru, en);
}

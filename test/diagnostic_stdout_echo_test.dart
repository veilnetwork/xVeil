import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/log.dart';

class _FakeSink implements IOSink {
  final completion = Completer<void>();
  final lines = <String>[];
  bool failWrite = false;

  @override
  Future<void> get done => completion.future;

  @override
  void writeln([Object? object = '']) {
    if (failWrite) throw StateError('console gone');
    lines.add(object.toString());
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('failure to open an optional diagnostic console is isolated', () {
    var opens = 0;
    final echo = DiagnosticStdoutEcho(() {
      opens++;
      throw StateError('no console');
    });
    echo.write('first');
    echo.write('second');
    expect(opens, 1);
  });

  test('a synchronous console write failure retires only the echo', () {
    final sink = _FakeSink();
    final echo = DiagnosticStdoutEcho(() => sink);
    echo.write('first');
    sink.failWrite = true;
    echo.write('second');
    sink.failWrite = false;
    echo.write('third');
    expect(sink.lines, ['first']);
  });

  test(
    'asynchronous console failure is observed before later writes',
    () async {
      final sink = _FakeSink();
      final echo = DiagnosticStdoutEcho(() => sink);
      echo.write('first');
      sink.completion.completeError(StateError('pipe closed'));
      await Future<void>(() {});
      echo.write('second');
      expect(sink.lines, ['first']);
    },
  );

  test('a healthy console receives every line', () {
    final sink = _FakeSink();
    final echo = DiagnosticStdoutEcho(() => sink);
    echo.write('first');
    echo.write('second');
    expect(sink.lines, ['first', 'second']);
  });
}

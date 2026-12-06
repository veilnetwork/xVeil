import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/domain/inline_custom_emoji.dart';
import 'package:xveil/state/message_forwarding.dart';
import 'package:xveil/state/messaging_core.dart';

final _source = NodeId.fromHex('11' * 32);
final _own = NodeId.fromHex('22' * 32);
final _target = NodeId.fromHex('33' * 32);
final _originalAuthor = NodeId.fromHex('44' * 32);

Message _message(
  String id, {
  bool file = false,
  bool outgoing = false,
  String? author,
  String? forwardedFrom,
}) => Message(
  id: id,
  conversationId: _source.hex,
  direction: outgoing ? MessageDirection.outgoing : MessageDirection.incoming,
  body: id,
  timestamp: DateTime.utc(2026),
  fileId: file ? 'file-$id' : null,
  author: author,
  forwardedFrom: forwardedFrom,
);

class _Sender implements MessagingService {
  final calls = <(String, String?, NodeId?)>[];
  final outcomes = <String, ({bool retained, bool sent, bool throws})>{};
  final heldFiles = <String>{};
  Completer<void>? firstSend;

  @override
  Future<bool> sendText(
    NodeId dst,
    String text, {
    String? replyToId,
    String? forwardedFrom,
    List<InlineCustomEmoji> customEmoji = const [],
    void Function()? onStored,
  }) async {
    calls.add((text, forwardedFrom, dst));
    final result = outcomes[text]!;
    if (result.retained) onStored?.call();
    if (calls.length == 1 && firstSend != null) await firstSend!.future;
    if (result.throws) throw StateError('failure');
    return result.sent;
  }

  @override
  Future<void> saveNote(
    String text, {
    String? replyToId,
    String? forwardedFrom,
    List<InlineCustomEmoji> customEmoji = const [],
    void Function()? onStored,
  }) async {
    calls.add((text, forwardedFrom, null));
    final result = outcomes[text]!;
    if (result.retained) onStored?.call();
    if (result.throws) throw StateError('failure');
  }

  @override
  Future<bool> saveFileNoteRef(
    Message m, {
    String? forwardedFrom,
    void Function()? onStored,
  }) async {
    calls.add((m.id, forwardedFrom, null));
    final held = heldFiles.contains(m.id);
    if (held) onStored?.call();
    if (m.id == 'file-after-store') throw StateError('later failure');
    return held;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<MessageForwardReport> _forward(
  _Sender sender,
  List<Message> messages, {
  NodeId? target,
  bool Function()? current,
}) => forwardMessages(
  messaging: sender,
  messages: messages,
  target: target ?? _target,
  saved: _own,
  sourcePeerHex: _source.hex,
  ownHex: _own.hex,
  current: current ?? () => true,
);

const _accepted = (retained: true, sent: true, throws: false);
const _refused = (retained: false, sent: false, throws: false);
const _unconfirmed = (retained: true, sent: false, throws: false);
const _afterStore = (retained: true, sent: false, throws: true);
const _beforeStore = (retained: false, sent: false, throws: true);

void main() {
  test(
    'mixed outcomes retain only actual rows and preserve attribution order',
    () async {
      final sender = _Sender()
        ..outcomes.addAll({
          'a': _accepted,
          'b': _refused,
          'c': _unconfirmed,
          'd': _afterStore,
          'e': _beforeStore,
          'f': _accepted,
        });
      final report = await _forward(sender, [
        _message('a', outgoing: true),
        _message('b', author: _originalAuthor.hex),
        _message('c', forwardedFrom: _originalAuthor.hex),
        _message('skip-file', file: true),
        _message('d'),
        _message('e'),
        _message('f'),
      ]);
      expect(report.retainedIds, {'a', 'c', 'd', 'f'});
      expect(report.unconfirmed, 2);
      expect(report.total, 7);
      expect(report.complete, isFalse);
      expect(sender.calls.map((c) => c.$1), ['a', 'b', 'c', 'd', 'e', 'f']);
      expect(sender.calls[0], ('a', _own.hex, _target));
      expect(sender.calls[1], ('b', _originalAuthor.hex, _target));
      expect(sender.calls[2], ('c', _originalAuthor.hex, _target));
      expect(sender.calls[3], ('d', _source.hex, _target));
    },
  );

  test(
    'saved messages count local writes and only existing file references',
    () async {
      final sender = _Sender()
        ..outcomes.addAll({
          'note': _accepted,
          'refused': _refused,
          'after-store': _afterStore,
        })
        ..heldFiles.addAll(['held', 'file-after-store']);
      final report = await _forward(sender, [
        _message('note'),
        _message('refused'),
        _message('after-store'),
        _message('held', file: true),
        _message('file-after-store', file: true),
        _message('missing', file: true),
      ], target: _own);
      expect(report.retainedIds, {
        'note',
        'after-store',
        'held',
        'file-after-store',
      });
      expect(report.unconfirmed, 0);
      expect(report.retained, 4);
      expect(report.total, 6);
      expect(sender.calls.every((c) => c.$3 == null), isTrue);
    },
  );

  test('identity or chat retirement stops before the next item', () async {
    final sender = _Sender()
      ..outcomes.addAll({'a': _accepted, 'b': _accepted})
      ..firstSend = Completer<void>();
    var valid = true;
    final pending = _forward(sender, [
      _message('a'),
      _message('b'),
    ], current: () => valid);
    expect(sender.calls.length, 1);
    valid = false;
    sender.firstSend!.complete();
    final report = await pending;
    expect(sender.calls.length, 1);
    expect(report.retainedIds, {'a'});
    expect(report.complete, isFalse);
  });

  test(
    'only a complete and confirmed batch qualifies as complete success',
    () async {
      final sender = _Sender()..outcomes['a'] = _accepted;
      final report = await _forward(sender, [_message('a')]);
      expect(report.complete, isTrue);
      expect(report.unconfirmed, 0);
    },
  );
}

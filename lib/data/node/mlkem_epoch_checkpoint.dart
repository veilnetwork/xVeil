import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../../core/log.dart';
import '../storage/storage.dart';

/// Bridges Veil's mailbox epoch checkpoint to the open identity's storage.
/// The native runtime directory is private but is discarded when it stops.
final class MlKemEpochCheckpoint {
  MlKemEpochCheckpoint._(this._dir, this._storage, this._key, this._state);

  final String _state;
  String get _proposal => '$_state-proposal';
  static const _recordSize = 84;

  final String _dir;
  final Storage _storage;
  final String _key;
  StreamSubscription<FileSystemEvent>? _watcher;
  Timer? _poll;
  Timer? _initialPoll;
  Future<void>? _pending;
  String? _saved;
  bool _closed = false;

  static Future<MlKemEpochCheckpoint> open(
    String dir,
    Storage storage,
    Uint8List deviceKey, {
    bool confirmed = false,
    bool holderScoped = false,
  }) async {
    assert(!confirmed || !holderScoped);
    final state = confirmed ? 'mlkem-confirmed-v1' : 'mlkem-epoch-v1';
    final digest = Hmac(
      sha256,
      deviceKey,
    ).convert(utf8.encode('xVeil/mailbox epoch storage/v1'));
    final checkpoint = MlKemEpochCheckpoint._(
      dir,
      storage,
      holderScoped
          ? 'node.mlkem_holder.v1.$digest'
          : confirmed
          ? 'node.mlkem_confirmed.v1.$digest'
          : 'node.mlkem_epoch.v1.$digest',
      state,
    );
    // A read error must not look like the first launch of this device.
    final empty = File(p.join(dir, '$state-empty'));
    if (confirmed && await empty.exists()) await empty.delete();
    await File(p.join(dir, '$state-host')).create();
    try {
      var saved = await storage.getSetting(checkpoint._key);
      if (holderScoped && saved == null) {
        // A confirmed epoch uses a distinct MAC. Only Veil may authenticate
        // and re-seal it, and only the durable proposal enables the new key.
        final prior = await storage.getSetting(
          'node.mlkem_confirmed.v1.$digest',
        );
        if (prior != null) {
          if (prior.length != _recordSize ~/ 3 * 4) {
            throw const FormatException('invalid prior mailbox epoch size');
          }
          final bytes = base64Decode(prior);
          if (!checkpoint._valid(bytes)) {
            throw const FormatException('invalid prior epoch');
          }
          await File(
            p.join(dir, 'mlkem-confirmed-v1-import'),
          ).writeAsBytes(bytes, flush: true);
        } else {
          saved = await storage.getSetting('node.mlkem_epoch.v1.$digest');
        }
      }
      if (saved != null) {
        if (saved.length != _recordSize ~/ 3 * 4) {
          throw const FormatException('invalid mailbox epoch size');
        }
        await checkpoint._acknowledge(base64Decode(saved));
        checkpoint._saved = saved;
      } else if (confirmed) {
        // Only a successful empty read can authorize a first mailbox key.
        await empty.create();
      }
    } on Object catch (error) {
      devLog(
        () => 'xVeil[mailbox]: epoch restore failed (${error.runtimeType})',
      );
      return checkpoint;
    }

    // Notifications handle the normal path. A timer covers filesystems
    // without notification support and delayed events after suspension.
    try {
      checkpoint._watcher = Directory(dir).watch().listen((event) {
        if (p.basename(event.path) == checkpoint._proposal ||
            event is FileSystemMoveEvent &&
                p.basename(event.destination ?? '') == checkpoint._proposal) {
          checkpoint._request();
        }
      }, onError: (Object _) {});
    } on FileSystemException {
      // The timer covers filesystems without notifications.
    } on UnsupportedError {
      // The timer covers platforms without notifications.
    }
    checkpoint._poll = Timer.periodic(
      const Duration(seconds: 30),
      (_) => checkpoint._request(),
    );
    if (checkpoint._saved == null) {
      checkpoint._initialPoll = Timer.periodic(
        const Duration(milliseconds: 100),
        (timer) {
          checkpoint._request();
          if (timer.tick >= 20) timer.cancel();
        },
      );
    }
    checkpoint._request();
    return checkpoint;
  }

  void _request() {
    if (_closed || _pending != null) return;
    _pending = _saveProposal().whenComplete(() {
      _pending = null;
    });
  }

  Future<void> _saveProposal() async {
    try {
      final proposal = File(p.join(_dir, _proposal));
      if (!await proposal.exists()) return;
      final reader = await proposal.open();
      final Uint8List bytes;
      try {
        bytes = await reader.read(_recordSize + 1);
      } finally {
        await reader.close();
      }
      if (!_valid(bytes)) return;
      final encoded = base64Encode(bytes);
      if (encoded == _saved) return;
      await _storage.putSetting(_key, encoded);
      // Veil may activate the key as soon as the acknowledgment appears.
      // Publish it only after the open identity durably accepted the bytes.
      await _acknowledge(bytes);
      _saved = encoded;
      _initialPoll?.cancel();
    } on Object catch (error) {
      devLog(
        () => 'xVeil[mailbox]: epoch checkpoint failed (${error.runtimeType})',
      );
    }
  }

  bool _valid(Uint8List bytes) =>
      bytes.length == _recordSize &&
      bytes[0] == 0x56 &&
      bytes[1] == 0x4d &&
      // VMI1 marks the first confirmed rotation after single-node setup.
      (bytes[2] == 0x45 || bytes[2] == 0x49) &&
      bytes[3] == 0x31;

  Future<void> _acknowledge(Uint8List bytes) async {
    if (!_valid(bytes)) throw const FormatException('invalid mailbox epoch');
    final staging = await Directory(_dir).createTemp('epoch-');
    try {
      final file = File(p.join(staging.path, _state));
      await file.writeAsBytes(bytes, flush: true);
      await file.rename(p.join(_dir, _state));
      final empty = File(p.join(_dir, '$_state-empty'));
      if (await empty.exists()) await empty.delete();
    } finally {
      await staging.delete(recursive: true);
    }
  }

  Future<void> close() async {
    _closed = true;
    _poll?.cancel();
    _initialPoll?.cancel();
    await _watcher?.cancel();
    await _pending;
  }
}

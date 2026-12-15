import 'dart:async';

import '../core/diagnostic_journal.dart';
import '../core/ids.dart';
import '../core/log.dart';
import '../data/node/node_controller.dart';
import '../data/storage/storage.dart';
import '../data/transport/relay_key_cache.dart';
import '../data/transport/veil_flutter_transport.dart';
import 'mailbox_orchestrator.dart';
import 'mailbox_service.dart';
import 'messaging_core.dart';

/// Owned by one booted identity, independently of the visible chat/profile.
class IdentityMailbox {
  IdentityMailbox(this.service, this.transport, this.storage, this.configured) {
    service.mailboxAckGrace = const Duration(seconds: 6);
    _building = _attach();
  }

  final MessagingService service;
  final MailboxTransport transport;
  final Storage storage;
  final List<NodeId> configured;
  final _stopped = Completer<void>();
  late final Future<void> _building;
  StreamSubscription<NodePhase>? _status;
  MailboxService? _mailbox;
  Future<void>? _watch;
  Timer? _retry;

  void follow(Stream<NodeStatus> status) {
    _status = status
        .map((s) => s.phase)
        .distinct()
        .where((p) => p == NodePhase.connected)
        .listen(
          (_) {
            if (_stopped.isCompleted) return;
            unawaited(service.reconcileOnConnect());
            reconnect();
          },
          onError: (Object error) =>
              devLog(() => 'xVeil[mailbox]: node status unavailable: $error'),
        );
  }

  Future<void> _attach() async {
    try {
      final cache = StorageRelayKeyCache(storage);
      final box = await buildMailboxWithRetry<MailboxService>(
        build: () => transport.buildMailboxService(
          deliver: (message) =>
              service.deliverInbound(message, waitForReceipts: false),
          relayKeyCache: cache,
          poisonedBlobs: PoisonedBlobRegistry(
            getSetting: storage.getSetting,
            putSetting: storage.putSetting,
            loadFile: storage.loadFile,
            storeFile: (id, bytes) =>
                storage.storeFile(id, bytes, name: 'poisoned'),
          ),
        ),
        discard: (m) => m.dispose(),
        stopped: _stopped,
        onFailure: (error, attempt) {
          devLog(
            () => 'xVeil[mailbox]: build failed (attempt $attempt): $error',
          );
          diagnosticJournal.record(
            DiagnosticEvent.mailboxBuild,
            values: {
              DiagnosticMetric.code: 1,
              DiagnosticMetric.attempt: attempt,
            },
          );
        },
      );
      if (box == null) return;
      if (_stopped.isCompleted) {
        await box.dispose();
        return;
      }
      _mailbox = box;
      diagnosticJournal.record(
        DiagnosticEvent.mailboxBuild,
        values: {DiagnosticMetric.code: 0},
      );
      service.attachMailbox(box);
      _startWatch(box);
    } catch (error) {
      devLog(() => 'xVeil[mailbox]: build failed: $error');
    }
  }

  void reconnect() {
    final box = _mailbox;
    if (box == null || _stopped.isCompleted) return;
    box.nudgeDrain();
    _startWatch(box);
  }

  void _startWatch(MailboxService box) {
    if (_watch != null) return;
    _retry?.cancel();
    _watch =
        startMailboxWhenCarriersExist(
              candidates: () => liveMailboxRelayCandidates(
                peers: transport.peers,
                configured: configured,
              ),
              start: (relays) => box.start(relays: relays),
              stopped: _stopped,
            )
            .catchError((Object error) {
              devLog(() => 'xVeil[mailbox]: carrier watch failed: $error');
              if (!_stopped.isCompleted) {
                _retry = Timer(
                  const Duration(seconds: 10),
                  () => _startWatch(box),
                );
              }
            })
            .whenComplete(() {
              _watch = null;
            });
  }

  Future<void> dispose() async {
    _stopped.complete();
    _retry?.cancel();
    await Future.wait<void>([
      if (_status != null) _status!.cancel(),
      if (_mailbox != null) _mailbox!.dispose(),
      _building,
    ]);
  }
}

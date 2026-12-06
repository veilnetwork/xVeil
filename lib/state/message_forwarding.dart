import '../core/ids.dart';
import '../core/log.dart';
import '../domain/chat.dart';
import 'messaging_core.dart';

/// What a forward operation actually accomplished in the destination chat.
/// The set includes retained messages awaiting transport; those must not be
/// selected automatically for another forward, which would duplicate them.
class MessageForwardReport {
  const MessageForwardReport({
    required this.retainedIds,
    required this.unconfirmed,
    required this.total,
  });

  final Set<String> retainedIds;
  final int unconfirmed;
  final int total;

  int get retained => retainedIds.length;
  bool get complete => retained == total;
}

/// Forward in source order against the service captured by the caller.
/// An item that cannot be forwarded is not a successful item; a failed item
/// does not hide the outcomes of the preceding (or subsequent) items.
Future<MessageForwardReport> forwardMessages({
  required MessagingService messaging,
  required List<Message> messages,
  required NodeId target,
  required NodeId saved,
  required String sourcePeerHex,
  required String? ownHex,
  required bool Function() current,
}) async {
  final retainedIds = <String>{};
  var unconfirmed = 0;
  final toSaved = target == saved;
  for (final message in messages) {
    if (!current()) break;
    final origin =
        message.forwardedFrom ??
        (message.direction == MessageDirection.outgoing
            ? (ownHex ?? sourcePeerHex)
            : (message.author ?? sourcePeerHex));
    var retained = false;
    var sent = false;
    void onStored() => retained = true;
    try {
      if (message.isFile) {
        // Files are local references only. The save operation itself checks
        // that the blob is still present before creating the reference.
        if (!toSaved) continue;
        final copied = await messaging.saveFileNoteRef(
          message,
          forwardedFrom: origin,
          onStored: onStored,
        );
        retained = retained || copied;
      } else if (toSaved) {
        await messaging.saveNote(
          message.body,
          forwardedFrom: origin,
          customEmoji: message.customEmoji,
          onStored: onStored,
        );
      } else {
        sent = await messaging.sendText(
          target,
          message.body,
          forwardedFrom: origin,
          customEmoji: message.customEmoji,
          onStored: onStored,
        );
      }
    } catch (error) {
      // Do not lose the local-commit fact if later network work failed.
      devLog(() => 'forward: item failed (${error.runtimeType})');
    }
    if (retained || sent) {
      retainedIds.add(message.id);
      if (!toSaved && !sent) unconfirmed++;
    }
  }
  return MessageForwardReport(
    retainedIds: Set.unmodifiable(retainedIds),
    unconfirmed: unconfirmed,
    total: messages.length,
  );
}

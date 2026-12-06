import '../core/ids.dart';
import '../state/messaging_core.dart';

/// One result policy for GUI and headless API hosts. A successful local row
/// is not proof that the transport accepted the message, and a refused send
/// is not proof that no row exists. Tell callers which retry hazard applies.
Future<String?> submitApiText(
  MessagingService Function() messaging,
  String toHex,
  String text,
) async {
  final NodeId peer;
  try {
    peer = NodeId.fromHex(toHex);
  } catch (_) {
    return 'invalid peer';
  }
  var stored = false;
  try {
    final sent = await messaging().sendText(
      peer,
      text,
      onStored: () => stored = true,
    );
    if (sent) return null;
    return stored
        ? 'saved locally; transport submission not confirmed'
        : 'not sent — text refused or could not be saved';
  } catch (error) {
    return stored
        ? 'saved locally; transport submission not confirmed'
        : '$error';
  }
}

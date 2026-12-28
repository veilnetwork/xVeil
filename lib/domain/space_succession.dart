part of 'group.dart';

/// Derived only from the accepted signed log. No clocks or network absence
/// can trigger a change of owner. Each consent binds one exact appointment.
class SpaceSuccession {
  SpaceSuccession(this.owner);
  NodeId owner;
  String term = 'genesis';
  ControlEntry? appointment;
  NodeId? successor;
  List<NodeId> witnesses = const [];
  final Map<NodeId, ControlEntry> approvals = {};

  String? get digest =>
      appointment == null ? null : controlEntryHash(appointment!);
  bool get ready => appointment != null && approvals.length == 2;
  String nominate(NodeId next, NodeId first, NodeId second) =>
      'appoint:$term:${next.hex}:${first.hex}:${second.hex}';

  bool permits(ControlEntry e, bool Function(NodeId) present) {
    if (e.version == 25) {
      return ready &&
          e.author == successor &&
          e.target == successor &&
          e.text == digest &&
          e.groupId == appointment!.groupId &&
          witnesses.every(present) &&
          present(owner) &&
          present(e.author);
    }
    if (e.version != 24 || e.text == null) return false;
    if (e.author == owner) {
      if (e.text == 'cancel') return appointment != null;
      final fields = e.text!.split(':');
      if (fields.length != 5 ||
          fields.first != 'appoint' ||
          fields[1] != term) {
        return false;
      }
      final ids = fields.skip(2).toSet();
      return ids.length == 3 &&
          !ids.contains(owner.hex) &&
          ids.every(
            (s) =>
                RegExp(r'^[0-9a-f]{64}$').hasMatch(s) &&
                present(NodeId.fromHex(s)),
          );
    }
    return appointment != null &&
        e.groupId == appointment!.groupId &&
        witnesses.contains(e.author) &&
        !approvals.containsKey(e.author) &&
        e.text == 'approve:$digest';
  }

  void clear() {
    appointment = null;
    successor = null;
    witnesses = const [];
    approvals.clear();
  }

  void accept(ControlEntry e) {
    if (e.op == ControlOp.transferOwnership) {
      clear();
      owner = e.target!;
      term = crypto.sha256.convert(e.signature).toString();
    } else if (e.version == 24) {
      if (e.author == owner) {
        clear();
        if (e.text == 'cancel') return;
        final ids = e.text!.split(':').skip(2).map(NodeId.fromHex).toList();
        appointment = e;
        successor = ids.first;
        witnesses = ids.sublist(1);
      } else {
        approvals[e.author] = e;
      }
    } else if (e.op == ControlOp.removeMember ||
        e.op == ControlOp.ban ||
        e.op == ControlOp.leave ||
        e.moderationAction?.kind.removesMembership == true) {
      final removed = e.op == ControlOp.leave ? e.author : e.target;
      if (removed == successor || witnesses.contains(removed)) clear();
    }
  }
}

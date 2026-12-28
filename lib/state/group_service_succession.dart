part of 'group_service.dart';

extension SpaceContinuity on GroupService {
  Future<SpaceSuccession?> spaceSuccession(NodeId id) async {
    final bundle = await load(id);
    if (bundle == null || !bundle.manifest.isSpace) return null;
    final fold = foldControlLog(
      owner: bundle.manifest.owner,
      entries: bundle.control,
      verify: (entry) => _validControlFor(bundle.manifest, entry),
    );
    if (!fold.state.isActive || !fold.state.isMember(selfId)) return null;
    final plan = SpaceSuccession(bundle.manifest.owner);
    fold.accepted.forEach(plan.accept);
    return plan;
  }

  Future<bool> appointSpaceSuccessor(
    NodeId id,
    NodeId successor,
    NodeId first,
    NodeId second,
  ) => _serialized(id, () async {
    final plan = await spaceSuccession(id);
    if (plan == null || plan.owner != selfId) return false;
    return _addControlOp(
      id,
      ControlOp.setPolicy,
      succession: true,
      text: plan.nominate(successor, first, second),
    );
  });

  // Require the digest rendered by the caller so an in-flight confirmation
  // cannot approve a replacement appointment.
  Future<bool> confirmSpaceSuccession(NodeId id, String digest) =>
      _serialized(id, () async {
        final plan = await spaceSuccession(id);
        if (plan == null || plan.digest != digest) return false;
        if (plan.owner == selfId) return false;
        if (plan.successor == selfId && plan.ready) {
          return _addControlOp(
            id,
            ControlOp.transferOwnership,
            succession: true,
            target: selfId,
            text: digest,
          );
        }
        if (!plan.witnesses.contains(selfId)) return false;
        return _addControlOp(
          id,
          ControlOp.setPolicy,
          succession: true,
          text: 'approve:$digest',
        );
      });

  Future<bool> cancelSpaceSuccession(NodeId id, String digest) =>
      _serialized(id, () async {
        final plan = await spaceSuccession(id);
        if (plan == null || plan.digest != digest || plan.owner != selfId) {
          return false;
        }
        return _addControlOp(
          id,
          ControlOp.setPolicy,
          succession: true,
          text: 'cancel',
        );
      });

  /// A private fork has its own genesis. Never clone membership, history,
  /// invite capabilities, permissions or private channel keys.
  Future<NodeId?> continueSpace(NodeId id, String name) async {
    final plan = await spaceSuccession(id);
    if (plan == null ||
        plan.appointment != null ||
        name.trim().isEmpty ||
        name.trim().length > 160) {
      return null;
    }
    return createSpace(name, description: 'xveil://space/origin/${id.hex}');
  }
}

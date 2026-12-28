part of 'space_settings_screen.dart';

enum _ContinuityAction { appoint, revoke, confirm, fork }

Future<void> _showContinuity(
  BuildContext context,
  GroupService service,
  NodeId id,
  List<GroupMember> members,
  String Function(NodeId) label,
  bool Function() current,
) async {
  final plan = await service.spaceSuccession(id);
  if (!context.mounted || !current() || plan == null) return;
  final l = AppL10n.of(context);
  final me = service.selfId;
  final options = members
      .map((m) => m.nodeId)
      .where((m) => m != plan.owner)
      .toList();
  final selected = List<NodeId?>.filled(3, null);
  final digest = plan.digest;
  final canApprove =
      plan.witnesses.contains(me) && !plan.approvals.containsKey(me);
  final canClaim = plan.successor == me && plan.ready;
  String display(NodeId member) => '${label(member)} · ${member.short}';
  final action = await showDialog<_ContinuityAction>(
    context: context,
    builder: (dialog) => StatefulBuilder(
      builder: (context, update) => AlertDialog(
        title: Text(l.spaceContinuity),
        scrollable: true,
        content: SizedBox(
          width: 420,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(l.spaceSuccessionHint),
              const SizedBox(height: 12),
              if (digest != null) ...[
                Text('${l.spaceSuccessor} · ${display(plan.successor!)}'),
                SelectableText(plan.successor!.hex),
                for (final witness in plan.witnesses)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      plan.approvals.containsKey(witness)
                          ? Icons.check_circle_outline
                          : Icons.schedule,
                    ),
                    title: Text(display(witness)),
                    subtitle: Text(l.spaceWitness),
                  ),
                if (me == plan.owner)
                  OutlinedButton(
                    onPressed: () =>
                        Navigator.pop(dialog, _ContinuityAction.revoke),
                    child: Text(l.spaceCancelPlan),
                  ),
                if (canApprove || canClaim)
                  FilledButton(
                    key: const ValueKey('space-continuity-confirm'),
                    onPressed: () =>
                        Navigator.pop(dialog, _ContinuityAction.confirm),
                    child: Text(
                      canClaim ? l.spaceClaimPlan : l.spaceApprovePlan,
                    ),
                  ),
              ] else ...[
                if (me == plan.owner && options.length >= 3) ...[
                  for (var i = 0; i < 3; i++)
                    DropdownButtonFormField<NodeId>(
                      key: ValueKey('space-continuity-member-$i'),
                      isExpanded: true,
                      decoration: InputDecoration(
                        labelText: i == 0
                            ? l.spaceSuccessor
                            : '${l.spaceWitness} $i',
                      ),
                      items: [
                        for (final member in options)
                          DropdownMenuItem(
                            value: member,
                            enabled:
                                !selected.contains(member) ||
                                selected[i] == member,
                            child: Text(
                              display(member),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                      onChanged: (value) => update(() => selected[i] = value),
                    ),
                  FilledButton(
                    key: const ValueKey('space-continuity-appoint'),
                    onPressed:
                        selected.contains(null) || selected.toSet().length != 3
                        ? null
                        : () =>
                              Navigator.pop(dialog, _ContinuityAction.appoint),
                    child: Text(l.spaceAppoint),
                  ),
                ] else
                  Text(l.spacePlanMissing),
                OutlinedButton(
                  key: const ValueKey('space-continuity-fork'),
                  onPressed: () =>
                      Navigator.pop(dialog, _ContinuityAction.fork),
                  child: Text(l.spaceFork),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: Text(l.actionCancel),
          ),
        ],
      ),
    ),
  );
  if (action == null || !context.mounted || !current()) return;
  var name = '';
  final fork = action == _ContinuityAction.fork;
  final title = switch (action) {
    _ContinuityAction.fork => l.spaceFork,
    _ContinuityAction.appoint => l.spaceAppoint,
    _ContinuityAction.revoke => l.spaceCancelPlan,
    _ContinuityAction.confirm =>
      canClaim ? l.spaceClaimPlan : l.spaceApprovePlan,
  };
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialog) => AlertDialog(
      scrollable: true,
      title: Text(title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(fork ? l.spaceForkHint : l.spaceSuccessionHint),
          if (fork)
            TextField(
              key: const ValueKey('space-continuity-name'),
              decoration: InputDecoration(labelText: l.spaceNameHint),
              maxLength: 160,
              onChanged: (value) => name = value.trim(),
            )
          else
            for (final member
                in (digest == null
                    ? selected.whereType<NodeId>()
                    : [plan.successor!, ...plan.witnesses]))
              SelectableText(
                '\n${member == (plan.successor ?? selected.first) ? l.spaceSuccessor : l.spaceWitness} · ${label(member)}\n${member.hex}',
              ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialog),
          child: Text(l.actionCancel),
        ),
        FilledButton(
          key: const ValueKey('space-continuity-apply'),
          onPressed: () => Navigator.pop(dialog, true),
          child: Text(title),
        ),
      ],
    ),
  );
  if (confirmed != true || !context.mounted || !current()) return;
  NodeId? created;
  final ok = switch (action) {
    _ContinuityAction.fork =>
      (created = await service.continueSpace(id, name)) != null,
    _ContinuityAction.appoint => await service.appointSpaceSuccessor(
      id,
      selected[0]!,
      selected[1]!,
      selected[2]!,
    ),
    _ContinuityAction.revoke => await service.cancelSpaceSuccession(
      id,
      digest!,
    ),
    _ContinuityAction.confirm => await service.confirmSpaceSuccession(
      id,
      digest!,
    ),
  };
  if (!context.mounted || !current()) return;
  if (created != null) {
    context.go('/space/${created.hex}');
  } else {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(ok ? '✓ $title' : l.spaceOperationFailed)),
    );
  }
}

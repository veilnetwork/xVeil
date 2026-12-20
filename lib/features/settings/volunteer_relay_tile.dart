import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/clipboard_secret.dart';
import '../../data/transport/bootstrap_invite.dart';
import '../../l10n/app_localizations.dart';
import '../../state/volunteer_session.dart';

class VolunteerRelayTile extends ConsumerWidget {
  const VolunteerRelayTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final session = ref.watch(volunteerSessionProvider);
    if (session == null) return const SizedBox.shrink();
    return _Controls(key: ObjectKey(session), session: session);
  }
}

class _Controls extends StatefulWidget {
  const _Controls({required super.key, required this.session});
  final VolunteerSession session;
  @override
  State<_Controls> createState() => _ControlsState();
}

class _ControlsState extends State<_Controls> {
  List<InternetAddress>? addresses;
  InternetAddress? selected;
  BootstrapInvite? peer;
  bool busy = false;
  bool handover = false;
  String? feedback;

  Future<void> refresh() async {
    List<InternetAddress> list;
    try {
      list = await volunteerAddresses();
    } catch (_) {
      list = [];
    }
    if (mounted) {
      setState(() {
        addresses = list;
        selected = list.firstOrNull;
      });
    }
  }

  Future<void> join({bool bridge = false}) async {
    final target = peer;
    if (busy || target == null) return;
    final l = AppL10n.of(context);
    setState(() {
      busy = true;
      feedback = l.networkStatusConnecting;
    });
    try {
      if (bridge) {
        await widget.session.bridge(target);
        feedback = l.volBridgeRegistered;
      } else {
        final connected = await widget.session.join(target);
        feedback = connected ? l.volConnected : l.volPending;
      }
    } catch (_) {
      feedback = l.volFailed;
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
          if (peer != target) feedback = null;
        });
      }
    }
  }

  Future<void> createIdentity() async {
    final session = widget.session;
    final l = AppL10n.of(context);
    final replacing = session.hasSaved;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(replacing ? l.volRotate : l.volReusable),
        content: SingleChildScrollView(
          child: Text(
            '${replacing ? l.volRotateHelp : l.volReuseHelp}\n\n${l.volSaveHelp}',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(l.actionCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(replacing ? l.volRotate : l.volCreate),
          ),
        ],
      ),
    );
    if (confirmed == true &&
        mounted &&
        session == widget.session &&
        session.hasSaved == replacing) {
      await session.createReusable();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    final session = widget.session;
    return ListenableBuilder(
      listenable: session,
      builder: (context, _) {
        final status = switch (session.phase) {
          VolunteerPhase.idle =>
            session.reusable
                ? l.volSaved
                : session.prepared
                ? l.volReady
                : l.volIdle,
          VolunteerPhase.staging || VolunteerPhase.preparing => l.volPreparing,
          VolunteerPhase.starting => l.volStarting,
          VolunteerPhase.running => l.volRunning,
          VolunteerPhase.returning => l.volReturning,
          VolunteerPhase.stopping => l.volStopping,
          VolunteerPhase.power => l.volPower,
          VolunteerPhase.restored => l.volRestored,
          VolunteerPhase.expired => l.volExpired,
          VolunteerPhase.failed => l.volFailed,
          VolunteerPhase.stopFailed => l.volStopFailed,
        };
        return ExpansionTile(
          leading: const Icon(Icons.hub_outlined),
          title: Text(l.volTitle),
          subtitle: Text(status),
          onExpansionChanged: (open) {
            if (open) {
              unawaited(refresh());
            } else {
              setState(() {
                handover = false;
                peer = null;
                feedback = null;
                addresses = null;
                selected = null;
              });
            }
          },
          childrenPadding: const EdgeInsets.all(16),
          children: [
            if (session.committing)
              const LinearProgressIndicator()
            else if (session.active)
              OutlinedButton(
                onPressed: () => session.stop(),
                child: Text(
                  session.phase == VolunteerPhase.staging
                      ? l.actionCancel
                      : l.volStop,
                ),
              ),
            if (session.invite case final invite?) ...[
              SelectableText(invite.transport!),
              if (session.reusable) SelectableText(invite.nodeId.hex),
              Text(l.volShare),
              FilledButton(
                onPressed: () async {
                  if (session.invite != invite) return;
                  final messenger = ScaffoldMessenger.of(context);
                  try {
                    await Clipboard.setData(
                      ClipboardData(text: invite.toUri()),
                    );
                    unawaited(clearClipboardLater());
                    if (mounted) {
                      messenger.showSnackBar(
                        SnackBar(content: Text(l.inviteCopied)),
                      );
                    }
                  } catch (_) {
                    if (mounted) {
                      messenger.showSnackBar(
                        SnackBar(content: Text(l.volFailed)),
                      );
                    }
                  }
                },
                child: Text(l.actionCopy),
              ),
            ],
            if (session.modeFailed) ...[
              Text(l.volModeFailed),
              TextButton(
                onPressed: session.loadMode,
                child: Text(l.startupRetry),
              ),
            ],
            if (session.canStart) ...[
              if (session.identities != null) ...[
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(l.volReusable),
                  subtitle: Text(
                    session.reusable ? l.volReuseHelp : l.volSingle,
                  ),
                  value: session.reusable,
                  onChanged: (enabled) {
                    if (enabled && !session.hasSaved) {
                      unawaited(createIdentity());
                    } else {
                      unawaited(session.selectReusable(enabled));
                    }
                  },
                ),
                if (session.reusable)
                  TextButton(
                    onPressed: createIdentity,
                    child: Text(l.volRotate),
                  ),
                if (session.hasSaved && !session.reusable) Text(l.volReuseHelp),
              ],
              if (session.canPrepare) ...[
                Text(l.volPrepareHelp),
                OutlinedButton(
                  onPressed: session.prepare,
                  child: Text(l.volPrepare),
                ),
              ],
              if (session.prepared) ...[
                if (session.phase != VolunteerPhase.idle) Text(l.volReady),
                TextButton(
                  onPressed: session.discardPreparation,
                  child: Text(l.volDiscard),
                ),
              ],
              Text(l.volHost),
              if (addresses?.isEmpty == true) Text(l.volNoAddress),
              if (selected != null)
                DropdownButton<InternetAddress>(
                  isExpanded: true,
                  value: selected,
                  items: [
                    for (final ip in addresses!)
                      DropdownMenuItem(value: ip, child: Text(ip.address)),
                  ],
                  onChanged: (ip) => setState(() => selected = ip),
                ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: handover,
                onChanged: (value) => setState(() => handover = value == true),
                title: Text(l.volHandover),
                subtitle: Text(l.volHandoverHelp),
              ),
              FilledButton(
                onPressed: selected == null
                    ? null
                    : () {
                        final allow = handover;
                        setState(() => handover = false);
                        unawaited(session.start(selected!, handover: allow));
                      },
                child: Text(l.volStart),
              ),
            ],
            const Divider(),
            Text(l.volTrust),
            TextField(
              enabled: !busy,
              autocorrect: false,
              enableSuggestions: false,
              inputFormatters: [
                LengthLimitingTextInputFormatter(
                  BootstrapInvite.maxUriChars + 1,
                ),
              ],
              decoration: InputDecoration(labelText: l.volLink),
              onChanged: (value) => setState(() {
                peer = parseVolunteer(value);
                feedback = value.trim().isNotEmpty && peer == null
                    ? l.volInvalid
                    : null;
              }),
            ),
            if (peer case final target?) ...[
              SelectableText('${target.transport}\n${target.nodeId.hex}'),
              OutlinedButton(
                onPressed: busy ? null : join,
                child: Text(l.volJoin),
              ),
              if (session.canBridge(target)) ...[
                Text(l.volBridgeHelp),
                OutlinedButton(
                  onPressed: busy ? null : () => join(bridge: true),
                  child: Text(l.volBridge),
                ),
              ],
            ],
            if (feedback != null) Text(feedback!),
          ],
        );
      },
    );
  }
}

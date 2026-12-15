import 'dart:async';
import 'dart:typed_data';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/ids.dart';
import '../../domain/chat.dart';
import '../../domain/profile_avatar.dart';
import '../../l10n/app_localizations.dart';
import '../../state/device_settings_sync.dart';
import '../../state/identity_guard.dart';
import '../../state/messaging.dart';
import '../../state/profile_avatar.dart';
import '../../state/self_presentation.dart';
import '../common/clipboard_feedback.dart';
import '../common/help_label.dart';

class IdentityAvatar extends ConsumerStatefulWidget {
  const IdentityAvatar({
    super.key,
    this.peerHex = '',
    this.radius = 24,
    required this.fallback,
  });
  final String peerHex;
  final double radius;
  final Widget fallback;
  @override
  ConsumerState<IdentityAvatar> createState() => _IdentityAvatarState();
}

class _IdentityAvatarState extends ConsumerState<IdentityAvatar> {
  MessagingService? _messaging;
  StreamSubscription<ContactStatusChange>? _statusSubscription;

  void _refresh(MessagingService messaging) {
    if (widget.peerHex.isEmpty) return;
    unawaited(messaging.requestPeerAvatar(NodeId.fromHex(widget.peerHex)));
  }

  void _bind(MessagingService messaging) {
    final previous = _statusSubscription;
    if (previous != null) unawaited(previous.cancel());
    _messaging = messaging;
    _statusSubscription = messaging.contactStatusChanges.listen((change) {
      if (identical(_messaging, messaging) &&
          change.peer.hex == widget.peerHex &&
          change.status == ContactStatus.accepted) {
        _refresh(messaging);
      }
    });
    _refresh(messaging);
  }

  @override
  void initState() {
    super.initState();
    // A desktop sidebar can keep the shared cache alive while another view
    // opens. Refresh on that view's lifetime, not only the cache's lifetime.
    // The service retains its contact-consent gate and per-peer rate limit.
    ref.listenManual(
      messagingServiceProvider,
      (_, next) => _bind(next),
      fireImmediately: true,
    );
  }

  @override
  void didUpdateWidget(covariant IdentityAvatar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.peerHex != widget.peerHex) {
      _refresh(ref.read(messagingServiceProvider));
    }
  }

  @override
  void dispose() {
    _messaging = null;
    final subscription = _statusSubscription;
    _statusSubscription = null;
    if (subscription != null) unawaited(subscription.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bytes = ref
        .watch(profileAvatarProvider(widget.peerHex))
        .asData
        ?.value
        ?.bytes;
    return CircleAvatar(
      radius: widget.radius,
      backgroundImage: bytes == null ? null : MemoryImage(bytes),
      child: bytes == null ? widget.fallback : null,
    );
  }
}

class EditIdentityAvatar extends ConsumerStatefulWidget {
  const EditIdentityAvatar({super.key});
  @override
  ConsumerState<EditIdentityAvatar> createState() => _EditIdentityAvatarState();
}

class _EditIdentityAvatarState extends ConsumerState<EditIdentityAvatar> {
  bool _busy = false;
  Future<void> _change(bool remove) async {
    if (_busy) return;
    final lease = ref.leaseIdentity();
    final messaging = ref.read(messagingServiceProvider);
    final hub = ref.read(deviceSettingsSyncHubProvider);
    final l = AppL10n.of(context);
    setState(() => _busy = true);
    try {
      Uint8List? avatar;
      if (!remove) {
        final result = await FilePicker.pickFiles(type: FileType.image);
        if (!mounted || !ref.holdsIdentity(lease)) return;
        final picked = result?.files.firstOrNull;
        if (picked == null) return;
        // Enforce the cap using the actual file too; provider size can be stale.
        const cap = 8 * 1024 * 1024;
        if (picked.size > cap) throw const FormatException();
        final file = picked.path == null ? null : File(picked.path!);
        if (file != null && await file.length() > cap) {
          throw const FormatException();
        }
        final source =
            picked.bytes ??
            (file == null
                ? null
                : await file
                      .openRead(0, cap + 1)
                      .fold<BytesBuilder>(
                        BytesBuilder(),
                        (b, part) => b..add(part),
                      )
                      .then((b) => b.takeBytes()));
        if (source == null || source.isEmpty || source.length > cap) {
          throw const FormatException();
        }
        final buffer = await ui.ImmutableBuffer.fromUint8List(source);
        try {
          final descriptor = await ui.ImageDescriptor.encoded(buffer);
          try {
            if (descriptor.width <= 0 ||
                descriptor.height <= 0 ||
                descriptor.width * descriptor.height > 40000000) {
              throw const FormatException();
            }
            final scale =
                128 /
                (descriptor.width > descriptor.height
                    ? descriptor.width
                    : descriptor.height);
            final codec = await descriptor.instantiateCodec(
              targetWidth: scale < 1
                  ? (descriptor.width * scale).round().clamp(1, 128)
                  : descriptor.width,
              targetHeight: scale < 1
                  ? (descriptor.height * scale).round().clamp(1, 128)
                  : descriptor.height,
            );
            try {
              final frame = await codec.getNextFrame();
              try {
                final png = await frame.image.toByteData(
                  format: ui.ImageByteFormat.png,
                );
                if (png == null) throw const FormatException();
                avatar = await compute(
                  encodeAvatarPixels,
                  png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
                );
              } finally {
                frame.image.dispose();
              }
            } finally {
              codec.dispose();
            }
          } finally {
            descriptor.dispose();
          }
        } finally {
          buffer.dispose();
        }
        if (avatar == null) throw const FormatException();
      }
      if (!mounted || !ref.holdsIdentity(lease)) return;
      final raw = await messaging.setSelfAvatar(avatar);
      if (!mounted || !ref.holdsIdentity(lease)) return;
      hub.notifyLocalSet(kSyncProfileAvatar, raw);
      await messaging.announceSelfAvatar();
    } catch (_) {
      if (mounted && ref.holdsIdentity(lease)) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l.avatarFailed)));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    final presentation = ref.watch(selfPresentationProvider);
    final hasPhoto =
        ref.watch(profileAvatarProvider('')).asData?.value?.bytes?.isNotEmpty ==
        true;
    final id = presentation.nodeId;
    final desktop = switch (defaultTargetPlatform) {
      TargetPlatform.macOS ||
      TargetPlatform.windows ||
      TargetPlatform.linux => true,
      _ => false,
    };
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const IdentityAvatar(
                radius: 44,
                fallback: Icon(Icons.person_outline, size: 44),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(presentation.label, style: theme.textTheme.titleLarge),
                    if (id != null && id.isNotEmpty)
                      Tooltip(
                        message: '${l.actionCopy} ${l.peerFieldNodeId}',
                        child: InkWell(
                          key: const ValueKey('copy-profile-id'),
                          borderRadius: BorderRadius.circular(8),
                          onTap: () => copyTextWithFeedback(
                            context,
                            id,
                            successMessage: l.chatMsgCopied,
                            stillCurrent: () =>
                                ref.read(selfPresentationProvider).nodeId == id,
                          ),
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(minHeight: 48),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Flexible(
                                  child: Text(
                                    desktop || id.length <= 16
                                        ? id
                                        : '${id.substring(0, 8)}…${id.substring(id.length - 6)}',
                                    style: theme.textTheme.bodyMedium?.copyWith(
                                      color: theme.colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Icon(
                                  Icons.copy_outlined,
                                  size: 18,
                                  color: theme.colorScheme.primary,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              TextButton.icon(
                onPressed: _busy ? null : () => _change(false),
                icon: const Icon(Icons.add_a_photo_outlined),
                label: Text(l.avatarChoose),
              ),
              InlineHelpButton(
                title: l.avatarHelpTitle,
                help: l.avatarSharingHint,
              ),
              if (hasPhoto)
                TextButton.icon(
                  style: TextButton.styleFrom(
                    foregroundColor: theme.colorScheme.error,
                  ),
                  onPressed: _busy ? null : () => _change(true),
                  icon: const Icon(Icons.delete_outline),
                  label: Text(l.avatarRemove),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

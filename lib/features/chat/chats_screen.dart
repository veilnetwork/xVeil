import '../home/identity_title.dart';
import '../identity/profile_avatar.dart';
import '../settings/account_settings_screen.dart';
import '../../state/self_presentation.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:go_router/go_router.dart';
import 'package:veil_flutter/veil_flutter.dart' as veil;

import '../common/safe_modal_sheet.dart';
import '../common/shown_cause.dart';
import '../common/async_error_view.dart';
import '../../core/ids.dart';
import '../../data/transport/wire_envelope.dart'
    show disappearingMarkerSeconds, isChatDeletedMarker;
import '../../data/node/yggdrasil.dart';
import '../../domain/p2p_policy.dart';
import '../../state/p2p_policy_controller.dart';
import '../../domain/chat.dart';
import '../../domain/chat_folder.dart';
import '../../domain/space_recommendation.dart';
import '../../l10n/app_localizations.dart';
import '../../state/app_controller.dart';
import '../../state/messaging.dart';
import '../../state/workspace_folders.dart';
import '../../state/nickname_peers.dart';
import '../../state/unified_inbox.dart';
import '../../state/screen_lock_controller.dart';
import 'chat_actions.dart';
import 'chat_search.dart';
import 'unified_inbox_open.dart';
import 'message_markdown.dart';
import '../../state/group_service_providers.dart';
import '../../state/folder_panel_controller.dart';
import '../../state/providers.dart';
import 'attachment_preview.dart';
import '../contacts/invite_exchange_sheet.dart';
import '../groups/group_tile.dart';
import '../groups/shared_membership.dart';
import '../home/home_section_scaffold.dart';

/// The chat-list folder filter: null = "All", else a [ChatFolder.id]. A plain
/// StateProvider so switching folders survives list rebuilds. Reset to All if
/// the selected folder is later deleted (handled in the build).
final selectedFolderProvider = StateProvider<String?>((_) => null);

class ChatsScreen extends ConsumerStatefulWidget {
  const ChatsScreen({super.key});

  @override
  ConsumerState<ChatsScreen> createState() => _ChatsScreenState();
}

class _ChatsScreenState extends ConsumerState<ChatsScreen> {
  // ── Search mode ───────────────────────────────────────────────────────────
  // The chats filter is instant (in-memory names); the message scan decrypts
  // conversation-by-conversation off the query debounce, appending hits
  // progressively. No on-disk index by design (ROADMAP: no plaintext-derived
  // artifacts) — a linear scan over the encrypted store.
  final _searchCtl = TextEditingController();
  Timer? _searchDebounce;
  bool _searching = false;
  String _query = '';
  List<(Conversation, Message)> _msgHits = const [];
  bool _scanning = false;
  int _scanGen = 0;

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchCtl.dispose();
    super.dispose();
  }

  void _enterSearch() => setState(() => _searching = true);

  void _exitSearch() {
    _scanGen++; // cancel any in-flight scan
    _searchDebounce?.cancel();
    _searchCtl.clear();
    setState(() {
      _searching = false;
      _query = '';
      _msgHits = const [];
      _scanning = false;
    });
  }

  void _onQueryChanged(String q) {
    setState(() => _query = q);
    _searchDebounce?.cancel();
    _searchDebounce = Timer(
      const Duration(milliseconds: 350),
      () => _scanMessages(q),
    );
  }

  /// Linear scan of every conversation's messages for [q]. Progressive: hits
  /// append per-conversation so first results show while the rest decrypts.
  /// A generation counter cancels superseded scans (typing, exit).
  Future<void> _scanMessages(String q) async {
    final gen = ++_scanGen;
    final needle = q.trim().toLowerCase();
    if (needle.isEmpty) {
      setState(() {
        _msgHits = const [];
        _scanning = false;
      });
      return;
    }
    setState(() {
      _scanning = true;
      _msgHits = const [];
    });
    final storage = ref.read(storageProvider);
    final convos =
        ref.read(conversationsProvider).value ?? const <Conversation>[];
    const cap = 100;
    final hits = <(Conversation, Message)>[];
    for (final c in convos) {
      if (gen != _scanGen || !mounted) return;
      List<Message> msgs;
      try {
        msgs = await storage.loadMessages(c.peer.nodeId.hex);
      } catch (_) {
        continue; // storage mid-switch — skip this conversation
      }
      for (final m in msgs) {
        if (messageMatchesQuery(m, needle)) hits.add((c, m));
        if (hits.length >= cap) break;
      }
      if (gen != _scanGen || !mounted) return;
      final sorted = List.of(hits)
        ..sort((a, b) => b.$2.timestamp.compareTo(a.$2.timestamp));
      setState(() => _msgHits = sorted);
      if (hits.length >= cap) break;
    }
    if (gen == _scanGen && mounted) setState(() => _scanning = false);
  }

  Widget _searchResults(
    AppL10n l,
    List<Conversation> convos,
    List<GroupListEntry> groups,
    ColorScheme scheme,
  ) {
    final needle = _query.trim().toLowerCase();
    final chatHits = filterConversationsByName(convos, needle);
    final groupHits = needle.isEmpty
        ? const <GroupListEntry>[]
        : groups
              .where((group) => group.name.toLowerCase().contains(needle))
              .toList(growable: false);
    final empty =
        chatHits.isEmpty && groupHits.isEmpty && _msgHits.isEmpty && !_scanning;
    return ListView(
      children: [
        if (_scanning) const LinearProgressIndicator(minHeight: 2),
        if (empty)
          Padding(
            padding: const EdgeInsets.all(32),
            child: Center(child: Text(l.searchNoResults)),
          ),
        if (chatHits.isNotEmpty || groupHits.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Text(l.navChats, style: TextStyle(color: scheme.primary)),
          ),
        for (final c in chatHits) _ConversationTile(conversation: c),
        for (final group in groupHits) GroupTile(entry: group),
        if (_msgHits.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Text(
              l.searchMessagesSection,
              style: TextStyle(color: scheme.primary),
            ),
          ),
        for (final (c, m) in _msgHits)
          ListTile(
            leading: CircleAvatar(
              child: Text(c.peer.label.characters.first.toUpperCase()),
            ),
            title: Text(c.peer.label),
            subtitle: Text(
              searchSnippet(
                messageSearchText(m).isNotEmpty
                    ? messageSearchText(m)
                    : (m.fileName ?? ''),
                needle,
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            onTap: () => context.push('/chat/${c.peer.nodeId.hex}?msg=${m.id}'),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    final convos = ref.watch(conversationsProvider);
    final scheme = Theme.of(context).colorScheme;
    // Folder state lives at Scaffold level so the drawer variants can render
    // it independently of the conversation list's async state.
    final panelPos = ref.watch(folderPanelPositionProvider);
    final folders = ref.watch(workspaceFoldersProvider).folders;
    var selectedFolder = ref.watch(selectedFolderProvider);
    // If the selected folder was deleted, fall back to All.
    if (selectedFolder != null && !folders.any((f) => f.id == selectedFolder)) {
      selectedFolder = null;
    }
    final folder = selectedFolder == null
        ? null
        : folders.firstWhere((f) => f.id == selectedFolder);
    final folderDrawer = HomeNavigationDrawer(
      folders: folders,
      selected: selectedFolder,
      // The drawer is disposed as soon as it closes. Keep the dialog command
      // owned by ChatsScreen so its BuildContext and provider ref stay alive
      // while the user enters a name and the async create completes.
      onCreateGroup: () => showCreateGroupDialog(
        context,
        ref.read(groupServiceProvider),
        onCreated: () => ref.read(selectedFolderProvider.notifier).state = null,
      ),
    );
    final hasHomeNavigation = HomeNavigationScope.maybeOf(context) != null;
    return HomeSectionScaffold(
      // With a drawer placement the panel is collapsible: Scaffold puts the
      // hamburger in the app bar (leading for left, trailing for right).
      drawer: panelPos == FolderPanelPosition.left ? folderDrawer : null,
      endDrawer: panelPos == FolderPanelPosition.right ? folderDrawer : null,
      title: folder == null ? l.navChats : folder.name,
      titleWidget:
          ref.watch(unifiedInboxEnabledProvider) &&
              !ref.watch(screenLockProvider.select((s) => s.locked))
          ? _InboxTitle(folder: folder)
          : null,
      searching: _searching,
      searchController: _searchCtl,
      searchHint: l.searchHint,
      onSearchStart: _enterSearch,
      onSearchClose: _exitSearch,
      onSearchChanged: _onQueryChanged,
      contextActions: [
        IconButton(
          key: const ValueKey('mentions-open'),
          icon: const Icon(Icons.alternate_email),
          tooltip: l.mentionsOpenTooltip,
          onPressed: () => context.push('/mentions'),
        ),
        // With the right-side placement the AppBar only auto-adds an
        // endDrawer toggle when it has NO other actions — so in debug builds
        // the panel used to be unopenable. Always provide the button.
        if (!hasHomeNavigation &&
            !_searching &&
            panelPos == FolderPanelPosition.right)
          Builder(
            builder: (ctx) => IconButton(
              icon: const Icon(Icons.folder_open_outlined),
              tooltip: l.chatMenuFolders,
              onPressed: () => Scaffold.of(ctx).openEndDrawer(),
            ),
          ),
      ],
      floatingActionButton: _searching
          ? null
          // The one control on the app's main screen with no name at all: the
          // largest, most prominent button on it announced itself as an
          // unlabelled button, while every small icon in the bar above it had
          // a tooltip.
          //
          // Both, not either. `tooltip` is the hover text a pointer user
          // wants, and it lands in the semantics tree as a TOOLTIP rather than
          // as a name — so the merged label is what puts the button's name on
          // the node a screen reader actually focuses.
          : MergeSemantics(
              child: Semantics(
                label: l.inviteAddContact,
                child: FloatingActionButton(
                  heroTag: 'xveil-chats-add-contact',
                  tooltip: l.inviteAddContact,
                  onPressed: () => showAddContactSheet(context, ref),
                  child: const Icon(Icons.person_add_alt_1),
                ),
              ),
            ),
      body: Column(
        children: [
          // Keep the top placement visible in the empty, loading and search
          // states too. The first folder is created here before any chat
          // exists; putting this inside `data` hid the entire panel then.
          if (panelPos == FolderPanelPosition.top)
            _FolderBar(folders: folders, selected: selectedFolder),
          Expanded(
            child: _searching && _query.trim().isNotEmpty
                ? _searchResults(
                    l,
                    convos.value ?? const [],
                    ref.watch(groupListProvider).value ?? const [],
                    scheme,
                  )
                : ref.watch(unifiedInboxEnabledProvider)
                ? ref.watch(screenLockProvider.select((s) => s.locked))
                      ? const SizedBox.shrink()
                      : _UnifiedInboxBody(
                          key: ObjectKey(ref.watch(sessionProvider)),
                          folder: folder,
                          l: l,
                          groups:
                              ref.watch(groupListProvider).value ?? const [],
                          onStart: () => showAddContactSheet(context, ref),
                        )
                : convos.when(
                    loading: () =>
                        const Center(child: CircularProgressIndicator()),
                    error: (e, st) =>
                        AsyncErrorView(error: e, stack: st, where: 'chats'),
                    data: (list) {
                      // Group chats share the Chats timeline with 1:1 chats. Custom
                      // folders are peer-based for now, so they only affect 1:1 rows.
                      final groups = folder == null
                          ? ref.watch(groupListProvider).value ??
                                const <GroupListEntry>[]
                          : const <GroupListEntry>[];
                      if (list.isEmpty && groups.isEmpty) {
                        return _EmptyState(
                          l: l,
                          onStart: () => showAddContactSheet(context, ref),
                        );
                      }
                      // Filter to the selected folder's members (All = everything).
                      final scoped = folder == null
                          ? list
                          : list
                                .where(
                                  (c) => folder.contains(c.peer.nodeId.hex),
                                )
                                .toList(growable: false);
                      // Archived conversations collapse into a section at the bottom —
                      // they keep receiving messages (and unread badges) but stay out of
                      // the main list until unarchived.
                      final active = scoped
                          .where((c) => !c.peer.archived)
                          .toList(growable: false);
                      final archived = scoped
                          .where((c) => c.peer.archived)
                          .toList(growable: false);
                      // One recency-ordered Chats stream: direct and group chats.
                      final rows = <(int, Widget)>[
                        for (final c in active)
                          (
                            c.lastMessage?.timestamp.millisecondsSinceEpoch ??
                                0,
                            _ConversationTile(conversation: c),
                          ),
                        for (final group in groups)
                          (group.lastTs, GroupTile(entry: group)),
                      ]..sort((a, b) => b.$1.compareTo(a.$1));
                      return (rows.isEmpty && archived.isEmpty)
                          ? Center(child: Text(l.chatsFolderEmpty))
                          : ListView(
                              children: [
                                for (final (i, r) in rows.indexed) ...[
                                  if (i > 0)
                                    const Divider(height: 1, indent: 72),
                                  r.$2,
                                ],
                                if (archived.isNotEmpty)
                                  ExpansionTile(
                                    leading: const Icon(Icons.archive_outlined),
                                    title: Text(
                                      '${l.chatsArchiveSection} (${archived.length})',
                                    ),
                                    children: [
                                      for (final c in archived)
                                        _ConversationTile(conversation: c),
                                    ],
                                  ),
                              ],
                            );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

/// Add a contact by exchanging veil bootstrap invites. Persists the peer and
/// opens the chat. (When the real veil stack is active this also redeems the
/// invite via veilBootstrapJoin; in loopback it just records the contact.)
/// Top-level so the FAB, the empty-state, AND the Telegram-style drawer menu
/// all open the same sheet.
Future<void> showAddContactSheet(BuildContext context, WidgetRef ref) async {
  // ONE lease for the whole sheet, taken before it is shown.
  //
  // The invite on screen is this identity's, and every callback below waits on
  // something slow — a redeem, a DHT resolve, the user reading a QR code. In
  // all-online mode the identity can change in any of those windows: every node
  // stays running, so the captured stack keeps working, and what followed went
  // to whoever was active by then. A nickname was saved into the other
  // identity's store, and `/chat/<peer>` opened one identity's contact inside
  // the other's view — which is the two of them linked, on screen, by us
  // (report21 X21-M2).
  //
  // A stale lease ABANDONS the operation and closes the sheet. The invite it is
  // showing belongs to an identity the user has left, and no part of what it
  // offers can be completed safely.
  final app = ref.read(appControllerProvider.notifier);
  final lease = app.leaseIdentity();
  final stack = ref.read(realStackProvider);
  final storage = ref.read(storageProvider);
  final messaging = ref.read(messagingServiceProvider);
  final listener = stack?.yggdrasilListener;
  final offer = stack?.yggdrasilContactInvite;
  Future<bool> yggEnabled() async {
    if (listener == null || !listener.canAdvertise) return false;
    try {
      return await storage.getSetting(yggdrasilSetting) == '1' &&
          await listener.hasLocalAddress() &&
          context.mounted &&
          app.holdsIdentity(lease) &&
          identical(stack, ref.read(realStackProvider)) &&
          !ref.read(p2pPolicyProvider.notifier).localAnonymous;
    } catch (_) {
      return false;
    }
  }

  final share =
      offer != null &&
      await yggEnabled() &&
      ref.read(p2pPolicyProvider) == P2PGlobalPolicy.allowAll;
  if (!context.mounted || !app.holdsIdentity(lease)) return;

  await showAppModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (sheetCtx) {
      // Closes the sheet and reports nothing: an operation that did not happen
      // must not look like one that did.
      bool abandonedIfSwitched() {
        if (app.holdsIdentity(lease)) return false;
        if (sheetCtx.mounted) Navigator.of(sheetCtx).pop();
        return true;
      }

      return InviteExchangeSheet(
        myInvite: ref.read(myInviteProvider),
        yggInvite: share ? offer.toUri() : null,
        onAddContact: (invite) async {
          if (abandonedIfSwitched()) return;
          // Guard: redeeming your OWN invite would silently open a nonsensical
          // self-chat. Tell the user instead of pretending it worked.
          final me = ref.read(appControllerProvider).identity?.nodeId;
          if (me != null && invite.nodeId == me) {
            if (sheetCtx.mounted) Navigator.of(sheetCtx).pop();
            if (context.mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text(AppL10n.of(context).inviteIsSelf)),
              );
            }
            return;
          }
          final endpoint = invite.transport;
          final ygg = endpoint != null && isYggdrasilTransport(endpoint);
          if (ygg) {
            final l = AppL10n.of(sheetCtx);
            final consent = await showDialog<bool>(
              context: sheetCtx,
              builder: (dialog) => AlertDialog(
                title: Text(l.inviteYggConnect),
                content: Text(l.inviteYggConnectHint),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(dialog, false),
                    child: Text(l.actionCancel),
                  ),
                  FilledButton(
                    onPressed: () => Navigator.pop(dialog, true),
                    child: Text(l.actionContinue),
                  ),
                ],
              ),
            );
            if (!sheetCtx.mounted || abandonedIfSwitched() || consent != true) {
              return;
            }
            final allowed =
                isCanonicalYggdrasilEndpoint(endpoint) &&
                invite.nonce.isNotEmpty &&
                await yggEnabled() &&
                await ref
                    .read(p2pPolicyProvider.notifier)
                    .allowsPeer(invite.nodeId);
            if (!sheetCtx.mounted || abandonedIfSwitched()) return;
            if (!allowed || !await yggEnabled()) {
              if (sheetCtx.mounted) {
                ScaffoldMessenger.of(
                  sheetCtx,
                ).showSnackBar(SnackBar(content: Text(l.inviteYggUnavailable)));
              }
              return;
            }
          }
          if (!sheetCtx.mounted || abandonedIfSwitched()) return;
          if (ygg) {
            try {
              if (!await messaging.stageYggdrasilRequest(invite)) return;
            } catch (_) {
              // An unavailable profile must not authorize a new direct dial.
              return;
            }
            if (!sheetCtx.mounted || abandonedIfSwitched()) return;
          }
          // A failed dial must still allow queuing the greeting.
          try {
            await stack?.addContact(invite);
          } catch (_) {}
          // No contact is recorded yet — opening the chat lets the user send a
          // connection request (the first message becomes the greeting).
          if (abandonedIfSwitched()) return;
          if (sheetCtx.mounted) Navigator.of(sheetCtx).pop();
          if (context.mounted) context.push('/chat/${invite.nodeId.hex}');
        },
        onImportPeers: (peers) async {
          if (abandonedIfSwitched()) return;
          // A `veil:peers?` entry-node share: add each as a bootstrap peer (it
          // carries a real transport, so addContact dials it) — NO contact, NO
          // chat. Failures (already known) must not block the rest.
          var added = 0;
          // Counted only when the call actually happened (audit X-17). With
          // `stack?.addContact` the null case did nothing and still incremented,
          // so a user with no running stack was told "N peers imported" and
          // nothing had been. The loop is skipped entirely when there is no
          // stack, and the same "0 imported" message tells the truth.
          if (stack != null) {
            for (final p in peers) {
              try {
                await stack.addContact(p);
                added++;
              } catch (_) {}
            }
          }
          if (abandonedIfSwitched()) return;
          if (sheetCtx.mounted) Navigator.of(sheetCtx).pop();
          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(AppL10n.of(context).peersImported(added))),
            );
          }
        },
        onAddNickname: (name) async {
          if (abandonedIfSwitched()) return;
          // `@name` → verified DHT resolve → the owner's node id becomes the
          // peer, the name→id binding is pinned (an owner change later WARNS,
          // never re-points), then the normal first-message consent flow.
          final l = AppL10n.of(context);
          if (sheetCtx.mounted) Navigator.of(sheetCtx).pop();
          void toast(String msg) {
            if (context.mounted) {
              ScaffoldMessenger.of(
                context,
              ).showSnackBar(SnackBar(content: Text(msg)));
            }
          }

          try {
            final selfHex = await messaging.savedSelfHex();
            final self = NodeId.fromHex(selfHex).bytes;
            final norm = veil.normalizeNickname(name);
            final resolved = await veil.resolveNicknameAsync(
              selfNodeId: self,
              name: norm,
            );
            if (resolved == null) {
              toast(l.nicknameNotFound);
              return;
            }
            final ownerHex = NodeId(resolved.ownerNodeId).hex;
            if (ownerHex == selfHex) {
              toast(l.nicknameIsSelf);
              return;
            }
            // The resolve is a network round trip, the longest wait in this
            // sheet: checked again before the write and the navigation.
            if (!app.holdsIdentity(lease)) return;
            await savePeerNickname(storage, ownerHex, norm);
            ref.invalidate(peerNicknameProvider(ownerHex));
            if (!app.holdsIdentity(lease)) return;
            if (context.mounted) context.push('/chat/$ownerHex');
          } catch (e) {
            toast(shownCause(e, kind: 'nickname'));
          }
        },
      );
    },
  );
}

/// Telegram-style main drawer for the drawer placements (left/right):
/// identity header, then the FOLDERS (All + one tile per folder + new
/// folder; long-press / right-click a folder for rename/delete), then the
/// app MENU (add contact / network / settings). Selecting a folder closes
/// the drawer — the app-bar title then names the active folder.
class HomeNavigationDrawer extends ConsumerWidget {
  const HomeNavigationDrawer({
    super.key,
    required this.folders,
    required this.selected,
    required this.onCreateGroup,
  });
  final List<ChatFolder> folders;
  final String? selected;
  final Future<void> Function() onCreateGroup;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppL10n.of(context);
    final scheme = Theme.of(context).colorScheme;
    final count = _unreadCounter(ref);
    final anon = ref.read(appControllerProvider.notifier).activeIsAnonymous;
    final presentation = ref.watch(selfPresentationProvider);
    final label = presentation.label;
    void select(String? id) {
      ref.read(selectedFolderProvider.notifier).state = id;
      Navigator.of(context).pop(); // close the drawer
    }

    void go(String path) {
      Navigator.of(context).pop();
      context.push(path);
    }

    // Layout (user remark #4, 2026-07-10): header and SAVED MESSAGES pinned
    // at the top, the folder block alone scrolls when it outgrows the space,
    // and the app menu (add contact / network / settings) stays pinned at
    // the bottom — many folders must never push the menu off-screen.
    return Drawer(
      child: SafeArea(
        child: Column(
          children: [
            // Identity header, Telegram-style: who am I right now (and
            // whether this identity routes anonymously).
            Container(
              color: scheme.surfaceContainerHighest,
              padding: const EdgeInsets.fromLTRB(16, 24, 16, 16),
              child: Row(
                children: [
                  IdentityAvatar(
                    radius: 24,
                    fallback: Text(
                      label.characters.first.toUpperCase(),
                      style: const TextStyle(fontSize: 20),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: InkWell(
                      onTap: () => go('/settings/account'),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            label,
                            key: const ValueKey('self-menu-name'),
                            style: Theme.of(context).textTheme.titleMedium,
                            overflow: TextOverflow.ellipsis,
                          ),
                          if (presentation.nodeId != null)
                            Text(
                              presentation.nodeId!,
                              key: const ValueKey('self-menu-node-id'),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                        ],
                      ),
                    ),
                  ),
                  if (ref.watch(
                    appControllerProvider.select(
                      (s) => s.isMaster && s.identities.length > 1,
                    ),
                  ))
                    IconButton(
                      tooltip: l.settingsSwitchIdentity,
                      icon: const Icon(Icons.switch_account_outlined),
                      onPressed: () {
                        Navigator.of(context).pop();
                        AccountSettingsScreen.switchIdentity(context, ref);
                      },
                    ),
                  if (anon)
                    Icon(Icons.shield_moon, size: 20, color: scheme.primary),
                ],
              ),
            ),
            // Saved Messages — always first, always visible.
            Builder(
              builder: (_) {
                if (ref.watch(appControllerProvider).identity == null) {
                  return const SizedBox.shrink();
                }
                final self = ref.watch(
                  savedMessagesPeerProvider(
                    ref.watch(messagingServiceProvider),
                  ),
                );
                return ListTile(
                  leading: const Icon(Icons.bookmark_outline),
                  title: Text(l.savedMessages),
                  onTap: self.value == null
                      ? null
                      : () => go('/chat/${self.requireValue.hex}'),
                );
              },
            ),
            const Divider(height: 1),
            // Folders — the chat filter this drawer replaces the chip bar
            // for. Each carries the sum of unread messages in its
            // conversations. This block alone scrolls.
            Expanded(
              child: ListView(
                padding: EdgeInsets.zero,
                children: [
                  ListTile(
                    leading: const Icon(Icons.forum_outlined),
                    title: Text(l.chatsFolderAll),
                    selected: selected == null,
                    trailing: _badgeOrNull(count(null)),
                    onTap: () => select(null),
                  ),
                  for (final f in folders)
                    GestureDetector(
                      onSecondaryTap: () => folderMenu(context, ref, f),
                      child: ListTile(
                        leading: const Icon(Icons.folder_outlined),
                        title: Text(
                          f.name.isEmpty ? l.chatsFolderUnnamed : f.name,
                        ),
                        selected: selected == f.id,
                        trailing: _badgeOrNull(count(f)),
                        onTap: () => select(f.id),
                        onLongPress: () => folderMenu(context, ref, f),
                      ),
                    ),
                  ListTile(
                    leading: const Icon(Icons.create_new_folder_outlined),
                    title: Text(l.chatsFolderNew),
                    onTap: () => createFolderDialog(context, ref),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            // App menu — pinned to the bottom.
            ListTile(
              leading: const Icon(Icons.person_add_alt_1_outlined),
              title: Text(l.inviteAddContact),
              onTap: () {
                Navigator.of(context).pop();
                showAddContactSheet(context, ref);
              },
            ),
            ListTile(
              leading: const Icon(Icons.group_add_outlined),
              title: Text(l.groupCreateTitle),
              onTap: () {
                Navigator.of(context).pop();
                // Let the drawer finish its pop before presenting the dialog
                // from the still-mounted ChatsScreen owner.
                WidgetsBinding.instance.addPostFrameCallback(
                  (_) => unawaited(onCreateGroup()),
                );
              },
            ),
            ListTile(
              leading: const Icon(Icons.diversity_3_outlined),
              title: Text(l.navCommunities),
              onTap: () {
                Navigator.of(context).pop();
                context.push('/spaces');
              },
            ),
            ListTile(
              leading: const Icon(Icons.call_outlined),
              title: IdentityTitle(l.navCalls, section: 'calls'),
              onTap: () => go('/calls'),
            ),
            ListTile(
              leading: const Icon(Icons.hub_outlined),
              title: Text(l.navNetwork),
              onTap: () => go('/network'),
            ),
            ListTile(
              leading: const Icon(Icons.settings_outlined),
              title: Text(l.navSettings),
              onTap: () => go('/settings'),
            ),
            // Lock the app (moved here from settings — a session action, not a
            // setting). Error-tinted like other destructive/exit affordances.
            ListTile(
              leading: Icon(
                Icons.lock,
                color: Theme.of(context).colorScheme.error,
              ),
              title: Text(
                l.settingsLockNow,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
              onTap: () =>
                  ref.read(appControllerProvider.notifier).lockFromUi(),
            ),
          ],
        ),
      ),
    );
  }
}

/// Horizontal folder selector under the app bar: "All" + one chip per folder,
/// plus a manage (⋯) chip. Tapping a chip switches the filter; long-press on a
/// folder chip opens its rename/delete menu.
class _FolderBar extends ConsumerWidget {
  const _FolderBar({required this.folders, required this.selected});
  final List<ChatFolder> folders;
  final String? selected;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppL10n.of(context);
    final count = _unreadCounter(ref);
    return SizedBox(
      height: 48,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
            child: ChoiceChip(
              label: _chipLabel(l.chatsFolderAll, count(null)),
              selected: selected == null,
              onSelected: (_) =>
                  ref.read(selectedFolderProvider.notifier).state = null,
            ),
          ),
          for (final f in folders)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
              child: GestureDetector(
                onLongPress: () => folderMenu(context, ref, f),
                onSecondaryTap: () => folderMenu(context, ref, f),
                child: ChoiceChip(
                  label: _chipLabel(
                    f.name.isEmpty ? l.chatsFolderUnnamed : f.name,
                    count(f),
                  ),
                  selected: selected == f.id,
                  onSelected: (_) =>
                      ref.read(selectedFolderProvider.notifier).state = f.id,
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
            child: ActionChip(
              avatar: const Icon(Icons.add, size: 18),
              label: Text(l.chatsFolderNew),
              onPressed: () => createFolderDialog(context, ref),
            ),
          ),
        ],
      ),
    );
  }
}

/// Chip content for the folder bar: name + unread badge when non-zero.
Widget _chipLabel(String name, int unread) => Row(
  mainAxisSize: MainAxisSize.min,
  children: [
    Text(name),
    if (unread > 0) ...[const SizedBox(width: 6), _UnreadBadge(unread)],
  ],
);

Widget? _badgeOrNull(int count) => count == 0 ? null : _UnreadBadge(count);

/// Rounded unread counter shared by the folder drawer tiles and chip bar
/// (sum of unread MESSAGES in the folder, capped at "999+").
class _UnreadBadge extends StatelessWidget {
  const _UnreadBadge(this.count);
  final int count;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // A bare number is what a sighted reader gets from POSITION — it sits on a
    // folder row, so it is obviously that folder's unread count. A screen
    // reader has no position: it read out "7" after the folder name and left
    // the person to guess what seven meant. The label says which seven; the
    // digits themselves are excluded so it is not announced twice, and the
    // capped "999+" stays visual only — the label carries the real count.
    return Semantics(
      label: AppL10n.of(context).trayUnread('$count'),
      child: ExcludeSemantics(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
          decoration: BoxDecoration(
            color: scheme.primary,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Text(
            unreadBadgeText(count),
            style: TextStyle(
              color: scheme.onPrimary,
              fontSize: 11,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );
  }
}

/// Rename/delete menu for one folder. Shared by the chip bar and the drawer.
Future<void> folderMenu(
  BuildContext context,
  WidgetRef ref,
  ChatFolder f,
) async {
  final editors = ref.read(folderEditorsProvider);
  final l = AppL10n.of(context);
  await showAppModalBottomSheet<void>(
    context: context,
    builder: (sheet) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            leading: const Icon(Icons.edit_outlined),
            title: Text(l.chatsFolderRename),
            onTap: () async {
              Navigator.of(sheet).pop();
              final name = await _promptFolderName(context, f.name);
              if (name != null) {
                await Future.wait(
                  editors.map((service) => service.renameFolder(f.id, name)),
                );
              }
            },
          ),
          ListTile(
            leading: const Icon(Icons.delete_outline),
            title: Text(l.chatsFolderDelete),
            onTap: () async {
              Navigator.of(sheet).pop();
              await Future.wait(
                editors.map((service) => service.deleteFolder(f.id)),
              );
            },
          ),
        ],
      ),
    ),
  );
}

/// Prompt for a new folder name and create it. Shared with the "+" chip.
Future<void> createFolderDialog(BuildContext context, WidgetRef ref) async {
  final name = await _promptFolderName(context, '');
  if (name == null || name.isEmpty) return;
  await ref.read(messagingServiceProvider).createFolder(name);
}

Future<String?> _promptFolderName(BuildContext context, String initial) {
  final l = AppL10n.of(context);
  final ctl = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (dialog) => AlertDialog(
      title: Text(l.chatsFolderName),
      content: TextField(controller: ctl, autofocus: true),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialog).pop(),
          child: Text(l.actionCancel),
        ),
        FilledButton(
          onPressed: () => Navigator.of(dialog).pop(ctl.text.trim()),
          child: Text(l.actionSave),
        ),
      ],
    ),
  ).whenComplete(ctl.dispose);
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.l, required this.onStart});
  final AppL10n l;
  final VoidCallback onStart;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.forum_outlined,
            size: 64,
            color: Theme.of(context).colorScheme.outline,
          ),
          const SizedBox(height: 16),
          Text(l.chatsEmpty, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          Text(l.chatsEmptyHint, style: Theme.of(context).textTheme.bodyMedium),
          const SizedBox(height: 24),
          FilledButton.tonal(
            onPressed: onStart,
            child: Text(l.chatNewMessageHint),
          ),
        ],
      ),
    );
  }
}

/// The owning identity's name on a unified row. Without it two rows for the
/// same peer are indistinguishable, and the user cannot tell which of their
/// identities a conversation belongs to.
class _IdentityTag extends StatelessWidget {
  const _IdentityTag({required this.label});
  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: scheme.secondaryContainer,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: 11, color: scheme.onSecondaryContainer),
      ),
    );
  }
}

class _InboxTitle extends ConsumerWidget {
  const _InboxTitle({required this.folder});
  final ChatFolder? folder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppL10n.of(context);
    final filter = ref.watch(unifiedInboxFilterProvider);
    final workspace = ref.watch(workspaceFoldersProvider);
    final rows =
        (ref.watch(unifiedInboxProvider).asData?.value ??
                const <UnifiedInboxEntry>[])
            .where((e) => workspace.includes(folder?.id, e));
    final counts = unifiedInboxUnreadByLabel(rows);
    return IdentityTitle(
      folder?.name ?? l.navChats,
      section: 'inbox',
      filter: filter,
      onFilter: (label) =>
          ref.read(unifiedInboxFilterProvider.notifier).state = label,
      unread: counts,
      totalUnread: unifiedInboxUnread(rows),
    );
  }
}

int Function(ChatFolder?) _unreadCounter(WidgetRef ref) {
  if (!ref.watch(unifiedInboxEnabledProvider)) {
    final convos =
        ref.watch(conversationsProvider).value ?? const <Conversation>[];
    return (folder) => folderUnreadCount(convos, folder);
  }
  final workspace = ref.watch(workspaceFoldersProvider);
  final filter = ref.watch(unifiedInboxFilterProvider);
  final entries = filterUnifiedInbox(
    ref.watch(unifiedInboxProvider).asData?.value ?? const [],
    ref.watch(unifiedInboxIdentitiesProvider).contains(filter) ? filter : null,
  );
  return (folder) => unifiedInboxUnread(
    entries.where((e) => workspace.includes(folder?.id, e)),
  );
}

/// One recency-ordered inbox across every unlocked identity.
class _UnifiedInboxBody extends ConsumerWidget {
  final ChatFolder? folder;
  const _UnifiedInboxBody({
    required this.folder,
    super.key,
    required this.l,
    required this.groups,
    required this.onStart,
  });

  final AppL10n l;
  final List<GroupListEntry> groups;
  final VoidCallback onStart;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final labels = ref.watch(unifiedInboxIdentitiesProvider);

    var filter = ref.watch(unifiedInboxFilterProvider);
    // An identity that left the session must not keep the list filtered to
    // nothing.
    if (filter != null && !labels.contains(filter)) filter = null;
    final memberships = sharedMemberships(
      ref,
      groups,
      spaces: false,
      filter: filter,
    );
    final scopedGroups = [
      if (folder == null)
        for (final rows in memberships.values) rows.values.first,
    ];
    return ref
        .watch(unifiedInboxProvider)
        .when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (e, st) =>
              AsyncErrorView(error: e, stack: st, where: 'unified-chats'),
          data: (all) {
            if (all.isEmpty &&
                groups.isEmpty &&
                memberships.isEmpty &&
                filter == null) {
              return _EmptyState(l: l, onStart: onStart);
            }
            final workspace = ref.watch(workspaceFoldersProvider);
            final entries = filterUnifiedInbox(
              all,
              filter,
            ).where((e) => workspace.includes(folder?.id, e));
            final live = entries
                .where((e) => !e.archived)
                .toList(growable: false);
            final archived = entries
                .where((e) => e.archived)
                .toList(growable: false);
            Widget row(UnifiedInboxEntry e) => _ConversationTile(
              key: ValueKey('unified-row-${e.key}'),
              conversation: e.conversation,
              identityLabel: e.identityLabel,
              savedSelf: e.savedSelf,
              onOpen: () => openUnifiedInboxEntry(context, ref, e),
            );
            // Keep only indices until a row enters the viewport.
            final rows =
                <({int time, bool pinned, int index, bool group})>[
                  for (final (i, e) in live.indexed)
                    (
                      time: e.sortMs,
                      pinned: e.conversation.peer.pinned,
                      index: i,
                      group: false,
                    ),
                  for (final (i, g) in scopedGroups.indexed)
                    (time: g.lastTs, pinned: false, index: i, group: true),
                ]..sort((a, b) {
                  if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
                  if (a.time != b.time) return b.time.compareTo(a.time);
                  if (a.group != b.group) return a.group ? 1 : -1;
                  return a.index.compareTo(b.index);
                });
            return Column(
              children: [
                Expanded(
                  child: (rows.isEmpty && archived.isEmpty)
                      ? Center(child: Text(l.chatsFolderEmpty))
                      : ListView.separated(
                          itemCount: rows.length + (archived.isEmpty ? 0 : 1),
                          separatorBuilder: (_, _) =>
                              const Divider(height: 1, indent: 72),
                          itemBuilder: (_, index) {
                            if (index == rows.length) {
                              return ExpansionTile(
                                leading: const Icon(Icons.archive_outlined),
                                title: Text(
                                  '${l.chatsArchiveSection} (${archived.length})',
                                ),
                                children: [for (final e in archived) row(e)],
                              );
                            }
                            final r = rows[index];
                            return r.group
                                ? GroupTile(
                                    entry: scopedGroups[r.index],
                                    onOpen: () => openMembership(
                                      context,
                                      ref,
                                      memberships[scopedGroups[r.index]
                                          .groupId
                                          .hex]!,
                                      spaces: false,
                                    ),
                                    members:
                                        memberships[scopedGroups[r.index]
                                            .groupId
                                            .hex],
                                  )
                                : row(live[r.index]);
                          },
                        ),
                ),
              ],
            );
          },
        );
  }
}

class _ConversationTile extends ConsumerWidget {
  const _ConversationTile({
    super.key,
    required this.conversation,
    this.identityLabel,
    this.savedSelf,
    this.onOpen,
  });
  final Conversation conversation;

  /// Non-null for a unified-inbox row: the identity that OWNS this chat, which
  /// is usually not the active one. Null keeps the exact single-identity row.
  final String? identityLabel;

  /// The owning identity's Saved Messages address (unified rows only).
  final NodeId? savedSelf;

  /// Owner-verified open (unified rows only).
  final VoidCallback? onOpen;

  /// Long-press (touch) / right-click (desktop) → the SHARED conversation
  /// management sheet (rename / pin / mute / auto-delete / block / clear /
  /// delete) — the same actions as the in-chat menu, now reachable from the
  /// chats list. No onDeleted callback: the list just refreshes after a delete.
  void _showActions(BuildContext context, WidgetRef ref) {
    showConversationActions(context, ref, conversation.peer);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppL10n.of(context);
    final scheme = Theme.of(context).colorScheme;
    final last = conversation.lastMessage;
    final recommendation = last == null
        ? null
        : parseSpaceRecommendationMessage(last.body);
    final status = conversation.peer.status;
    final self = identityLabel != null
        ? savedSelf
        : ref
              .watch(
                savedMessagesPeerProvider(ref.watch(messagingServiceProvider)),
              )
              .value;
    final isSaved = conversation.peer.nodeId == self;
    // The management sheet writes through the ACTIVE identity's storage, so it
    // must not be offered for another identity's row.
    final ownsRow =
        identityLabel == null ||
        identityLabel == ref.watch(activeIdentityProvider);
    final label = isSaved ? l.savedMessages : conversation.peer.label;
    final fallback = isSaved
        ? const Icon(Icons.bookmark_outline, size: 20)
        : Text(label.isEmpty ? '?' : label.characters.first.toUpperCase());
    final notificationMode = conversation.peer.notificationModeAt(
      DateTime.now(),
    );

    // Saved Messages is a chat with yourself — never a consent state, even if
    // an older build left a stale pendingIncoming self-contact behind.
    final (String? hint, Color? hintColor) = isSaved
        ? (null, null)
        : switch (status) {
            // These three were English in every build — the only user-visible
            // text in the app that never went through the ARB at all, which is
            // the mistake the reachability gate cannot see (it watches for
            // keys with no call site, not call sites with no key).
            ContactStatus.pendingIncoming => (
              '● ${l.chatListWantsToConnect}',
              scheme.primary,
            ),
            ContactStatus.pendingOutgoing => (
              l.chatListRequestSent,
              scheme.onSurfaceVariant,
            ),
            ContactStatus.blocked => (l.chatListBlocked, scheme.error),
            ContactStatus.accepted => (null, null),
          };

    return GestureDetector(
      onSecondaryTap: ownsRow ? () => _showActions(context, ref) : null,
      // The actions for a conversation are behind a long press and a
      // right-click, with nothing on screen saying so — and a screen reader
      // announced the row as a plain tap target, so for its users the actions
      // did not exist at all. `onLongPressHint` is what VoiceOver and
      // TalkBack read out for that gesture; the string for it was written and
      // never attached.
      child: Semantics(
        onLongPressHint: ownsRow ? AppL10n.of(context).chatMoreActions : null,
        child: ListTile(
          // IdentityAvatar asks the active service to refresh the peer photo.
          // A foreign conversation must never initiate that request.
          leading: ownsRow
              ? IdentityAvatar(
                  peerHex: isSaved ? '' : conversation.peer.nodeId.hex,
                  fallback: fallback,
                )
              : CircleAvatar(radius: 24, child: fallback),
          title: Row(
            children: [
              if (conversation.peer.pinned)
                Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: Icon(
                    Icons.push_pin,
                    size: 14,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              Flexible(child: Text(label, overflow: TextOverflow.ellipsis)),
              if (identityLabel != null)
                Flexible(
                  child: Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: _IdentityTag(label: identityLabel!),
                  ),
                ),
              if (notificationMode != NotificationMuteMode.all)
                Padding(
                  padding: const EdgeInsets.only(left: 4),
                  child: notificationMuteModeIndicator(
                    context,
                    notificationMode,
                    key: ValueKey(
                      'chat-notification-${notificationMode.name}-${conversation.id}',
                    ),
                    size: 14,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
            ],
          ),
          subtitle: hint != null
              ? Text(hint, style: TextStyle(color: hintColor))
              : (last == null
                    ? null
                    : (last.isFile ||
                              isChatDeletedMarker(last.body) ||
                              disappearingMarkerSeconds(last.body) != null ||
                              recommendation != null
                          ? Text(
                              // Attachments render the shared human kind label
                              // (voice/video notes/stickers travel under opaque
                              // uuid container names — never show those); the
                              // system markers render their notice, because the
                              // stored body is a token nobody should ever read.
                              last.isFile
                                  ? messagePreviewText(l, last)
                                  : (isChatDeletedMarker(last.body)
                                        ? l.chatDeletedByPeer
                                        : (disappearingPreview(l, last.body) ??
                                              recommendation?.name ??
                                              last.body)),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            )
                          : FormattedText(
                              last.body,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ))),
          trailing: (!isSaved && status == ContactStatus.pendingIncoming)
              ? Icon(Icons.fiber_new, color: scheme.primary)
              // Same bare number, on the row that matters most: the only thing
              // announced after the contact's name was the digit itself.
              : (conversation.unread > 0
                    ? Semantics(
                        label: l.trayUnread('${conversation.unread}'),
                        child: ExcludeSemantics(
                          child: Badge(label: Text('${conversation.unread}')),
                        ),
                      )
                    : null),
          onTap:
              onOpen ??
              () => context.push('/chat/${conversation.peer.nodeId.hex}'),
          onLongPress: ownsRow ? () => _showActions(context, ref) : null,
        ),
      ),
    );
  }
}

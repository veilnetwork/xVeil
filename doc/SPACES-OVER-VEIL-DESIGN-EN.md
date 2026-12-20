# Communities (`Space`) over Veil

[Русский](SPACES-OVER-VEIL-DESIGN.md)

**Implementation check · 2026-12-20**

The July decision and its interim verification report follow. Subsequent
changes introduced [public subscriptions without membership](../lib/state/group_service_public_subscriptions.dart),
[moderation appeals](../lib/state/group_service_moderation_appeals.dart)
and [active, archived and deleted state transitions](../lib/domain/space_lifecycle.dart)
in the [group service](../lib/state/group_service.dart). Pending items below
describe the original checkpoint. The separate [secret channel proposal](SECRET-CHANNEL-DESIGN.md)
was rejected. Secret Space visibility and restricted channel access remain
distinct settings. Local protection depends on the [storage mode](STORAGE-MODES.md).

---

Architectural decision following the code review of 2026-07-22. The original
community product brief supplies use cases. It does not prescribe a server
architecture or a SQL schema.

## 1. Main decision

`Space` replaces standalone channels. User group chats remain independent.
Both use the existing `manifest + CONTROL-LOG + per-author log + epoch keys + XOR
anti-entropy` network core. Their wire kinds and user semantics remain
separate. A group chat is never implicitly a Space.

The interface keeps these distinctions:

* direct and group conversations live in Chats outside any `Space`,
* communities are top-level entities,
* text and voice channels exist only inside communities,
* posts belong to a separate community feed, distinct from channel messages.

A group chat has a group-wide message log and its own route. A future ACL
group within a Space would only group members for role assignment and have
no feed or navigation of its own.

## 2. Authoritative validation without a server

Veil has no central server to trust with an ACL. Every node implementation
must check signatures, causality, membership epoch, author permissions and
scope identically at each of these boundaries.

1. Before storing an incoming entry.
2. Before relaying it.
3. Before serving a message, post or media through an API or content service.
4. Before applying a local change from the UI, REST or a background task.

A node never stores, relays or displays an invalid entry. Hiding a UI
control cannot enforce access rights. Ambiguity causes rejection.

## 3. Network components of a Space

```text
signed SpaceManifest
        │
        ├── signed SpaceControlLog
        │     membership · roles · channels · policies · moderation · epochs
        │
        ├── channel logs
        │     per-author messages · reactions · media references
        │
        ├── SpacePost logs
        │     shared feed posts, separate from channel messages
        │
        └── content-addressed MediaObject
              encrypted pieces · manifests · holder discovery
```

Active members distribute community information. Their authorized devices
store and serve signed objects they have permission to hold. Ordinary messages
and reactions travel over the existing XOR overlay. Each member synchronizes
with its `k` nearest members, and anti-entropy repairs gaps. Control entries and
new epoch envelopes can use more reliable bounded fanout because losing a
revocation is more dangerous than sending extra traffic.

A public feed subscriber can cache and serve only signed public `SpacePost` and
`MediaObject` objects. Subscribing grants no membership or access to channel,
control or epoch data.

## 4. Canonical v1 entities

### `SpaceManifest`

The immutable genesis signed by the owner contains:

* `space_id` (preserving the existing `group_id` during migration),
* genesis key and owner,
* name, description, avatar and cover content IDs,
* visibility of `public`, `private` or `secret`,
* discovery enabled only for `public` and `private`, never `secret`,
* creation date and protocol version.

Name and description changes use typed `SpaceControlEntry` operations.
Folding them yields the current state without rewriting genesis.
Visibility remains immutable in genesis. A transition among `public`,
`private` and `secret` affects discovery, distribution and key access, and thus
requires a separate atomic transition and rekey protocol. A field update
cannot achieve this. The manifest is signed. A group chat manifest has its
own kind and format. Conversion to a Space requires an explicit owner action,
separate user confirmation and safe data migration.

### Membership and subscription

Membership belongs to the signed control log. The v1 network states are:

* `active`,
* `suspended`,
* `left`,
* `banned`.

`pending` is a local request or invitation awaiting an accepted signed
control entry. It grants no access and never propagates as active membership.

An invitation is a small, separate, durable frame between accepted contacts.
It carries a random ID, `space_id`, inviter and invitee, proposed role, expiry
and minimal display metadata. It excludes the control log, roster, messages,
content IDs and epoch envelopes. A `secret` Space even omits its name.
The recipient stores the proposal in hidden-volume and explicitly accepts or
declines. Acceptance alone grants nothing. The inviter rechecks the current
`SpaceAcl`, publishes a standard signed `addMember`, rotates the membership
epoch and only then sends a snapshot. A new Space materializes on the receiving
node only with an accepted, unexpired local invitation and a valid folded
log containing a grant to this node from the same authenticated inviter.
An unsolicited snapshot from a contact is rejected. The transport sends
a durable ACK for a proposal or decision only after local persistence.

For a public Space the owner or admin can issue a time-limited bearer link
`xveil://space/v1#…`. It contains only a strict ticket with `space_id`,
authenticated approver, display name and expiry. It carries no control log,
roster, content IDs or keys. A request from a non-contact is accepted only
while the approver still holds that exact ticket, the Space remains active
and public, and the requester is unblocked and passes the cooldown.
The request includes the ticket hash so changing routing or display fields
breaks the binding. Access requires a normal signed `addMember`. The requester
materializes the Space only after matching the local outbox request to a
verified grant in a full snapshot. Unsolicited snapshots and guessed ACKs are
rejected. Global public discovery needs a separate protocol for search and
public holder records that keeps control, channel and epoch data private.

`SpaceSubscription` consists of a local user record and a signed public feed
cursor. It stays outside the membership log and receives no keys.

### Channels

A `SpaceControlEntry` creates a channel and always includes `space_id`.
Version 1 requires:

* text channels,
* voice channels,
* category and order,
* archive and default flags,
* a history policy for new members,
* optional per-channel ACL and epoch overrides.

Live call state stays outside the channel record. `VoiceSession` and its
participants use short-lived, signed presence and call frames with a TTL.
Open voice uses wire v2 with signed `channelId`. Restricted voice uses v3
with signed `channelId + channelEpoch` inside channel-key AEAD. Only a call
log or moderation trace may survive completion, if allowed.

### Posts

`SpacePost` is a distinct signed type containing content blocks and references
to shared `MediaObject` entries. It has its own encoding. The shared feed uses
chronological order and a stable `(published_at, post_id)` cursor.

Reactions reuse a single signed per-author reaction log, but each target
must specify the `message` or `spacePost` namespace. Legacy V1/V2 reactions
always mean `message`. Public V3 and encrypted V4 keep matching `<author>:<seq>`
identifiers for a message and a post from collapsing into one LWW key.
In private and secret Spaces the membership-epoch ciphertext contains the
target, emoji and namespace, with V4 bound to the AEAD AAD. Only existing,
visible roots accept and serve reactions. An immutable tombstone stops serving
and forbids further toggles. The signed rows remain local audit and fork evidence.

Restricted channels use separate ciphertext-only V7/V8 reactions.
Only `channelId` and `channelEpoch` remain visible. Channel-epoch AEAD covers
the target, emoji and namespace. V7 serves the active original lifecycle
generation. V8 additionally binds the ciphertext to a restored generation.
Snapshots, live deltas and a separate channel reaction gap vector serve
a row only to a current ACL recipient with the matching historical key.
The lifecycle terminal head hashes the visibility scope, preventing an
invisible restricted reaction from consuming that author's visible public prefix.

### Rules

Community rules form a sequence of immutable `SpaceRulesVersion` records in
the signed control log. Each includes the full text, a separate summary,
author, publication time, effective time and exact previous version.
Only the effective owner publishes the next version. Concurrent stale
versions are deterministically rejected.

Each member accepts the rules by signing a separate control entry.
The fold tracks the latest accepted version and date per member. After
publication of a new version, previous acceptance remains audit evidence
and status changes to `requiresAcceptance` until the member acts again.
The UI and API must provide the full text alongside the summary.

### Moderation and immutable audit

Community moderation uses `ControlEntry` v8 in the same signed control log.
`SpaceModerationAction` records the action kind, target, scope, reason,
time, optional expiry and exact `<author>:<seq>` reference to a message or
post. Revocation uses a separate signed `SpaceModerationRevocation`.
The original entry is never rewritten.

`SpaceAcl` computes restrictions at the causal point of each operation,
separately for messages, posts and voice sessions. A ban removes a member
and rotates the epoch as for any membership revocation. A signed unban
allows future consent or invitation without restoring membership or old keys.
Moderator deletion excludes content from responses and reachable media
grants while retaining the signed row and action as audit and fork evidence.

Only `Space` allows this wire format. User group chats retain lightweight
roster control and remain in Chats. Restricted text channel moderator
deletion uses `ControlEntry` v14. Only the `spaceId`, `channelId`, channel epoch
and ciphertext already visible in restricted V1 remain outside. Channel-key
AEAD protects the target, reason and `<author>:<seq>`. The common fold checks
the signature, chain, policy version, admin-or-higher role and current
channel epoch. After decryption, a separate check verifies text scope and
moderator authority over the hidden target against the exact preceding
control prefix. Only current ACL recipients with the historical key can
see the action. It removes the message from the materialized projection,
outsider audit and reachable media grants. True `secret` channels remain
disabled because their scope must never appear even as shared control-log
routing metadata.
The original proposal defined `SpaceModerationAppeal` as a domain type.
A banned node cannot safely write to the member-only control log.
A separate rate-limited proposal transport and UI were planned for a later layer.

## 5. Permissions without premature complexity

The first migration keeps the proven `owner`, `admin` and `member` roles.
Checks move into a single `SpaceAcl` with
`space/category/channel/posts/moderation/members/settings/encryption/storage` scopes.

The format allows future signed role definitions. Arbitrary role hierarchies
and member groups wait for a use case that these three roles cannot cover.
This reduces possibilities for self-escalation and distributed fold conflicts.

Version 1 rules:

* Explicit deny takes precedence over allow.
* The owner retains protected `manage_members`, `manage_roles`,
  `manage_settings` and `transfer_ownership` rights.
* Changing the last owner requires atomic ownership transfer.
* A member cannot assign or change a role of equal or higher rank.
* Self-promotion is forbidden.
* Checks bind to `policy_version` and causal prerequisites so concurrent
  changes yield the same result at every node.

## 6. Visibility and encryption

### Channel-scoped ACL and the boundary of true secret mode

Every member receives the Space control log and membership epoch key.
An API or UI filter cannot enforce channel access. A member can still read
the signed channel payload and decrypt a message with the shared Space
key. The `restricted` mode requires two connected primitives:

* an encrypted channel-control subtree that keeps the name, description
  and ACL private from unauthorized members,
* a separate channel epoch key with individual envelopes only for authorized
  devices and atomic rotation on ACL or membership revocation.

`ControlEntry` v5 carries only an opaque encrypted channel-control revision.
AEAD protects the name, description and sorted ACL. A separate epoch
descriptor uses `channel_id` as its cryptographic scope. Only authorized
devices receive ML-KEM envelopes. A recipient accepts the entire set of sealed
envelopes only with a valid envelope addressed to itself. It can then distribute
control and key material to other channel holders over P2P without learning
their private keys.

Restricted text messages use a separate v3 wire format and AEAD AAD binding
`space_id`, `channel_id`, channel epoch and signed headers. A channel recipient
proof filters snapshots, deltas and a separate `cg` anti-entropy vector.
Revocation produces a new key and envelope set. The previous scope immediately
stops materializing. Writes stay disabled until rekeying. Current owners
and admins always belong to the V1 ACL and can revoke access without creating
member groups.

True `secret` remains disabled. An opaque revision in the shared Space control
chain still reveals the update, author, time, ciphertext length and recipient
count. Neither the UI nor the API permits `secret` channel creation or labels
`restricted` channels as hidden. A secret channel would need a separate
indistinguishable encrypted subtree and transport outside the shared
per-author control chain.

Restricted V1 supports text, replies and media attachments. Channel-epoch
AEAD encloses a strict CID reference for media metadata. Inline payloads are
rejected. The encrypted file store holds the blob. It travels over encrypted
Veil transport only after a signed channel-scoped content request. The
request binds `channelId` and the current `channelEpoch`. A holder issues a
short-lived serve grant only to a current recipient in the decrypted ACL.
The requester sends requests only to such recipients. A legacy unscoped
request cannot unlock a CID referenced exclusively from channel-encrypted
rows. ACL rotation immediately retires the old epoch. Reactions use a
separate channel-epoch wire format and are likewise revoked by ACL rotation.
Live voice uses signed inner signal v3 and channel-encrypted outer call
frame v2. Fanout is limited to the current ACL. Stale epochs are rejected.
ACL rotation immediately removes revoked media peers and reannounces the
active room to new recipients.

Hiding existence differs from protecting content. The server mode in the
original brief does not apply to Veil.

Supported content modes:

* `publicSigned` makes content public and requires a signature and publishing ACL.
* `privateE2ee` uses a separate channel or Space epoch key and envelopes for
  each authorized device.
* In the original hidden-volume model, encryption at rest is always active.
  It is separate from network E2EE.

A `secret` Space publishes no manifest or discovery record to the DHT.
Its genesis travels by capability-like invitation over an already protected
contact connection. A node outside membership receives no name, channels,
roster or content IDs.

Removal, bans and channel ACL revocations cut off future access by changing
epochs. The UI and documentation must never promise guaranteed erasure of
plaintext already received by another device.

Threshold `k-of-n` is separate from epoch rotation and outside Space v1.

## 7. Storage and deletion

A distributed network cannot guarantee global physical deletion.
The following concepts remain separate:

* a device's local cache and history budget,
* a signed community retention hint for cooperating replicas,
* tombstones and cryptographic revocation that end normal serving and
  future decryption,
* local archiving and pinning.

Background cleanup idempotently deletes unreferenced local encrypted blobs.
A dishonest node may retain a public or previously decrypted copy.
This explicitly limits the model.

`deleted` starts with a signed tombstone and a local recovery window.
The device removes its data after that window. There is no claim of
provable global erasure.

## 8. Original requirements outside the v1 core

| Requirement | Veil decision |
|---|---|
| SQL tables and server database | Signed logs and hidden-volume bundles and indexes |
| Server authorization | Deterministic validation at every ingest, serve and API node |
| Server encryption | Omitted. Hidden-volume at rest and publicSigned/privateE2ee on the wire |
| Universal roles and groups | Extensible format, owner/admin/member in v1 |
| Guaranteed global deletion | Impossible. Tombstones, end of serving, key rotation and local GC |
| Recommendation campaigns | Outside the protocol core. Revisit after Space/feed v1 |
| Algorithmic feed | Chronological cursor only |
| `k-of-n` | Separate future protocol outside ordinary Space policy |
| Appeals UI | Reserve a domain audit reference and build UI after core moderation |

## 9. Migrating standalone channels while preserving group chats

1. `SpaceManifest` and `GroupManifest` may temporarily share a Dart container
   or type alias for compatibility. Every domain, API and UI boundary
   checks `kind/isSpace`.
2. `GroupService` still handles shared transport and storage, exposing
   separate `listGroups` and `listSpaces` for the distinct entities.
3. New communities receive an owner-signed `SpaceManifest` on creation.
4. A group chat stays a group. Conversion may come later as a separate
   owner action. Boot migration never converts chats.
5. A legacy standalone channel gets a Space only after verifying ownership
   and purpose. A synthetic owner is forbidden.
6. Group chats retain `/groups` and `/group/:id`. Only communities use
   `/spaces` and `/space/:id`.

Running migration again must have no effect. Messages, media content IDs,
epoch envelopes and per-author sequences stay unchanged.

## 10. Implementation sequence

1. Signed `SpaceManifest`, explicit kind boundary and separate Group/Space lists.
2. A unified `SpaceAcl` used in control folding, post and message changes,
   content serving and the API.
3. Nested channel manifests and control entries, migration of standalone channels.
4. `SpacePost`, member feed, subscription and cursor, followed by separate public
   distribution and discovery for subscribers outside membership.
5. Communities and Feed navigation once real data exists.
6. Moderation, audit, retention worker and additional roles for actual use cases.

Each stage ends with unit tests, migration tests and two-node or two-device
verification. The required matrix includes macOS, physical Android and iOS
Simulator. Camera, background operation and push also require physical iOS.

## 11. Implementation status

The first end-to-end user flows landed on 2026-07-22:

* The genesis owner signs the v3 wire/storage manifest (`xveil.space`).
* `GroupManifest` temporarily aliases the common wire container. Group chats
  and Spaces have separate kinds and never appear in each other's results.
* `createGroup` creates a group-wide chat. `createSpace` creates a community.
* The UI and `/v1/spaces` accept name, description and genesis visibility.
  Initially a public Space could not become discoverable automatically pending
  a safe public holder and discovery protocol. Owners and admins can later
  change the description through signed `setDescription` in the same control
  log. GUI, headless and API use a common fold without a separate profile store.
* A public Space owner or admin can issue or revoke a capability link.
  Non-contacts send durable requests to join. The owner or admin automatically
  performs an ordinary signed `addMember` for a public Space without manual
  approval. A ticket-bound request grants neither data nor membership.
  Only the verified signed control log authorizes snapshot materialization.
  Revocation, expiry, blocked members and current ACLs are rechecked.
  After restart the durable inbox resumes interrupted work. Repeating an
  already processed request cannot undo a later departure or removal.
* Local discovery selects a runtime by device transport ID rather than identity
  address. A hash-bound device key signs the outer XS carrier. The inner
  announcement preserves the identity address and requires authorization of
  the same key for that identity. Quorum counts identities once across devices.
* Boot anti-entropy never converts group chats. Explicit owner-only conversion
  waits for a separate user scenario.
* Signed Space ingest rejects immutable-root forks and downgrade.
* `SpaceAcl` centralizes basic v1 rights. The control fold requires exact
  `policy_version` agreement.
* Channels are typed, signed children of `Space` in the same control log.
  They have no standalone channel manifest or store.
* A new Space atomically gets a stable default text channel. Messages sign
  `channelId` and unknown channels fail closed on ingest.
* Local serving enforces `fromJoin` and `since`. An ambiguous timestamp tie
  causes rejection. Even `full` cannot promise previous E2EE history to a new
  member. Delivery of older epoch keys was still missing, so actual access
  can be stricter than policy.
* The UI replaced top-level Channels with Communities while keeping group
  chats alongside direct chats in Chats. Text channels open scoped messages.
  Voice channels start an ephemeral session using v2 for open channels and
  channel-epoch v3 for restricted channels. The signed `channelId` must identify
  an active voice channel. Restricted scope also requires the current ACL and
  key epoch. `SpaceChannel` never stores session state. Legacy group-wide call
  v1 remains for compatibility only.
* `/v1/spaces` and `/v1/groups` project separate kinds from shared transport
  and storage and each returns only its own kind.
* New `ControlEntry` rows use wire v2 with continuous per-author `seq` and
  `prevHash` of the exact preceding signed row. Legacy v1 remains readable
  without re-signing. Downgrade to v1 is forbidden after the first v2.
* Space `mute/remove/ban/leave` operations use `ControlEntry` wire v3.
  They sign a `SpacePostBoundary` with the exact terminal `(seq, hash)` of
  the departing generation's posts. This separate version preserved the
  canonical bytes of deployed v2.
* Distinct valid control rows with the same sequence constitute equivocation.
  Both branches and suffixes fail closed regardless of arrival order or hash.
  The anti-entropy control vector carries `(seq, headHash)` so divergent replicas
  exchange fork evidence even at equal high-water marks. A local writer
  never builds ACL operations on a detected fork.
* `SpacePost` uses its own signed per-author log, separate from channels.
  Legacy public v3 and encrypted v4 rows keep a sorted causal frontier
  without re-signing. Public v5 and encrypted v6 rows sign a single hash
  of a reusable `ControlEntry` v4 `checkpoint` instead of a linear list.
  The encrypted format binds this hash in AEAD AAD.
* Editing or deleting a post preserves earlier rows. Public V7 and
  membership-encrypted V8 add signed `publish/edit/delete` operations and
  author-local `targetSeq`. Canonical bytes and V8 AEAD AAD include both.
  The fold shows one `SpacePostView` with ID, date and cursor from the original
  root and content from the latest valid revision. An irreversible tombstone
  removes the root from the Space and combined feeds and from
  `referencedContentIds`. Signed rows remain as audit and fork evidence.
  Editing an edit, missing roots, repeated deletion and resurrection close
  the suffix. Local writers likewise refuse to extend a semantically invalid
  chain. Standard sparse XOR deltas and gap repair distribute revisions and
  tombstones among members without a new transport or store.
* A checkpoint is a signed no-op in the existing control log. It inherits
  per-author hash chains, fork quarantine, compaction evidence and `(seq, headHash)`
  anti-entropy. Its payload commits up to 4096 sorted unique control heads
  and their Merkle root. Any current member can record an observed cut.
  The checkpoint alone grants no permission. Each node folds the exact leaves
  again and verifies the checkpoint author's membership, predecessor and
  the post author's historical `SpaceAcl` and `policyVersion`. Unknown, tampered
  and forked checkpoints fail closed.
* First publication stores the checkpoint and post atomically and sends them
  together in one delta. An unchanged ACL generation reuses the checkpoint,
  giving subsequent posts O(1) causal metadata. Ordinary control gap repair
  restores missing checkpoints before dependent posts are accepted.
  The publisher checks the previous post's checkpoint first, then at most
  eight recent candidates, creating a new checkpoint if needed. A backlog
  of stale or hostile checkpoints cannot force quadratic exhaustive search
  during interactive publication.
* Posts follow the same sparse XOR delta, sync vector and gap repair path
  as other Space objects. Tampering, broken chains and same-sequence
  equivocation are checked before display. Two distinct valid branches at
  the same sequence quarantine both branches and the author's suffix.
  Compaction preserves fork evidence and `(seq, headHash)` sync vectors
  propagate it without hash-based tie breaking.
* Message and post reactions use the same signed log, compaction and sparse
  XOR anti-entropy. Typed public V3 and encrypted V4 separate target
  namespaces. V4 keeps target and emoji encrypted and separates its AAD
  domain from legacy V2. Ingest authorizes the author and visible root after
  applying posts in the same delta. Deleted posts neither serve nor accept
  reactions. Both feeds, GUI and headless REST share the fold.
* Revoking publication rights preserves history. Causal rows through a signed
  boundary remain visible to other active members. A stale-frontier row
  beyond the boundary stays as evidence only, outside the feed. A legacy
  revocation without a boundary hides such history by default. A new
  `unmute/add` starts a separate permission generation.
* Messages and posts share one domain `MediaObject` with CID, metadata,
  preview and the existing content and GC path. Historical signed group
  rows retain their byte-identical legacy attachment codec. `SpacePost` uses
  a strict reference codec with a 64-hex CID. `GroupAttachment` and
  `MediaObjectRef` remain source compatibility aliases only, without separate
  runtime or storage entities. Content serving allows only data reachable
  from a valid Space.
* `SpaceSubscription` is local and leaves membership unchanged. A member can
  disable inclusion in the combined feed, notifications and recommendations
  without revoking membership or acquiring more keys.
* The combined Feed merges and deduplicates available posts without
  algorithmic ranking. It uses a stable signed `(publishedAt, spaceId, author, seq)`
  cursor. Read state and new post counts are separate from unread channel
  messages. Hiding a post is a bounded identity-specific preference keyed by
  root post ID. It survives immutable edits, leaves the signed log and P2P
  untouched and keeps the post visible inside the community. The registry
  uses encrypted chunked storage to avoid single-setting size limits.
* The combined Feed filter for six `SpacePostType` values is another local,
  identity-specific preference in encrypted storage. `GroupService`, GUI
  and headless REST apply it consistently. It survives restarts and leaves
  the community's `postsOf` unchanged. Empty or corrupt settings safely
  default to all types. An explicit service-level set overrides one request.
* Feed replaced Storage in the bottom navigation. Storage moved to the main
  menu. Posts are available within each community. REST/OpenAPI gained
  `/v1/spaces/posts`, `/v1/spaces/subscription`, `/v1/feed`, `/v1/feed/filter`
  and the local `/v1/feed/hidden` mutation.
* Community rules use `ControlEntry` v7. Sequential immutable versions and
  members' signed acknowledgements converge through the same P2P delta and
  gap repair. A Space screen shows the full current document, history and
  a prompt to accept again. GUI and headless REST routes `/v1/spaces/rules`
  and `/v1/spaces/rules/accept` read and change the same authoritative fold.
* Community moderation uses `ControlEntry` v8. Warnings, scoped post, message
  and voice restrictions, mutes, timeouts, temporary and permanent bans,
  moderator deletion and separate signed revocations form an immutable
  audit. Service-side `SpaceAcl`, message and post serving, media reachability
  and the voice state machine share a time-aware fold. The screen and
  REST/OpenAPI `/v1/spaces/moderation` show the same log. Ordinary `Group`
  rejects this wire format and remains a group chat. Restricted text
  moderator deletion adds ciphertext-only `ControlEntry` v14 with a repeated
  historical ACL check of the hidden target and shared audit, message
  and media projections.
* Members and Settings reads the effective `GroupState` roster and performs
  rename, invite, removal, mute, role changes and leave through `GroupService`.
  Invitations require separate consent. Membership changes after acceptance
  use existing signed `ControlEntry` operations. UI `canApply` checks complement
  the authoritative fold. Space-native members/name/leave REST and OpenAPI
  routes use the same callbacks as temporary legacy aliases. The replication
  setting uses the existing XOR neighbor count, presented as the number of
  authorized members distributing data. The last owner cannot leave.
* Ownership transfer uses one `ControlEntry` v6. The effective owner becomes
  admin atomically while the target member becomes sole owner and is unmuted.
  `SpaceManifest.owner` stays the immutable genesis signature root.
  Authorization and repair workers use the role from folded `GroupState`.
  A single transition avoids intermediate states with zero or two owners
  that two independent `setRole` operations could introduce. It rotates
  restricted channel control to deliver the new owner's control key envelope.
* Restricted text moderator deletion uses `ControlEntry` v14 and a separate
  channel-bound AEAD domain. Target, reason and reference stay outside
  cleartext wire fields. Current ACL and historical role prefix checks
  precede materialization. Message projection, moderation audit and media
  reachability share the same decrypted entries. Domain and service tests
  cover outsiders, stale epochs, ciphertext tampering and privilege escalation
  against hidden targets.
* Restricted text retention uses owner-signed `ControlEntry` v15 and a separate
  channel-bound AEAD domain. Only the already opaque channel ID and epoch
  remain exposed. Mode and interval stay encrypted. The fold accepts only the
  current protected epoch. Materialization rechecks the historical channel
  revision and key, then merges V9/V15 into an irreversible timeline before
  message decryption and media grants. Unreadable encrypted prefixes fail
  closed. On ACL rotation the owner signs the current override again with the
  new key. A new recipient gets only post-rekey history without the old content
  key. GUI, loopback and headless REST share fixed retention presets.
* Media-only retention uses policy payload v2 and clear `ControlEntry` v16.
  Full-history policies remain byte-compatible V9/payload v1. Restricted
  channels carry the new mode only inside V15 ciphertext. V16 prevents
  older clients from misreading media-only deletion as full history deletion.
  Message and post rows keep their original bytes and signatures. Projection
  retains text and signed envelope, hides the media reference, removes the
  CID from fetch and grant scope and shows an explicit placeholder.
  Full expiry and media expiry have independent irreversible timelines.
  A later `keepForever` cannot restore removed rows or expired attachments.
  Edited posts count new media lifetime from the immutable edit row.
  Pinned posts survive in full.
* Only one identity-scoped mark and sweep physically removes shared 64-hex
  CIDs. The fail-closed storage snapshot merges current direct-chat references
  and all live cloud and note heads. `GroupService` adds validated projections
  of every Group and Space under server, local and media-only retention.
  While a recoverable deleted Space holds its bundle, scanning retains all
  materializable media. The reference disappears after tombstone-first
  bundle purge. Strict `groups.index` checks compare concrete `file:group:*`
  and legacy roots. A missing group bundle without a compact tombstone,
  damaged group or cloud index or unreadable encrypted row marks the whole
  pass incomplete and forbids deletion. A newly unreachable CID enters
  crash-safe A/B quarantine for 24 hours. A second full scan after expiry
  precedes bounded batch deletion of payload and `mf:<cid>` together and
  subsequent scrubbing. Direct chat or cloud deletion can no longer destroy
  a deduplicated Space blob. Legacy exclusive non-hash attachments retain
  atomic deletion. Hourly maintenance records aggregate stored/referenced/
  unreachable/marked/purged/failed/complete metrics without CIDs.
  An unchanged quarantine snapshot neither rotates A/B generations nor rewrites storage.
* Verification at that stage found a clean `flutter analyze` and passing full
  `flutter test`, including unchanged mute-duration presets. A fresh arm64
  Android APK was installed and unlocked. A fresh macOS bundle received
  development signatures on each leaf, passed strict verification and ran
  as a single instance unlocked via debug API. Native `/group_selftest`
  verified signing, verification, tampering, folding and JSON. Dart integration
  tests covered causal frontier, checkpoint, boundary and fork migration
  including 257 state-changing control authors, Merkle and AEAD tampering
  and repair of a missing checkpoint. They also covered restricted channel
  control v5, ciphertext-only message v3, recipient-specific synchronization,
  redistribution by holders and revocation with rekeying. At the time,
  iOS Simulator verification was limited to building. The production
  `mobile_scanner 5.2.3` → Google ML Kit chain produced an `x86_64` Runner.
  The sole iOS 26.5 runtime required `arm64` and rejected installation.
  No temporary scanner stub entered the production graph.

The epic remained incomplete at that checkpoint. Public subscriptions outside
membership were disabled pending a dedicated discovery and holder protocol
serving only publicSigned posts and media without control, channel or epoch
data. `SpaceSubscription` then managed active members' feeds. Legacy V3/V4
linear frontiers still limited authors to 256. New V5/V6 posts used a reusable
Merkle checkpoint tested with 257 state-changing authors. The checkpoint
contained a complete causal cut capped at 4096 heads. The next scaling step
was proof-based partial leaf delivery to avoid growing each post.
Channel-scoped ACLs and epochs for restricted text and voice, basic signed
moderation, moderator deletion and restricted text retention were implemented.
Proposed follow-ups included a truly indistinguishable secret scope, further
protected-scope moderation policies, appeals transport and better GC
observability and pressure policy.

The original design also required Space archival beyond a local UI flag.
At that stage `GroupMessage` carried no signed causal cut of Space state.
Without a message checkpoint and boundary, a node could not distinguish a
delayed message authorized before archival from a new entry afterward.
A safe lifecycle wire transition must atomically commit the boundary,
keep the historical causal prefix readable and reject later changes at
both ingest and publication.

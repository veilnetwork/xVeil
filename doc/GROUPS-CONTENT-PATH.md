# Group media on the content path

[Русский](GROUPS-CONTENT-PATH-RU.md)

Version 1 integrates membership authorization, wire frames, storage, streaming,
the UI and garbage collection across all domains of one identity.

## Original problem

The inline design put the entire base64 payload in the signed message.
The durable outbox encoded each frame again in a container of about 4 KB,
leaving 1,800 raw bytes per `WireKind.groupEntryChunk`. Original measurements
and limits included the following.

* A 192 px photo took about 52 chunks and 22–34 seconds to appear.
* Voice notes allowed 96,000 raw bytes, about 45 seconds of Opus speech.
* A few seconds of VNOTE1 video could take over 170 chunks and several minutes.
* A full log broadcast repeated the media. Deltas reduced repetition, but
  legacy inline payloads still travel in full join snapshots.

Direct chats already carried a reference with a small preview and fetched
the bytes by stream (RACK and range swarm, historically 6–8 seconds for 64 MB).
These figures describe the original comparison, not release benchmarks.

## Why a separate authorization path is necessary

Ordinary content offers and pulls required an accepted direct contact.
Authenticated group frames already had their own admission path, but that
did not authorize streams between group members. Tests with two accepted
contacts masked the issue. Requiring all pairs to become contacts would
require a quadratic number of handshakes.

## Design

### 1. Signed references

[MediaObject](../lib/domain/media_object.dart) implements two explicit codecs.
`GroupAttachment` is a compatibility alias. Its historical signed shape uses
`k`, `d`, `w`, `h`, optional `cid` and `n`. The data field can contain a
legacy inline payload or a bounded preview. The strict reference used in Space
posts carries `cid`, `kind` and optional `name`, `mime`, `size`, `width`,
`height` and `duration`. Both use the same domain object and blob store.

The early `GroupContentRef` sketch proposed a separate `sha256` and
`thumbB64` (about 2.5 KB for images or video notes) with overloaded width
and height for voice duration. For current transfers the signed reference
binds the CID. The receiver checks the [manifest](../lib/domain/content_manifest.dart)
against the CID and the pieces against the manifest before using the file.

### 2. Membership-authorized fetch

The requester signs [GroupContentRequest](../lib/domain/group_content.dart)
with Ed25519. The canonical UTF-8 JSON has a fixed order: `gid`, `cid`,
`req`, `n`, `ts`, then optionally both `chid` and `cep`. The public key and
signature are outside these bytes. [Verification](../lib/state/group_crypto.dart)
checks the requester's binding, including live-device verification where needed.

The holder checks these conditions locally
(`authorizeGroupContentRequest`):

1. the signature verifies and the access decision permits this scope;
2. `requester` is a CURRENT member of `groupId` per the holder's own folded
   control-log (leave/remove/ban ⇒ requests stop authorizing at this holder
   as soon as the control delta folds);
3. `contentId` is actually REFERENCED by some message of that group the
   holder has (membership must not become a license to fetch arbitrary 1:1
   content the holder possesses);
4. `tsMs` is within a freshness window (10 min) AND `nonce` is unseen
   (bounded replay cache) — a captured request cannot be replayed later,
   e.g. after a ban.

For a protected Space channel the request additionally signs `channelId` and
the current `channelEpoch`. The holder decrypts its own copy of the current ACL
and requires the requester to be one of its recipients; an unscoped request
explicitly excludes references from channel-encrypted rows. The requester also
fans the request out only to current recipients of that channel. Thus guessing
a CID, remaining a Space member outside the channel, or replaying the request
after an ACL rotation never unlocks the blob and never reveals the channel to
unrelated fanout peers.

Unauthorized requests are silently dropped. The protocol gives the
requester no explicit signal distinguishing refusal from an offline holder.
The holder serializes requests with group changes. Once it saves a removal,
it drops that group's in-memory grants for the departing peer. Removing the
holder invalidates its grants for the whole group. Another group's grant or
a separate eligible private offer can still allow the same bytes. Removal
cannot recall previously received bytes or affect an offline holder before
it learns of the change.

Group registration and group downloads persist a scope marker per CID.
For marked content, accepting a contact alone does not authorize delivery.
The marker survives restart. Older files are marked on registration or
group download, with no bulk migration of existing profiles.

### 3. Who serves

[GroupService.fetchGroupContent](../lib/state/group_service.dart) prefers the
specified holder when eligible. Other members with verified copies can serve.
The service starts fallback requests before the preferred one to avoid
blocking on a dead route. Each holder independently checks authorization.

If a sequential stream breaks after saving verified pieces, the receiver
can switch to another eligible source within the same pull. It prefers
members that announced a copy, checks the active grant for that peer and
CID, and requests the first missing piece. The replacement manifest must
match the original CID, size and piece layout. Only sources that contributed
verified pieces qualify for completion receipts.

With a single source that is also an accepted contact, a stalled sequential
retry can switch to datagrams. The client must have a current group pull
permission and a verified prefix. It requests the last piece as a probe.
Only a verified reply wins the race against reopening the stream. The
remaining payload must fit the inbound datagram limit (3,800,000 bytes).
The receiver skips the saved prefix. A larger remainder needs a stream.

When a group grant is active and the only live peer is a relay other than
the recipient, the sender paces multi-chunk responses at up to 44 KiB/s of
file data. This leaves room for framing and other traffic on a volunteer
relay limited to 125 KiB/s. The peer list reports no capacity, so this also
applies to a lone regular relay. The sender checks again on the next request.

### 4. Wire

* `WireKind.groupContentRequest` carries a signed request. The scope is
  independent of direct contact acceptance. Older builds can drop unknown frames.
* [Messaging](../lib/state/messaging_group_content.dart) includes the destination
  in each durable request ID. It admits replies from requested sources for this
  CID. The holder keeps a short-lived peer/CID grant in memory and can advertise
  the manifest. After restart the request must be authorized again.
* Streaming reuses RACK and resume offsets. A preview appears first. Manual
  or policy-driven download shows progress before verified local rendering.
* A completion receipt travels over live authenticated transport only. It
  does not enter the outbox or mailbox and is not a read receipt.

For accepted contacts who both enable groups over Nostr, the encrypted
mailbox can carry the signed request, its transport ACK and a reference
with the CID, file name and size. Each direction tracks up to 128 request
IDs in memory for the ten-minute request window. A reply must match the
request and CID. File bytes, previews, piece hashes and completion receipts
stay out of this exchange. Sharing a direct address requires separate consent.

### 5. Physical lifetime of a shared CID

A 64-hex content id is not owned by the row that happened to create it. The
same bytes may be referenced by multiple personal chats, cloud items, Groups
and Spaces, so none of those domains physically deletes a hash-CID directly.
One hourly identity-scoped mark/sweep derives a global snapshot:

1. storage scans current chat messages, every live cloud item/note head and
   the payload/manifest inventory;
2. GroupService strictly parses `groups.index`, cross-checks it against concrete
   `file:group:*`/legacy bundle roots, and adds signed/decrypted effective Group
   and Space references, including local/server/media-only retention and
   pinned-post preservation;
3. any malformed durable index, unknown bundle or unreadable encrypted row
   aborts fail-closed;
4. a CID must remain unreachable in crash-safe A/B quarantine for 24 hours and
   survive a second full scan before a bounded batch deletes both `cid` and
   `mf:cid`, followed by encrypted-store scrub.

A recoverable deleted Space retains its media until its heavy bundle has been
tombstone-first purged. Legacy non-hash exclusive attachments keep the old
atomic message+blob delete path. The 24-hour quarantine is an internal
anti-race safety delay; it does not change any 7/30/90/365-day retention or
notification mute preset. An unchanged quarantine snapshot is not rewritten or
rotated on every hourly pass.

### 6. Explicitly out of scope for v1

* Persistent/offline encrypted blob relay. Live protected-channel content is
  already scoped by the signed channel epoch grant, encrypted in transit by
  Veil and protected by the selected local storage mode; the store does not publish a clear network
  object for later relay.
* Relay/mailbox delivery of content to OFFLINE members (they fetch when
  a holder is reachable; durable log still syncs the ref immediately).
* DHT provider records for group content (phase 4 scaling work).

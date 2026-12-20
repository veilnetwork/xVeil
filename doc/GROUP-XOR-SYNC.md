# Group chat synchronization over a ring with XOR neighbours

[Русский](GROUP-XOR-SYNC-RU.md)

The original XOR-only design could split the group into disconnected
components. The current [group service](../lib/state/group_service.dart)
uses `groupOverlayPeers` for live chat deltas and catch-up. Each device sets
a local degree per chat (`k = 5` by default, range `1` to `20`).

## Choosing neighbours

1. Take the eligible identities from the signed, folded roster. Exclude the
   local identity and remove duplicates. If at most `k` remain, use all.
2. Sort by identity in hexadecimal order. Always include the successor of
   the local identity, wrapping to the first member at the end. With a
   common roster these edges form a directed ring even if reachability
   estimates disagree. At `k = 1` an absent successor requires durable delivery.
3. When another slot is available, also include the first known reachable
   successor. If this is the same member, it still uses just one slot.
4. Fill the remaining slots by increasing unsigned 256-bit XOR distance
   from the local identity. Prefer known reachable peers, keeping XOR order
   within each class. Compare bytes from most to least significant, using
   existing IDs without exposing a new group identifier.

Append other devices of the same identity separately. Their transport
addresses never compete for the identity slots. For protected Space channels,
catch-up also selects neighbours within each eligible channel roster.

## Live propagation

Messages and reactions are sent to the selected neighbours. The delta
contains `ov`, a SHA-256 id derived from the group id and signed log-row
identities. A receiving member first validates and persists the rows, then
forwards its exact persisted copies to its own overlay neighbours (excluding the
source). A bounded in-memory seen set stops cycles. Durable wire delivery and
the existing `(author, seq)` merge remain the persistence/idempotency layer.

An invalid or altered row is never relayed merely because it carries an `ov`
value: the id is recomputed and every forwarded JSON row must exactly match a
validated row in the local group log.

## Repair after downtime

On startup, each chat sends its compact per-author high-water sync vector to
the same overlay neighbours instead of a fresh random sample. A neighbour replies
with only missing messages, controls, reactions and recipient epoch material.
A content-only repair reply also enters the overlay relay path, allowing a
recovered gap to continue converging beyond the first requester.

## Deliberate exceptions

- `addMember` still sends a full, recipient-tailored snapshot to all current
  members, because the joiner needs history and the overlay needs one agreed
  membership view.
- control-log changes still go to all current members. Epoch rotation carries
  a distinct sealed key envelope per recipient; an intermediate member cannot
  safely recreate envelopes for other members.
- the sovereign device group still synchronizes every linked device. It is
  infrastructure state, not a scalable public chat.
- group-call signaling and group-content holder discovery are separate
  realtime/content paths and are unchanged.

The topology is recomputed after every folded membership change. With fewer
members than the configured `k`, it naturally degenerates to the previous
all-member delivery behavior. The chat header's hub action changes `k` for the
current device and immediately starts an anti-entropy exchange with the newly
selected neighbours; it does not write a signed group control operation.

See [topology tests](../test/group_overlay_topology_test.dart) and
[reachability tests](../test/group_sync_prefers_reachable_test.dart).

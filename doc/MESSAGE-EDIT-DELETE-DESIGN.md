# Message edit & delete — design

[Русский](MESSAGE-EDIT-DELETE-DESIGN-RU.md)

**Implementation check · 2026-12-20**

The global ID index in the original implementation below was retired.
[Storage](../lib/data/storage/hidden_volume_storage.dart) resolves live rows and
tombstones by conversation **and** message ID through the incremental log fold.
[Mutations](../lib/state/messaging_mutations.dart) distinguish local-device-group
and peer deletion. Scrub failures require recovery. Neither logical deletion
nor a successful container vacuum guarantees erasure of independent copies,
backups or physical media remnants.

---

Goal (user): "предусмотреть удаление сообщений (в том числе и полученных),
изменение сообщений (отправленных)." Delete **any** message including received
ones; edit **own sent** messages. Because xVeil is built for users in hostile
states, a "delete" that only hides the text while the plaintext survives in the
container is unacceptable — under coercion the space is unlocked and the
"deleted" message would be recoverable. Delete MUST be a real, forensic erase.

## What hidden-volume actually gives us (verified in the core)

`Tx::append_log(namespace, log_id, payload)` is **last-write-wins by `log_id`**:
re-appending the same `log_id` replaces the prior value on read. The core's own
doc comment calls this out as "load-bearing for the messenger use-case
(re-deliver / **edit a message**)". There is *no* per-record log delete in the
Tx API (only KV `delete` and whole-namespace `erase_namespace`), so:

- **Edit** = re-write the same `log_id` with the new body.
- **Delete** = re-write the same `log_id` with a tombstone payload.

Crucially, the replaced/tombstoned value's chunk is **not auto-scrubbed**:

> The previous DataBatch chunk that held the old value is not physically
> scrubbed by `append_log` — it becomes orphaned ... reclaimed by the next
> `vacuum_data_batches` / `compact_known`. Until then a key-holder forensic with
> the password can recover the prior value from the orphan chunk.

So real erasure = tombstone/replace **then** run `vacuum_data_batches`. The Dart
plugin already exposes `HvSpace.vacuumDataBatches()` — no native change needed.

## Implementation (this slice — done)

Messages live in the `MESSAGE_LOG` append-log, each under a monotonic `log_id`,
with the domain UUID inside the payload. To rewrite "the same record" we need a
stable UUID → `log_id` map:

- `appendMessage` now also writes `SETTINGS["msgidx:<uuid>"] = <log_id>`.
- `editMessage(id, body)` — look up the `log_id`, re-append it with the full
  message payload, new body, `e:1` (edited). `_scanLog` surfaces `Message.edited`.
- `deleteMessage(id)` — re-append the `log_id` with `{op:'del', id}` and drop the
  index entry. `_scanLog` removes a tombstoned id entirely (no "deleted" stub —
  the existence of the message is itself not advertised).

  **RESURRECTION INVARIANT (deniability-critical).** Because `_scanLog` drops a
  tombstoned id, `loadMessages`/`_hasMessage` report a deleted message as ABSENT
  — so a naive inbound handler would RE-STORE it when the sender re-delivers it
  (an outbox retry racing the delete, the connection greeting that stays
  un-acked until accept, or a hostile re-send), resurrecting deleted content.
  `Storage.isMessageDeleted(id)` (tombstone-aware, permanent — scans for
  `{op:'del',id}`) closes this: the inbound `message`, `request`, and file-
  completion handlers refuse to store a deleted id and re-ack so the sender
  stops. "Deleted stays deleted" holds across ALL redelivery vectors (message
  re-send, edit, file re-delivery) — each guarded + regression-tested.
- `scrubDeleted()` → `KvLogStore.scrub()` → `HvSpace.vacuumDataBatches()`
  (no-op on the in-memory fake, which never persists). Called immediately after
  every edit/delete so the plaintext is gone *now*, not at some later GC.

The in-memory fake was made faithful to the core: `AppendLogOp` is now
last-write-wins by `log_id` (it previously always appended, silently diverging).

MessagingService exposes `deleteMessageLocally(id)` (any message, incl. received)
and `editOwnMessage(id, body)` (our sent text), each scrubbing + signalling the
UI. `deleteMessageLocally` also writes `msgGone` to the signed device log, so
other devices of this identity remove their copies after synchronization. It
does not ask the remote contact to delete a message. Edits likewise synchronize
between this identity's devices; the peer receives edits to our sent messages.

Tests: `hidden_volume_storage_test.dart` (edit-in-place, delete incl. received,
unknown-id no-op, gone-after-scrub) and `messaging_outbox_test.dart` (service
edit + received-message purge).

## Follow-ups

### Durable delivery and pending authorization (October 2026)

The receiver ACKs `edit`, `del` and `clear` only after their durable effect
completes. A pending clear prompt must itself be saved first. A declined policy
still receives the same opaque ACK, so it does not reveal the reader's choice.
Delete retries finish scrub even if the tombstone already committed before an
interruption. Successfully scrubbed tombstones have a bounded in-memory fast
path; reopening the receiver does not trust that vanished cache.

An edit/delete arriving before its target remains **unACKed**. The existing
durable sender outbox retains recovery responsibility; the receiver's 512-slot
pending map is an optimization, not a durable delivery receipt. A receiver
restart or pending eviction must not cause the sender to discard the operation.
Legacy frames without durable IDs still have their older best-effort contract.

An applied pending peer delete now also publishes `msgGone` to this identity's
device log, whether its target arrived directly or through a sibling mirror.
`onMessageDeleted` may return a Future; completion/ACK joins its local durable
journal write. Local erasure and UI notification still happen even if that
publication fails. A retransmitted post over an existing tombstone retries an
unfinished publication before ACKing. Own-device erasures do not echo.
See [native convergence and remaining teardown issue](validation/pending-delete-convergence-2026-10-24/README.md).

Pending operations retain authorization scope: a contact may edit/delete only
its incoming messages, even if its frame wins the race with an outgoing mirror
from this identity's own device. Device and contact pending slots are separate
within the same total cap. Unauthorized contact operations cannot replace an
own-device pending operation. Delete dominates edit among applicable operations.
See [fault and restart validation](validation/mutation-ack-2026-10-24/README.md).

1. ✅ **Peer propagation — DONE.** `WireKind.edit` (id + new body) and
   `WireKind.del` (id); the receiver applies `editMessage`/`deleteMessage` +
   scrub, guarded by `_isIncomingFrom` (a peer can only edit/delete messages
   THEY sent us, never our outgoing ones). Best-effort — the UI warns the peer
   may already have copied the text. `deleteForEveryone` (own sent) vs
   `deleteMessageLocally` (any, own devices only).
2. ✅ **UI — DONE.** Long-press sheet on a bubble: own text → Edit / Delete for
   everyone / Delete for me; received/file → Delete for me. Edit dialog
   pre-filled; italic "edited" marker from `Message.edited`. RU/EN l10n.
3. **Scrub cost (still open, perf).** `vacuumDataBatches` rewrites data batches;
   scrubbing after every delete may be heavy on large containers. If it bites,
   batch/debounce the scrub while keeping the logical tombstone immediate — but
   never leave the orphan un-scrubbed across an app lifetime.
4. ✅ **File messages — DONE.** `deleteMessage` folds `FileStore.deleteFileOps`
   into the same atomic commit (no crash window where the chat row and blob
   disagree), then scrubs — the blob's chunks are overwritten + reclaimed, not
   just the log row.

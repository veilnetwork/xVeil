# Causal versions for synchronized presentation preferences

[Русский](DEVICE-PREFERENCE-LOGICAL-VERSIONS-RU.md)

## Activation in the current client

The [group provider](../lib/state/group_service_providers.dart) requires both
`kDebugMode` and `causalDeviceGroupsStandProvider`. Only this opt-in activates
the [bridge](../lib/state/device_sync_bridge.dart) for causal presentation.
The [codec and fold](../lib/domain/device_preference_causality.dart) allow
up to 32 parents per change and 4,096 records per setting. See the
[unit tests](../test/device_preference_causality_test.dart) and
[Veil handoff test](../test/e2e/causal_device_preference_clock_e2e_test.dart).
The milestones below describe the development of the opt-in path.

## Motivation and boundary

The current `DeviceSyncEvent` v1 fold uses a calendar timestamp chosen by the
writer, and an independent receiving-calendar eligibility boundary. That is
needed for the existing LWW semantics: it cannot be removed while timestamps
still decide which value survives compaction. The existing signature,
membership, admission, identity and replay policies remain unchanged.

This first implementation introduces a separate draft causal vocabulary for
`show_reactions` and `locale` only. It is not yet emitted or applied by the
production settings bridge. Security-sensitive settings, contact decisions,
identity documents, permissions and expiring grants are not included.

## Logical order and evidence

An edit names the actual, already observed parent versions. A version ID
is derived from the validated signed journal message, not a large arbitrary
version number supplied by the writer. Thus an edit can supersede an observed
edit even when its local wall date is ten years earlier. Concurrent edits have
no provable chronological order: choose a consistent presentation value using
the validated writer, that writer's signed sequence, then the row digest.
Retain the full set of concurrent frontier versions. A subsequent user edit
observing that set supersedes all of them. Calendar dates remain metadata.

The reader only consumes rows returned by the existing device-journal
validation path. The causal fold proves dependencies within the same group
and setting. A missing ancestor stays pending; an incomplete or over-budget
history cannot establish a new complete frontier. The per-setting graph has
an explicit size bound and the parent set is bounded, so an arbitrary number
of records is not treated as a usable state by silently truncating history.

## Integration gates before production activation

1. Preserve every required causal ancestor across journal compaction,
   restarts, offline snapshots, export/import and group migration. The current
   ordinary compactor already preserves this draft as an unknown kind; tests
   now verify actual retention. The updated sovereign registry migration
   re-signs complete graphs in dependency order, rewriting parent hashes and
   preserving the original selected value and concurrent tips. Incomplete
   experimental graphs stay in the retired registry, not in active migrated
   state, and must not prevent ordinary legacy migration. Long-lived enabled
   settings still need a verified bounded checkpoint protocol, including the
   current-membership boundary when a writer is removed: do not simply prune
   older ancestors to fit the cap. The owner's authorization and the existing
   linked-device admission model, not time from an arbitrary peer, establish
   the authority for a checkpoint. Verify checkpoints and convergence on the
   ordinary signed journal path before releasing an implementation.
   The checkpoint proposal now binds the exact signed manifest and
   accepted owner-control set, preference key, complete frontier, selected
   revision and its display metadata. Preparing it requires an explicitly
   supplied current sovereign signer. Verification recomputes the proposal
   under the group mutation lock and verifies its existing sovereign
   signature. A subsequent edit or membership change makes it stale; a
   partial graph cannot produce a proposal. A bounded canonical codec and
   stand-only checkpoint writer now persist that owner proof as an ordinary
   validated device-journal row, re-read the admitted graph and proof under the
   same group lock, and reuse an already stored equivalent proof. Reading
   current proof requires the owner signature and exact current graph/control
   context; stale or other-group proofs are not active. Existing compaction
   retains the unknown draft checkpoint kind along with its ancestors; old
   group-specific proofs remain in the retired source during registry
   recreation. The production bridge still does not emit or apply checkpoints.
   Durable per-device receipts now name the exact canonical proof, including
   its group and accepted control context. The required roster is the
   validated linked-device membership (not the sovereign signing authority).
   Each device independently checks the complete admitted graph and stored
   owner proof before writing its own receipt through the serialized journal.
   A missing offline member stays required. Duplicates count once, failed
   writes do not count, and an ordinary new edit or any membership change
   invalidates the previous receipt set, even if the roster later returns
   to the same members.
   A device can separately sign a seal for that checkpoint under its
   journal mutation lock. While the checkpoint is current, subsequent draft
   edits from that local writer go into signed queued rows. The frozen
   frontier stays stable. A reader uses the latest queued choice by signed
   author sequence and requires that it follows that author's own seal.
   Transition readiness requires a seal from every linked writer.
   The author's draft writer can replay its latest sealed choice when
   another edit supersedes the checkpoint. In v4, a proof also names the
   signed membership head. The reader can reconstruct the membership at the
   cut. A writer authorized continuously since that cut can replay its choice
   after a roster change. Removing a writer invalidates its queued choices
   from that tenure, even if it is later added again. Replay verifies the
   original owner proof and the author's seal, uses the original parents and
   preserves the display date. Edits the author had yet to see stay concurrent.
   A later choice by the same author
   supersedes the queued choice by signed sequence. An author must reconcile
   its pending choice before sealing a newer checkpoint.
   A v4 registry can prepare a v4 successor through the same sealed cut. Its
   compatibility receipt names the reconciled predecessor. The writer checks
   that it has no outstanding choice from that predecessor before it signs.
   An earlier-format receipt can freeze that writer but cannot approve a v4
   rotation. During the cut a writer can still queue new choices in the
   immediate predecessor, and adoption replays the latest signed choice.
   Replay also follows the signed predecessor chain when a choice first
   arrives more than one generation later. It checks each checkpoint and
   writer receipt. A carried row names its original journal when the source
   is beyond the immediate predecessor, so sequences from different journals
   are never directly compared. A newer decision by the same writer stops
   replay from older journals. The owner-signed handoff includes the original
   target roster's control head, allowing a device linked later to verify that
   it owes no older choices without obtaining retired journals.
   On v4, a signed removal lists the exact already-admitted presentation
   revisions of the departing writer that must survive as causal history.
   The proof lists hashes and the journal retains the existing rows. It
   grants no authority to that writer's queued choices or later rows.
   Compaction and snapshot transfer retain the listed ancestors even when a
   recipient can no longer resolve the old writer's signing delegation.
   New v4 revisions and queued choices name the author's signed add-member
   row. After re-admission, the active grant changes. An ordinary edit under
   the old grant is filtered before journal admission and fork detection.
   Untagged draft rows are compatible within an uninterrupted first tenure.
   The signed removal still preserves the exact historical hashes it lists.
   Eventual retention of retired proof journals needs separate handling.
2. The stand uses a separately signed device-manifest version (4) for causal
   preferences. A version 2 device registry can prepare a candidate only after
   every member has signed a seal naming version 4 for each exact current
   preference checkpoint. Earlier seals do not attest support for that manifest.
   The candidate keeps the existing active pointer and uses the ordinary
   signed registry mint to start with one root per preference. Once every
   writer seals the same complete frontier, its selected value and display
   date become that root. The retired source keeps the original evidence.
   The new registry does not duplicate its ancestor rows or v1 presentation
   payloads. Recipients with support
   disabled refuse the version 4 manifest. Version 4 blocks calendar-ranked
   presentation writes and filters old presentation payloads from application
   reads and the incoming stream. Other device settings keep their own rules.
   The stand publishes the new registry pointer and its encrypted owner
   credential in the same commit. A signed predecessor and the same owner
   key are required when replacing an active registry. The v4 pointer takes
   precedence after restart, and a missing bundle leaves it in place. A later
   invitation to the legacy registry or to a competing successor cannot
   replace the active pointer. Earlier clients that predate this mechanism
   can still write to their local copy of the old registry. Production
   activation still needs a user-facing transition for existing groups.
   The stand can seed the logical journal from the existing v1 values.
   The initial choice follows the visible legacy fold. For a setting without
   an effective v1 value the seed uses a known signed choice or the supplied
   local default. Each baseline binds the latest v1 row per linked writer.
   Writes during preparation invalidate compatibility seals and candidate
   creation until the owner refreshes that baseline. Refresh uses the signed
   author sequences, so a newly observed choice survives a calendar rollback.
   Repeating a refresh with the same heads leaves the journal unchanged.
   Automatically written baselines preserve queued user edits for replay.
   In the stand each writer can carry its sealed pending choices into v4.
   An owner-signed handoff maps the exact previous checkpoint to its new
   root in v4. Adoption, startup and old-journal ingest retry that writer's
   choice against the root or its own prior carry, so independent edits
   remain concurrent.
   The signed source sequence makes replay idempotent and orders late choices
   from the same writer. A newer direct choice in v4 supersedes older pending
   choices. The source must still admit the original writer and match the
   checkpoint control context. The same writer can carry its v1 choices
   signed after its own v4 seal. The newest eligible v1 or queued choice is
   selected by signed author sequence. Source compaction keeps at most one
   additional v1 choice per sealed writer and preference alongside the
   legacy fold. An older client can still compact away an undelivered
   choice before a client that supports handoff sees it.
3. Integrate durable publication of a new revision with the signed journal's
   serialized writer. Compute its observed frontier from the current admitted
   state, not cached UI or a process calendar; only report success after the
   actual durable append. The stand-only writer now does this under the
   current group's mutation lock, checks the complete bounded graph before
   appending, and re-reads admitted state before reporting success. It never
   broadcasts explicitly or changes the active setting. Tests cover two
   concurrent local writes, failed durable write and recovery, incomplete
   ancestry, and two independently clocked linked journals exchanging
   concurrent edits and then an observed conflict resolution. Reconcile
   incoming state through the existing
   allowlisted settings hub and retain local pending choices across interruption.
   In a stand opted into v4, the settings bridge writes and applies both
   presentation preferences through that path. It resumes the handoff on boot
   before applying the first projection. Signed v4 values take precedence
   over locally cached defaults and over calendar-ranked presentation events.
4. Exercise ordinary concurrent edits, offline/reordered delivery, restart,
   migration, checkpoint, mixed client versions, and actual native transport
   with the clock matrix. Keep the existing v1 calendar/security gates active
   until their corresponding causal replacement is proven.

## Current evidence

`DevicePreferenceChange`, `AdmittedDevicePreferenceRevision` and
`DevicePreferenceCausalFold` implement the bounded codec and pure causal fold.
`GroupService.devicePreferenceCausalState` is a read-only projection of the
existing validated device journal. Tests cover every signed application-clock
matrix offset, concurrent edits and an observed conflict resolution, missing
and cross-scope dependencies, duplicate delivery, bounded input, strict
presentation allowlist and an actual local durable group journal read/reopen.
No production settings bridge emission or application is enabled. The existing
unknown-kind compaction rule is unchanged; complete draft graphs are carried
through the existing sovereign-authorized registry migration, with parent IDs
remapped and the previous effective value preserved. Actual legacy migration,
adoption by a second device, retained ancestry and an incomplete draft that
cannot impede the legacy migration are covered by group-service tests.

The seal and queued-choice tests exchange signed journal snapshots between
devices with clocks ten years apart from the baseline. They also cover a
failed durable write, clock rollback, journal compaction and reopen. Ordinary
receipts stay distinct from seals. Choices from a different group, choices
for an old checkpoint and choices without a prior seal cannot contribute to
the current transition.

The v4 handoff stand verifies that two concurrent source tips produce one
target root with the selected value and original display date. It covers a
choice already queued at preparation time, one delivered after switching and
reopening the compacted target journal, duplicate delivery, and direct edits
in the new registry.
The repeat-rotation stand covers a restored device with a missing predecessor,
earlier-format receipts, and an author returning with a choice made in the
sealed registry after the next device already adopted its successor.
It also replays two choices signed in the original registry after two
successions, keeps their original display dates, and verifies that the
late copy cannot overwrite the writer's intervening choice in a newer journal.
The same stand adds a member while a choice is queued, removes and re-adds
the other writer, and verifies that a new cut needs the newly linked writer's
seal even when that writer has no archived source journal.
After re-admission it retries a delayed ordinary edit from the old tenure,
filters a local copy out of outgoing snapshots, and accepts a fresh edit by
the same writer carrying its new signed grant.

### Accept a successor on an already linked device

A paired device can deliver a signed successor of the current journal over
the existing group snapshot transport. The receiver checks the same
sovereign key and signed membership cut, the authoritative source
checkpoint and copied target frontier for each preference, and a durable
compatibility seal signed by its own physical key. It checks both journals
under their mutation locks before switching the active pointer. An
incomplete snapshot stays inert and can be retried after its predecessor
evidence arrives. First-time linking still uses the explicit ceremony.

The native stand receives the successor without a second link token, then
replays a queued locale edit with its display date. Both devices converge
through the regular settings bridge at every tested offset, through
opposing adjustments of up to ten years. The service regression also
restores the receiver from before its seal, refuses the same signed
snapshot, and succeeds after receiving its original signed receipt.

This receive path is exercised with the existing causal-settings opt-in.
A production transition still needs to initiate the owner-authorized cut,
collect receipts, and carry state to devices without the signed predecessor
or membership in the retiring journal.

### Changes made while devices switch journals

A device that already adopted the successor still accepts ordinary sync
events along the signed predecessor chain. Every available link must have
the same sovereign key. Writer, reader and catch-up target must remain in
the physical-device roster across the intervening journals. A later
re-admission never restores a device's previous journal access. Incoming
rows keep their original signatures and are available to the live bridge
and to readers after restart. The ordinary device pull checks each
eligible predecessor once per pass. A missing link stops traversal of
older journals. One-off history requests, identity announcements and the
legacy presentation values keep their existing separate paths.

The two-device Veil stand verifies a live change on the old journal with
the writer's app clock ten years behind, recovery of a second change whose
initial broadcast was suppressed, and logical presentation changes in
both directions across the configured offsets. After a second rotation,
it pulls a change absent from both successor journals, verifies its
original device signature and availability
after restart, and checks that removal followed by re-admission cannot
recover either retired journal by request or receive it by broadcast.
The ordinary event fold still has its existing calendar rules. This change
does not make the entire legacy device event vocabulary causal.

# Multi-member convergence through the shared document owner

Local edits previously created a direct delivery intent for every member.
When two editors had only the owner in their accepted contacts, each update
could reach the owner while the other editor never received it. The owner
merged the state but did not durably relay it. Duplicate snapshots also
rewrote the same document generation on every ordinary reception.

Changes:
- Always queue a member's edit to the owner while retaining optional direct
  delivery to other accepted contacts. Do not create impossible direct
  intents for non-contacts. Older or newly unavailable direct routes may
  settle only after confirmed owner outbox admission.
- Atomically record owner fanout intent with a changed merged state. Exclude
  a source that already holds exact merged state; retain earlier pending
  intent. Dispatch promptly through the existing retry lane after ingress,
  without a network wait in its commit. Failed admission survives restart.
- Keep a local owner fanout watermark of signed state and envelope set.
  Identical state does not rewrite A/B storage or start repetitive relay.
  An unmarked legacy state gets one repair on a member re-drive. Preserve
  key-recovery and quiescence processing even on otherwise identical state.

Validation:
- 238 Flutter tests passed, 7 configuration-gated cases skipped, across
  documents/store, cloud UI, outbox/background/group chunks, app/session
  and localization.
- Four new regression tests cover independent edits by two members with
  no mutual contact, owner admission refusal/restart and eventual identical
  contents, preservation of direct delivery while the owner is unavailable,
  legacy direct-route and owner-state repair, storage-revision stability on
  duplicate delivery, and prompt hosted owner scheduling after inbound
  commit. 70 targeted document service and store tests passed.
- Analyzer: no issues. Local synthetic fixtures; no release/deployment.

Scope: the owner is an ordinary participant, not a new central service.
Direct contact routes remain usable while it is offline. New owner relay
requires the updated application on the owner, and local queue admission
does not establish another participant's receipt. This is not full history
anti-entropy for replicas missing multiple root transitions, nor a new
large-document streaming protocol.

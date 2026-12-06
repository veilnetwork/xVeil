# Folder sync pair edits and recovery

Removing a pair and clearing its reconciliation history were separate
writes. A failed second write left the old base under an ID that could later
be used for a new mapping. Configuration changes could also race a pass
already admitted with the previous root or deletion policy.

Changes:
- Reserve a pair for configuration edits mutually exclusively with its
  active pass. Automatic work due during an edit is deferred. Root approval,
  deletion policy, and removal cannot change underneath a running pass.
- Validate duplicate IDs before preparing a new history. A new mapping
  starts from a confirmed readable empty history before its registry entry
  is published. Reused IDs cannot accidentally inherit an earlier base.
  Registry and per-history write lanes have distinct namespaces.
- Once the registry removal is committed, stop its schedule. Failed
  cleanup of readable history does not undo the removal; an unreadable
  history is retained. Owner and session checks protect the commit.
- Allow users to stop a pair whose history is unreadable after explicit
  confirmation. The action preserves the history bytes and does not alter
  local or cloud files. A fresh pair can be added separately.

Validation:
- 209 tests passed, 1 platform-gated skip, across all folder-sync tests,
  saved-copy UI, app, session admission and localization.
- Regressions hold a pass at root inspection, refuse concurrent edits, gate
  and refuse history cleanup after successful removal, verify clean state on
  ID reuse and preserved state on duplicate-ID refusal, exercise separate
  registry/history lanes and cancel/confirm unreadable-pair removal.
- Flutter analyzer: no issues.
- Verified prebuilt FS-only fixture from vendored Veil 38afadd0, matching
  SHA-256; no application packaging, release or deployment.

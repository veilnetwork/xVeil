# Folder sync metadata availability

Previously malformed pair lists were filtered or returned as empty; the next
read/modify/write could overwrite the original records. Malformed history
was also treated as empty or partially valid, losing conflict decisions and
the previous reconciliation base. A missing file payload with recorded
geometry could be mistaken for a never-created record.

Changes:
- Read the complete registry/history, reject invalid UTF-8, bad shapes,
  duplicate IDs/paths, invalid field types and incomplete recorded payloads.
  The read/modify/write lane never calls its mutation on an unreadable
  snapshot. Validate new pair lists before writing, including duplicate IDs.
- Preserve legacy absent optional fields and legacy explicitly forgotten
  empty history. New forget operations write a complete empty history.
- Distinguish loading, unavailable registry, and a successfully read empty
  list. On refusal, stop automatic schedules and retry the registry after
  30 seconds even when no pair was loaded.
- A failed history read is shown on the affected pair, not as "never
  synced" or as an empty list. Other pairs remain usable. The engine reads
  history before acting, and cannot replace the unreadable base. Mutation
  errors in the screen are caught and the authoritative state is refreshed.
  Both registry and per-pair failures can be retried; saved-copy viewing
  remains available.

Validation:
- 205 passing targeted tests, one platform-gated skip, covering the full
  folder sync suite, app, session admission, saved-copy UI and localization.
- Regressions cover refused mutation callbacks preserving bytes, partial
  registry rows, missing payload with recorded size, duplicate pair IDs,
  unreadable history before file operations, explicit UI retry and automatic
  retry after a refused initial read.
- Flutter analyzer: no issues.
- Reused the verified FS-only fixture from folder-sync-scheduler-2026-12-06
  (Veil 38afadd0, matching SHA-256, separate /private/tmp target).
- No release or deployment.

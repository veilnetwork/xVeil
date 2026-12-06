# Folder share refresh commit outcomes

The folder refresh previously assigned the new row to the visible registry
and hosted share before the metadata write completed. A storage refusal
left the user-visible revision advanced while recipients still saw the old
listing. The previous listing was also sealed a second time after the write,
leaving a separate potential failure between persistence and publication.

Changes:
- Prepare the new listing (including sealing and manifest flattening),
  commit an exact staged registry snapshot, then publish that prepared
  listing and update the service's visible row. A refused write does not
  replace the current in-memory row or the published listing.
- The last published listing continues serving during preparation and a
  gated metadata write; the initial listing still waits for initial
  preparation. A failed update does not poison the serving gate.
- A storage error can be confirmed as an acknowledged commit only by
  exact primary-file readback, with a bounded read wait. Other results
  leave the operation unconfirmed and the previous live state in place.
  Retry advances beyond any attempted persistent revision. An uncertain
  write may already have reached disk; the next startup can restore it.
- The existing UI refresh-failure message remains accurate: previous
  content may still be available when an update is unconfirmed.

Validation: 135 tests passed across capability service, folder-share host,
cloud UI and codec. New synthetic storage regressions cover a gated then
refused write (unchanged on-disk row, visible row and recipient listing),
a write that committed but lost its acknowledgement (confirmed by exact
readback, also restored on restart), and an unreadable readback (old
listing remains available and a later retry succeeds). Existing oversized
listing and normal refresh/revoke cases continue to pass. Static analysis
clean.

No native build, installed-app changes, external network or release.
Follow-up: stage new folder publication and verify cleanup/revoke outcomes;
also audit incoming device reconciliation before it changes durable metadata.

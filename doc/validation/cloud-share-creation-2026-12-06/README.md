# Stage local share creation and recover uncertain acknowledgements

File/folder creation previously installed a listener and an in-memory
registry row before writing its metadata. The synchronous folder list
could show a provisional link. A failure with an uncertain storage
acknowledgement could remove an actually committed row in RAM and a later
registry write could overwrite it.

Changes:
- Stage the complete next registry snapshot, then expose the row and
  install its listener only after the write has been confirmed. Exact
  primary-file readback can confirm a lost write acknowledgement.
- Preserve the before/attempted primary snapshots on unconfirmed
  creation. Settle that uncertainty before another registry mutation;
  unreadable or unexpected bytes do not authorize an overwrite. A
  genuinely refused write leaves the previous registry unchanged.
- Recovered creations remain discoverable; matching in-process retries
  can return the recovered link once, even if another list/background
  operation already settled the original write. This is not a new
  persistent idempotency protocol: after restart the ordinary share
  lookup reads the durable registry before showing creation actions.
- User and diagnostic folder lookups await the settled registry. The
  synchronous snapshot is retained for callers that only inspect current
  committed state. Recovery also retries missing local history and
  bounded endpoint restoration.
- Track provisional endpoint ownership separately from published hosts.
  Closing a service retires these endpoints while waiting for an
  already accepted metadata write; a committed creation can be restored
  on the next unlock.

Validation: 240 passing tests across capability service, folder host,
cloud UI, codec, archive round trips, public directory and localization.
Eight new service cases exercise both file and folder paths: gated and
refused write (no visible row or listener), acknowledged durable
readback, unreadable acknowledgement followed by settled-list and direct
retry (one original link), and close during a gated accepted write
(provisional endpoint closed, committed row restored). Static analysis
clean. No installed-app changes, native builds, external network or
release.

Follow-up: distinguish a saved link from local hosting availability in
share UI and diagnostics, and review host retry timing/slot changes so
list lookups do not wait unnecessarily for unavailable network work.
No claims about application-wide qualification are made by this cycle.

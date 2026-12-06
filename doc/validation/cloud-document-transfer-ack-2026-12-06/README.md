# Document transfer receipts, 2026-12-06

A receiver could acknowledge a shared document one slice at a time, even
though durable application required the entire reassembly. Losing some of
those receipts followed by a receiver restart could leave the sender with
only the unacknowledged tail.

New document transfers opt into a single terminal receipt. All slices remain
durable until that receipt, or all individual receipts from an older receiver,
have been handled. Retirement uses the existing atomic storage batch. Receiver
reassembly is tied to the current document handler; committed legacy receipt
metadata is scoped to that handler rather than the general seen cache.
The accepted-contact gate is preserved. The wire namespace is distinct
from group snapshots. An old queued transfer uses the old encoding on
re-admission, and re-admission of its exact payload restores missing slices.
This does not claim automatic reconstruction of already-orphaned legacy
tails without the original payload.

Validation:
- 241 passing targeted Flutter tests, 7 existing gated skips, covering
  group/document chunks, background replication, atomic outbox storage,
  document service/storage/UI, session admission and localization.
- Final document-focused rerun: 6 passing tests, including all four new
  cases (lost receipt and receiver restart, partial receipts and sender
  restart, replacement of a handler during a write, and restoration of
  a legacy tail on re-admission).
- Mixed-version behavior was modeled with synthetic slice receipts and
  legacy wire fixtures, not an actual older installed binary.
- Flutter analyzer: no issues.
- No stand applications started, no platform binaries rebuilt or published.

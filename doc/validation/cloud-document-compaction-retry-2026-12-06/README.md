# Document maintenance recovery, 2026-12-06

The hosted service's initial document discovery previously scheduled
compaction only when a publication intent existed and its admission
succeeded. A fully published document whose debounce was interrupted by
shutdown was never rediscovered as needing maintenance. A refused proposal
admission also had no later maintenance retry, and a compaction write
exception was consumed as a null result. Read/serialization exceptions
outside the compaction's catch could escape its detached microtask.

The startup scan now schedules eligible owner documents irrespective of
whether publication intents are still outstanding. Transient admission and
commit errors have a diagnostic kind and a one-minute retry. Once a round
exists, the retry is restricted to that same state, root and round within
its acknowledgement lifetime, including a round with all editor receipts.
It cannot perpetually extend editor freezes by creating fresh rounds
because a queue or storage operation keeps failing. A permanently invalid
checkpoint is not treated as a transient write failure. Close cancels
maintenance timers and detached failures are contained.

Validation:
- Three new fake-clock tests: idle document startup recovery and refused
  commit, refused proposal admission and expiry/close, and retry of a
  completed editor round preserving identical text at owner and editor.
- Existing exact-frozen-state and offline-editor coverage continues to
  pass.
- Targeted cross-component Flutter suite: 245 passed, 7 existing gated
  skips. Analyzer: no issues.
- No stand applications started or release artifacts created.

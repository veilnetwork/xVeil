# Pinned full regression and follow-up fixes — 2026-12-06

## Scope

The full Flutter run used source commit
`b88552cf1a0d1e4683e807c816f4607a4176fe53`. The worktree source was held
unchanged while the tests ran. Native libraries:

| Library | Source revision | SHA-256 |
| --- | --- | --- |
| Veil client FFI | 38afadd005f1bd2fc26f2f7b5146e0d856f98da0 | 685baccec1d44eb981059514898f5d051ced7e7d1a1d714bd557c27f10f1d751 |
| Hidden Volume FFI | 580232baeac6d2c5cf6a7885f1ab8244bae87489 | 6cb8a211238190e04f13ac4152332c0f5e1d287b5e78055980afde8caa10de18 |
| FS-only test fixture | Veil 38afadd0 | e7aefdd125eaed1bac82312a6049fc9c0b41160a89322d795a4d652e626c94e5 |

The Veil library was rebuilt into a fresh local target directory with
`--locked --release --features node-embedded,testnet-seeds,packet-tunnel`,
LTO disabled and macOS deployment target 12.0. The Hidden Volume and FS
fixture were matched against the prior verified hashes. No production
binaries were installed.

The first run was stopped because the native libraries were not configured
in the environment; its missing-library failures are not evidence about
application behavior. The correctly configured run used
`TMPDIR=/private/tmp/ flutter test --no-pub --concurrency=8 --reporter expanded`.
It completed in 14m33s with **13,711 passes, 224 gated skips and one failure**.
The raw log is retained at
`/private/tmp/xveil-stability-qualified.R6IL9ozd/full.log`.

## Regression follow-up

The remaining failure was the concurrency test "a sweep keeps the source of
a concurrently published message". It waited for a `hasFile` callback that
the collector no longer invokes: the collector deliberately checks
`fileSize` so incomplete durable blob descriptors also retain bookkeeping.
The original test reproduced its four-second timeout in isolation. The
updated fixture gates after the actual absent descriptor read and retains
the original concurrent publication assertions. No production collector
code was changed for this fix. The storage and reoffer regression set
passed all 110 tests.

While that pinned run was executing, two additional changes were prepared
and verified in a separate source snapshot:

- Task and calendar dialogs keep their editable values until persistence
  returns success. Duplicate submissions and back dismissal during the
  write are blocked. A refused save leaves an inline error and the same
  entity ID for retry; the old document binding cannot write to another
  collection. A saved date outside the picker's normal window is not
  modified by merely opening or cancelling the date picker.
- Optional own-device content pulls and clearing the stale unavailability
  marker are detached work. Their errors are now journaled locally instead
  of escaping as unhandled asynchronous failures. Normal conversation-peer
  downloads and committed mirrored attachment messages remain independent
  of those optional operations. Session retirement prevents late marker
  writes starting after a retired read. A failed marker write is not claimed
  as successful; later offers/retries may clear it.

The isolated collection/UI/CRDT suite passed 58 tests. The isolated
download/content/device-sync suite passed 239 tests, including delivery
of exact bytes with both optional side tasks failing and preservation of
a mirrored file message. Both analyzers reported no issues.

No release, push, seed changes or physical-device qualification was performed.

## Integrated validation

After the pinned baseline reached its terminal result, all three patches
were applied to the primary checkout. Static analysis of the complete
library and the changed tests reported no issues. The integrated targeted
run passed **434 tests** (no skips or failures) using the same verified
native libraries, across the 15 affected UI, storage, CRDT, transfer,
device-sync, session-admission and localization test files. The corrected
concurrency fixture is included. Its log is
`/private/tmp/xveil-stability-qualified.R6IL9ozd/integrated-tests.log`.
This qualifies the changed paths on top of the pinned full run; it is not
a claim that the full suite was rerun on the integrated revision.

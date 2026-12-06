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

## Second pinned full run and native exchange

The integrated revision
`39951e5529a113ac5c95a5a62aa84a72526da696` was held fixed throughout a
second complete test run using the same pinned library hashes and
environment described above. Terminal result: **13,717 passed, 224
gated skips, zero failures**, 14m00s. Log:
`/private/tmp/xveil-stability-qualified.R6IL9ozd/full-integrated-39951.log`.

After that run completed, the [root-order receipt fix](../cloud-document-root-order-2026-12-06/README.md)
and the expanded native mixed-identity regression were integrated. The
affected-path suite passed **343 tests** with no skips or failures; full
library and changed-test analysis found no issues. The integrated
opt-in `test/native/mixed_identity_session_live_test.dart` ran separately
with `XVEIL_MIXED_NATIVE_LIVE=1` and passed. It hosts three synthetic
identities in real local native nodes, exercises text delivery and
storage lifecycle, sends two 1 MiB files in opposite directions between
encrypted and hidden identities, verifies the exact bytes including
after closing and reopening the receiver's storage, and checks port
cleanup. This is an actual embedded native loopback integration, not a
production-seed, throughput, physical-device, or cross-OS measurement.

Logs: `root-order-integrated.log`,
`root-order-integrated-analyze.log`, and
`mixed-native-files-integrated.log` in the same temporary qualification
directory. This is a full pinned parent qualification plus incremental
verification of the two new patches; the full suite was not rerun on
the post-patch revision. No release or production changes.

Separately reran the two widget regressions for the manual-only
discovery dialog, each passing individually: an already connected
identity is not prompted, and a dialog shown before a peer connects is
retired automatically once the peer arrives. The discovery preference
remains unchanged. Logs: `reoffer-connected-early.log` and
`reoffer-connected-late.log`.

## Opt-in native durability and multi-node tests

Source held at `85298b513`, with all three native library hashes
rechecked before execution. Three additional opt-in tests that the
default run gates out passed on the integrated application:

- `XVEIL_NATIVE_DOWNLOAD_RESUME=1`: all 24 acknowledged download
  intents survived an immediate kill of the owned synthetic writer
  process. Reopening the real container recovered all 24, with no
  graceful shutdown and no network traffic. The child process group
  exited.
- `XVEIL_E2E_STORAGE_TIMELINE=1` with `flutter test --enable-vmservice`:
  the real worker reported exactly 40 requests and 40 corresponding
  handler executions (4 commits, 32 reads and 4 grouped-log reads);
  no missing or negative reply tails. A preliminary invocation without
  the required VM-service flag failed at profiler initialization, not
  at a storage operation.
- `GROUP_OVERLAY_LIVE=1`: twelve real embedded native nodes with
  independent encrypted stores, local TCP and public discovery
  disabled converged in the four group-message samples. The test
  completed in 2m53s, verified all twelve listeners could be rebound,
  and reported no cleanup errors, all nodes stopped and zero dropped
  timing records. This does not measure production seed or cellular
  network performance.

Logs and synthetic test results:
`/private/tmp/xveil-stability-opt-in.ItjGp0/` (private, not shipped).
All owned test processes exited. No Windows/Android hardware
qualification or production changes were performed in this run.

The headless runtime's opt-in native test also passed (25 seconds).
The test fixture now explicitly disables bundled seeds and all public
meeting points in both daemon configurations rather than relying on
fresh identity defaults. It exercises the real daemon API, persisted
identity, group and message reopen, local contact admission and
message receipt. Its shutdown removes the first runtime's leased
directory contents and closes all runtime instances. Evidence:
`headless-local.log` in the same opt-in directory. Production code
was unchanged by this fixture adjustment.

## macOS AOT cold launch

Built the application source at `2ee1f91ec` using
`TMPDIR=/private/tmp/ scripts/build-macos-adhoc.sh release` with the
qualified Veil/HV libraries (hashes rechecked, no native overrides
from another checkout). This is an ad-hoc ARM64 stand, without the
packet-tunnel entitlement; the pinned embedded library was built
with the private testnet feature, not as a production distribution.
Xcode build and bundle signing succeeded.

A separate copy of the app was assigned bundle identifier
`network.veil.xveil.stabilitystand20261206`, re-signed with the
existing no-VPN sandbox entitlements, and independently verified
with `codesign --verify --deep --strict`. It was launched with a
fresh `stability-final` profile. The process stayed alive for 21
seconds; CoreGraphics reported its visible 800-by-632 window and
the open-file list confirmed the separate sandbox container and
profile. Window screenshot capture was unavailable, so no claim
about the rendered contents or onboarding interaction is made.
No identity was created. The owned process was terminated and
verified exited; no personal profile was opened or installation
replaced. Logs, source revision and signed-bundle hashes are in
`/private/tmp/xveil-final-macos-stand.ZDYT8A/`.

Android devices remained absent from ADB. Windows and Android
interactive qualification still requires device availability.

## Android ARM64 AOT/package qualification

With no Android device or emulator available, built an ARM64-only
profile (AOT) APK from `8af3e78f5` with explicit testnet selection.
The existing local Android media stage had no current provenance
record. Verified cached ARM64, ARMv7 and x86-64 engines against
their binary SHA-256 and the current media-source digest
`5a2b113a6d5311d8fe5a71da23695bb5e339dff7869295036af016f592008e86`,
and restaged the matching engines and records. The old stage is
backed up in the private evidence directory. The full Android
media-provenance preflight now passes.

Fresh Veil (`38afadd0`, `--locked --release --no-default-features
--features testnet-seeds,node-embedded,packet-tunnel`) and Hidden
Volume (`580232b`, `--locked --release`) ARM64 native builds used
NDK 28.2.13676358 and distinct temporary target directories. No
old native build was substituted. Gradle packaged these explicit
inputs with `VEIL_SKIP_CARGO=true`; the previous temporary
Veil/HV stages were restored byte-for-byte after packaging, so
testnet Rust artifacts do not inadvertently enter a later production
build.

`flutter build apk --profile --no-pub --target-platform android-arm64
--dart-define=XVEIL_NETWORK=testnet` succeeded. The package contains
only the ARM64 ABI and 18 native libraries. All required libraries
are present; native dependency validation, media export/provenance
verification, testnet asset validation and APK signature validation
passed. Both packaged Rust libraries exactly match their fresh builds
after NDK `llvm-strip --strip-unneeded`. APK SHA-256:
`2087aa67f057a64834e2c27d48be3c2c1d43988433d9bd1c7588a2f60b9c85da`.

Evidence: `/private/tmp/xveil-final-android.E1bb4i/`. This is a
local testnet candidate, not a release artifact. No APK was installed,
published or run; physical Android runtime validation is still missing.

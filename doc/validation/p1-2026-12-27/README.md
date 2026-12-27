# xVeil P1 verification, 2026-12-27

Starting revision `40d04ef83` after the P0 release. Veil `d95a37e5`
and hidden-volume `580232b` are unchanged. GitHub returned no open
issues for veilnetwork/xVeil. The review also covers prior user reports,
the changes since 0.14.13, packaging from clean checkouts and failures
in the current regression run. Higher impact means lost connectivity,
unexpected network use or a blocked installation.

## Desktop updates

| Impact | Reproduction before the fix | Fix and regression |
| --- | --- | --- |
| High, unexpected network access | Enable automatic downloads and DHT, fail preference writes, turn both off. The controller still reported automatic downloads enabled. | `5fd767550` applies restrictions for the session even when the file is unwritable. Enabling new permissions requires a successful save. The old persisted value can return after restart. |
| High, session isolation | Start a check, lock the profile and return a late successful download. The launcher received zero cancellations. | `5fd767550` cancels the HTTP request and DHT lookup, notifies the launcher and ignores stale completions. |
| High, future installations blocked | Leave the activation directory behind as after a process interruption. Every later activation failed with “file exists”. | `4d7179850` uses OS ownership of a file handle. Tests check interrupted activation, simultaneous writers and retry after close. |

A further high-impact sequence was reproduced during the review. Lock,
unlock, start a second request, finish the first request late and lock
again. Only one of the two cancellations reached the host. With
`d223279e5` the controller tracks the generation of the active request.
The test now sees both cancellations and no pending version.

The two initial Flutter lifecycle cases failed before the fix. Both passed
afterwards alongside the existing two desktop settings and button cases.
The button test waits a minute, checks no automatic restart occurs, tries
a busy restart and then a permitted click. It uses a test controller.

From `native/desktop-update`, `go vet ./...` and `go test -race ./...`
passed on macOS ARM64. All seven Go tests passed on Linux ARM64 in an
isolated container and on Windows 11 x64. The Windows test executables
were built from the same source, verified by SHA-256, run with all test
paths on Y: and removed after process exit. The launcher also compiled
for x64 and ARM64 on each desktop OS. The trial uses a child process
fixture. It does not install a live release or test the full Flutter UI.

## Native setup and delivery

The macOS run used new private Cargo target directories for the CLI and
Veil FFI from the same checkout, the hidden-volume library and the
filesystem fixture. Checked pinned revisions, source paths in Cargo
dependency files, SHA-256, the Veil ABI and storage contract including
50 method checksums before testing. Flutter used `TMPDIR=/private/tmp/`.

The two serial stages in `scripts/run_flutter_suite.sh` passed separately.
The multi-source history overlap case passed in 95 seconds. The expired
edit case passed in 78 seconds, including background queue cleanup,
raw storage verification and fresh delivery after restarting the clients.

## Previous user reports

| Priority and report | Current evidence |
| --- | --- |
| High, failed erasure leaves no usable retry | No regression in the six cases in `profile_erasure_recovery_screen_test.dart`. The recovery screen still supports the missing-plan case. These are fixtures, not a destructive trial on a user profile. |
| High, created public spaces cannot be found | All 30 settings cases and 13 discovery cases passed. With `PUBLIC_SPACE_DISCOVERY_LIVE=1` and `XVEIL_DEBUG_METRICS=true` three real local nodes exercised discovery and joining without manual approval in 19 seconds. Listing requires publication and a reachable distributor. This does not imply a globally searchable list of private spaces. |
| High, loss of a call after a route change | `call_route_return_process_e2e_test.dart` passed in 37 seconds. One active video call carried synthetic media from direct to relay and back. No live camera or microphone was used. |

## iOS build and cold launch

All four issues below blocked the first clean build on the affected
configuration. Tested in a separate checkout with local clones of the
two pinned dependencies and fresh external targets. No release binary
or production profile was used.

| Before | Correction and observed result |
| --- | --- |
| The storage packager compiled all three libraries externally and then failed in lipo looking for two paths under the checkout's target directory. The clean dependency also lacked the generated Swift reference headers. | Package the actual external archives for the Flutter plugin. Compared device ARM64 and both extracted simulator slices byte-for-byte to the outputs of the pinned hidden-volume build. A mock packaging failure preserves the previous framework. |
| WebRTC failed linking host protoc against macOS 27.3 TAPI targets. Setting use_lld=false still selected lld for that host tool. | Select the compatible macOS 26.5 SDK for host tools through the GN wrapper. Host protoc and libwebrtc built successfully. No change to the iOS SDK or pinned Veil checkout. |
| Flutter reported an architecture error even though its framework contained both architectures. The installed lipo rejected the two-architecture verification. Veil and the tunnel support ARM64 Simulator. | Runner requests ARM64 explicitly for simulator builds. Excluding x86_64 alone had still left both architectures in the Flutter script environment. The built Runner reports arm64. |
| SDK 27.3 rejected iOS deployment targets below 15. Five CocoaPods targets inherited the old project minimum even after changing explicitly configured targets. | Apply a floor of 15 to the app, tunnel and pods for SDK 27 only, including inherited pod settings. Podfile.lock changed only by the Podfile checksum. Xcode reported BUILD SUCCEEDED. |

Five regression cases in `scripts/test_ios_storage.py` passed. A new
iPhone 17 Simulator on iOS 26.5 first displayed the storage access warning
for its group-writable data directory. After restricting only that
disposable simulator's data directory to its owner, the cold launch reached
the Russian unlock screen. Both Runner processes exited and the disposable
simulator was removed. No permission override was accepted. This smoke
test covers startup, not unlock or physical-device interaction.

## Supplemental coverage

- The macOS Python run discovered 465 cases in `scripts/test_*.py`
  excluding the Linux agent. It passed 460 and skipped five. All 11
  agent tests passed separately on Linux ARM64. The four hyphenated
  scripts passed 3 Android dependency checks, 7 audio trace checks,
  36 build support checks and 6 source frame checks.
- Ran `archive_file_admission`, `compaction_entry_admission`,
  `add_identity_lifecycle` and `download_resume_native` with their
  opt-in switches. All 34 cases passed. In a separate diagnostics
  run 227 bitrate cases and four native avatar cases passed. The latter
  included crossed requests and restart with mixed storage protection.
- Rebuilt the Yggdrasil worker from the stand lockfile with Revertron
  revision `0325a5f4`. All 17 Rust tests passed, including denial of
  application access to a routing peer and rejection of private
  announcements. The lock-screen stand timed out without a neighbour.
  With the required pinned local router in a network-isolated container,
  `embedded_yggdrasil_lock_test.dart` passed in three seconds and the
  worker exited before notification cleanup.
- A focused run with `XVEIL_MAINLINE_TEST_LIB` passed 69 cases across
  Mainline, settings, desktop updates and worker startup. The additional
  public-directory case was skipped. The checkpoint test used a real
  deferred node with public bootstrap disabled and a zero peer target.
- Android ARM64 `flutter build bundle --no-pub --debug` succeeded
  with the locked packages. This verifies the Dart kernel and assets
  only. No APK installation or physical-device result is claimed.

## Test infrastructure failures

| Impact | Reproduction and follow-up |
| --- | --- |
| Medium, false delivery failure in parallel runs | The 100-message backlog test stopped before delivery checks. Worker B exited with code 1. Flutter reported a missing native assets manifest during the copy into unit test assets. The device fixture already took a startup lock but four other nested Flutter launchers did not. `87462681e` queues local launches and shares the same file lock with crash writers. A subprocess checked exclusion and a second case verified FIFO and recovery after a thrown error. |
| Medium, local Yggdrasil pair test aborts during setup | Automatic mode started two workers then dereferenced a missing Nostr port. `6b8ef4de1` checks the port before building the pair and names the local wrapper. Four invalid values reached the build in the failing regression test. All 14 stand tests now pass including the separate lock scenario without a relay. |

With a disposable loopback Nostr relay and the pinned isolated neighbour,
all five tests in `embedded_yggdrasil_native_test.dart` passed in 56
seconds. The two-worker test reported 44 checkpoints, including recovery
after offline boot, channel replies, queued member removals and session
revocation. Both containers and the worker processes exited.

The focused parallel rerun passed all eight cases in 11m13s, including
the journal writer, mixed identity and download crash writers, all three
native ratchet storage modes, queued startup and the original backlog.
A separate focused run covered the added subprocess lock assertion.
Use the same verified Veil CLI, Veil and hidden-volume libraries as in the
suite, a fresh private evidence directory and the following command.

```sh
TMPDIR=/private/tmp/ XVEIL_NATIVE_RATCHET_CRASH=1 XVEIL_NATIVE_DOWNLOAD_RESUME=1 \
  flutter test --no-pub --concurrency=6 -r expanded \
  test/flutter_worker_start_test.dart \
  test/e2e/multi_device_backlog_process_e2e_test.dart \
  test/e2e/call_journal_publication_e2e_test.dart \
  test/native/mixed_identity_session_crash_test.dart \
  test/native/download_resume_crash_test.dart \
  test/native/native_ratchet_storage_crash_test.dart
```

In `backlog-summary.json`, B caught up on all 2,000 initial rows in
35,893 ms. B was offline for 307,901 ms through readiness. With C
offline, the first complete observation of all 100 exact IDs, in order
and marked delivered, came 5,421 ms after B was ready. The run logged
`PROCESS_BACKLOG_100_EXACT_IDS_ORDER_PASS` and no live-copy retries.
Storage positions were outside this test. Raw fixtures and logs are
private and are excluded from the repository.

## Disposition and platform limits

P1 closed locally. No reproducible communication blocker remains in the
exercised scenarios. The general macOS Flutter stage used six concurrent
runners and excluded the two serial tags. It ran for 46m23s, with
15,289 passes, [196 skips](flutter-skips.md) and one error. That invocation
exited 1. The error was the worker startup failure described above.
The affected scenarios passed on rerun. The entire general stage was
not repeated after the fixes. Supplemental counts overlap the general
stage and must not be added together.

At `6b8ef4de1` the final main-checkout run passed all 90 cases across
desktop lifecycle, desktop channel, app update controller, worker startup,
erasure recovery, space discovery and settings. Flutter analysis reported
no issues. The docs checker, release workflow lint and whitespace checks
passed. No test clients or native worker processes remained.

- Windows 10 was unreachable over SSH. Windows 11 and Linux coverage
  was limited to the launcher and the additional Linux agent tests above.
  No full desktop GUI upgrade or production restart was performed.
- No ADB device or configured Android emulator was available. iOS
  simulator coverage excludes physical devices and older SDKs.
- Public peer discovery, real cellular handover and camera or microphone
  capture were outside this run. The isolated tests do not establish
  public network reachability. No release was uploaded.
